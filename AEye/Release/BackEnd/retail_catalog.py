import hashlib
import json
from urllib.parse import parse_qs, urlsplit
from uuid import UUID, uuid4

import pyodbc

from local_auth import database_cursor, request_token, token_digest


def catalog_error(handler, status, code, correlation_id, field=None):
    handler.send_json(status, {
        "code": code,
        "message_key": code,
        "field_errors": {field: code} if field else {},
        "correlation_id": correlation_id,
    })


def query_parameters(handler, fields):
    query = parse_qs(
        urlsplit(handler.path).query, keep_blank_values=True,
        strict_parsing=True, errors="strict", max_num_fields=len(fields),
    )
    if query.keys() != set(fields) or any(len(values) != 1 for values in query.values()):
        raise ValueError
    return [query[field][0] for field in fields]


def bounded_text(value, max_units):
    if not isinstance(value, str):
        raise ValueError
    value = value.strip()
    if not value or "\x00" in value or len(value.encode("utf-16-le")) > 2 * max_units:
        raise ValueError
    return value


def item_request(handler):
    size = int(handler.headers.get("Content-Length", ""))
    if not 1 <= size <= 8192 or handler.headers.get_content_type() != "application/json":
        raise ValueError
    payload = json.loads(handler.rfile.read(size))
    if not isinstance(payload, dict) or payload.keys() - {
        "base_unit_id", "sku", "name_ar", "name_en", "tracking_mode",
    }:
        raise ValueError

    unit = str(UUID(payload["base_unit_id"]))
    sku = bounded_text(payload["sku"], 64)
    name_ar = payload.get("name_ar")
    name_en = payload.get("name_en")
    name_ar = bounded_text(name_ar, 200) if name_ar is not None else None
    name_en = bounded_text(name_en, 200) if name_en is not None else None
    tracking = payload.get("tracking_mode", "None")
    if not (name_ar or name_en) or tracking not in ("None", "Batch"):
        raise ValueError
    return unit, sku, name_ar, name_en, tracking


def create_item(handler):
    correlation_id = str(uuid4())
    token = request_token(handler.headers)
    if not token:
        catalog_error(handler, 401, "authentication_required", correlation_id)
        return

    try:
        organization, = query_parameters(handler, ("organization",))
        organization = str(UUID(organization))
        request_id = str(UUID(handler.headers["Idempotency-Key"] or ""))
        if "X-Correlation-ID" in handler.headers:
            correlation_id = str(UUID(handler.headers["X-Correlation-ID"]))
        item = item_request(handler)
    except (ValueError, TypeError, KeyError, AttributeError):
        catalog_error(handler, 400, "invalid_request", correlation_id)
        return

    request_hash = hashlib.sha256(json.dumps(item).encode("ascii")).digest()
    with database_cursor() as cursor:
        cursor.execute(
            "EXEC catalog.CreateSessionItem ?, ?, ?, ?, ?, ?, ?, ?, ?, ?",
            token_digest(token), organization, *item, request_id,
            pyodbc.Binary(request_hash), correlation_id,
        )
        result = cursor.fetchone()

    if result.StatusCode == 201:
        handler.send_json(201, {"id": str(result.ItemPublicID)})
    elif result.StatusCode in (400, 409):
        field = {"invalid_base_unit": "base_unit_id", "duplicate_sku": "sku"}.get(result.ErrorCode)
        catalog_error(handler, result.StatusCode, result.ErrorCode, correlation_id, field)
    else:
        send_access_error(handler, result.StatusCode, correlation_id)


def send_access_error(handler, status, correlation_id):
    code = "authentication_required" if status == 401 else "catalog_access_denied"
    catalog_error(handler, status, code, correlation_id)


def resolve_barcode(handler):
    correlation_id = str(uuid4())
    token = request_token(handler.headers)
    if not token:
        catalog_error(handler, 401, "authentication_required", correlation_id)
        return

    try:
        organization, code = query_parameters(handler, ("organization", "code"))
        organization = str(UUID(organization))
        code = bounded_text(code, 64)
        if any(not 32 <= ord(character) <= 126 for character in code):
            raise ValueError
    except ValueError:
        catalog_error(handler, 400, "invalid_request", correlation_id)
        return

    with database_cursor() as cursor:
        cursor.execute(
            "EXEC catalog.ResolveSessionBarcode ?, ?, ?",
            token_digest(token), organization, code,
        )
        result = cursor.fetchone()

    if result is None:
        catalog_error(handler, 404, "barcode_not_found", correlation_id)
    elif result.StatusCode == 200:
        handler.send_json(200, {
            "item_id": str(result.ItemPublicID),
            "sku": result.SKU,
            "name_ar": result.NameAR,
            "name_en": result.NameEN,
            "tracking_mode": result.TrackingMode,
            "unit_id": str(result.UnitPublicID),
            "code": result.BarcodeValue,
            "factor_to_base": str(result.FactorToBase),
            "can_sell": result.CanSell,
            "can_purchase": result.CanPurchase,
        })
    else:
        send_access_error(handler, result.StatusCode, correlation_id)

