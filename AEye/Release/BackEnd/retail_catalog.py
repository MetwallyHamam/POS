import hashlib
import json
import re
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


def query_parameters(handler, fields, optional=()):
    query = parse_qs(
        urlsplit(handler.path).query, keep_blank_values=True,
        strict_parsing=True, errors="strict", max_num_fields=len(fields) + len(optional),
    )
    if not set(fields) <= query.keys() <= set(fields + optional) or any(len(values) != 1 for values in query.values()):
        raise ValueError
    return [query[field][0] if field in query else None for field in fields + optional]


def bounded_text(value, max_units):
    if not isinstance(value, str):
        raise ValueError
    value = value.strip()
    if not value or "\x00" in value or len(value.encode("utf-16-le")) > 2 * max_units:
        raise ValueError
    return value


def json_request(handler, fields, max_size=8192):
    size = int(handler.headers.get("Content-Length", ""))
    if not 1 <= size <= max_size or handler.headers.get_content_type() != "application/json":
        raise ValueError
    payload = json.loads(handler.rfile.read(size))
    if not isinstance(payload, dict) or payload.keys() - fields:
        raise ValueError
    return payload


def catalog_names(payload):
    names = tuple(
        bounded_text(payload[field], 200) if payload.get(field) is not None else None
        for field in ("name_ar", "name_en")
    )
    if not any(names):
        raise ValueError
    return names


def item_request(handler):
    payload = json_request(handler, {"base_unit_id", "category_id", "sku", "name_ar", "name_en", "tracking_mode"})
    unit = str(UUID(payload["base_unit_id"]))
    category = str(UUID(payload["category_id"]))
    sku = payload.get("sku")
    sku = None if sku is None or (isinstance(sku, str) and not sku.strip()) else bounded_text(sku, 64)
    name_ar, name_en = catalog_names(payload)
    tracking = payload.get("tracking_mode", "None")
    if tracking not in ("None", "Batch"):
        raise ValueError
    return (unit, sku, name_ar, name_en, tracking), category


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
        item, category = item_request(handler)
    except (ValueError, TypeError, KeyError, AttributeError):
        catalog_error(handler, 400, "invalid_request", correlation_id)
        return

    request_hash = hashlib.sha256(json.dumps((*item, category)).encode("ascii")).digest()
    with database_cursor() as cursor:
        cursor.execute(
            "EXEC catalog.CreateSessionItem ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?",
            token_digest(token), organization, *item, request_id,
            pyodbc.Binary(request_hash), correlation_id, category,
        )
        result = cursor.fetchone()

    if result.StatusCode == 201:
        handler.send_json(201, {"id": str(result.ItemPublicID), "sku": result.SKU})
    elif result.StatusCode in (400, 409):
        field = {
            "invalid_base_unit": "base_unit_id",
            "invalid_category": "category_id",
            "duplicate_sku": "sku",
        }.get(result.ErrorCode)
        catalog_error(handler, result.StatusCode, result.ErrorCode, correlation_id, field)
    else:
        send_access_error(handler, result.StatusCode, correlation_id)


def send_access_error(handler, status, correlation_id):
    code = "authentication_required" if status == 401 else "catalog_access_denied"
    catalog_error(handler, status, code, correlation_id)


def list_items(handler):
    correlation_id = str(uuid4())
    token = request_token(handler.headers)
    if not token:
        catalog_error(handler, 401, "authentication_required", correlation_id)
        return

    try:
        organization, after, search = query_parameters(handler, ("organization",), ("after", "search"))
        organization = str(UUID(organization))
        after = str(UUID(after)) if after is not None else None
        search = bounded_text(search, 200) if search else None
    except ValueError:
        catalog_error(handler, 400, "invalid_request", correlation_id)
        return

    with database_cursor() as cursor:
        cursor.execute("EXEC catalog.ListSessionItems ?, ?, ?, ?", token_digest(token), organization, after, search)
        result = cursor.fetchone()

    if result.StatusCode == 200:
        items = json.loads(result.Items or "[]")
        handler.send_json(200, {"items": items[:50], "next": items[49]["id"] if len(items) > 50 else None})
    elif result.StatusCode == 400:
        catalog_error(handler, 400, "invalid_item_cursor", correlation_id, "after")
    else:
        send_access_error(handler, result.StatusCode, correlation_id)


def update_item(handler):
    correlation_id = str(uuid4())
    token = request_token(handler.headers)
    if not token:
        catalog_error(handler, 401, "authentication_required", correlation_id)
        return

    try:
        organization, item = [str(UUID(value)) for value in query_parameters(handler, ("organization", "item"))]
        payload = json_request(handler, {"name_ar", "name_en", "is_active", "version"})
        names = catalog_names(payload)
        active = payload["is_active"]
        version = payload["version"]
        if not isinstance(active, bool) or not isinstance(version, str) or not re.fullmatch(r"[0-9a-fA-F]{16}", version):
            raise ValueError
        if "X-Correlation-ID" in handler.headers:
            correlation_id = str(UUID(handler.headers["X-Correlation-ID"]))
    except (ValueError, TypeError, KeyError, AttributeError):
        catalog_error(handler, 400, "invalid_request", correlation_id)
        return

    with database_cursor() as cursor:
        cursor.execute(
            "EXEC catalog.UpdateSessionItem ?, ?, ?, ?, ?, ?, ?, ?",
            token_digest(token), organization, item, pyodbc.Binary(bytes.fromhex(version)), *names, active, correlation_id,
        )
        result = cursor.fetchone()

    if result.StatusCode == 200:
        handler.send_json(200, {"version": result.Version})
    elif result.StatusCode in (404, 409):
        code = "item_not_found" if result.StatusCode == 404 else "item_changed"
        catalog_error(handler, result.StatusCode, code, correlation_id)
    else:
        send_access_error(handler, result.StatusCode, correlation_id)


def barcode_text(value):
    code = bounded_text(value, 64)
    if any(not 32 <= ord(character) <= 126 for character in code):
        raise ValueError
    return code


def item_barcodes(handler):
    correlation_id = str(uuid4())
    token = request_token(handler.headers)
    if not token:
        catalog_error(handler, 401, "authentication_required", correlation_id)
        return

    writing = handler.command == "PUT"
    try:
        organization, item = [str(UUID(value)) for value in query_parameters(handler, ("organization", "item"))]
        parameters = [token_digest(token), organization, item]
        if writing:
            payload = json_request(handler, {"code", "is_active", "unit_id"})
            active = payload["is_active"]
            if not isinstance(active, bool):
                raise ValueError
            if "X-Correlation-ID" in handler.headers:
                correlation_id = str(UUID(handler.headers["X-Correlation-ID"]))
            unit = str(UUID(payload["unit_id"])) if "unit_id" in payload else None
            parameters.extend((barcode_text(payload["code"]), active, correlation_id, unit))
    except (ValueError, TypeError, KeyError, AttributeError):
        catalog_error(handler, 400, "invalid_request", correlation_id)
        return

    with database_cursor() as cursor:
        statement = "EXEC catalog.SessionItemBarcodes ?, ?, ?, ?, ?, ?, ?" if writing else "EXEC catalog.SessionItemBarcodes ?, ?, ?"
        cursor.execute(statement, *parameters)
        result = cursor.fetchone()

    status = result.StatusCode
    if status == 200:
        response = {"status": "updated"} if writing else {"barcodes": json.loads(result.Barcodes or "[]")}
        handler.send_json(status, response)
    elif status in (401, 403):
        send_access_error(handler, status, correlation_id)
    else:
        code = {404: "item_not_found", 409: "barcode_in_use", 422: "barcode_unit_inactive"}[status]
        catalog_error(handler, status, code, correlation_id)


def item_units(handler):
    correlation_id = str(uuid4())
    token = request_token(handler.headers)
    if not token:
        catalog_error(handler, 401, "authentication_required", correlation_id)
        return

    writing = handler.command == "PUT"
    try:
        organization, item = [str(UUID(value)) for value in query_parameters(handler, ("organization", "item"))]
        parameters = [token_digest(token), organization, item]
        if writing:
            payload = json_request(handler, {"unit_id", "factor_to_base", "can_sell", "can_purchase", "is_active"})
            unit = str(UUID(payload["unit_id"]))
            factor = payload["factor_to_base"]
            flags = [payload[field] for field in ("can_sell", "can_purchase", "is_active")]
            if (not isinstance(factor, str) or not re.fullmatch(r"[0-9]{1,13}(?:\.[0-9]{1,6})?", factor)
                    or not factor.strip("0.") or any(not isinstance(flag, bool) for flag in flags)):
                raise ValueError
            if "X-Correlation-ID" in handler.headers:
                correlation_id = str(UUID(handler.headers["X-Correlation-ID"]))
            parameters.extend((unit, factor, *flags, correlation_id))
    except (ValueError, TypeError, KeyError, AttributeError):
        catalog_error(handler, 400, "invalid_request", correlation_id)
        return

    with database_cursor() as cursor:
        statement = "EXEC catalog.SessionItemUnits ?, ?, ?, ?, ?, ?, ?, ?, ?" if writing else "EXEC catalog.SessionItemUnits ?, ?, ?"
        cursor.execute(statement, *parameters)
        result = cursor.fetchone()

    status = result.StatusCode
    if status == 200:
        response = {"status": "updated"} if writing else {"units": json.loads(result.Units or "[]")}
        handler.send_json(status, response)
    elif status in (401, 403):
        send_access_error(handler, status, correlation_id)
    else:
        code = {400: "invalid_item_unit", 404: "item_not_found", 409: "base_unit_locked"}[status]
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
        code = barcode_text(code)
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

