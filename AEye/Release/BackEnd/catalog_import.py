import csv
import hashlib
import io
import json
from uuid import UUID, uuid4

import pyodbc

from local_auth import database_cursor, request_token, token_digest
from retail_catalog import barcode_text, bounded_text, catalog_error, json_request, query_parameters, send_access_error


REQUIRED_COLUMNS = {"sku", "category_code", "unit_code"}
OPTIONAL_COLUMNS = {"name_ar", "name_en", "barcode"}
MAX_ROWS = 200


def read_import(source):
    if not isinstance(source, str) or len(source.encode("utf-8")) > 900_000:
        raise ValueError
    reader = csv.reader(io.StringIO(source.removeprefix("\ufeff"), newline=""), strict=True)
    columns = [column.strip().lower() for column in next(reader, [])]
    fields = set(columns)
    if len(fields) != len(columns) or not REQUIRED_COLUMNS <= fields <= REQUIRED_COLUMNS | OPTIONAL_COLUMNS:
        raise ValueError
    if not fields & {"name_ar", "name_en"}:
        raise ValueError

    rows = []
    errors = []
    count = 0
    while True:
        line = reader.line_num + 1
        values = next(reader, None)
        if values is None:
            break
        if not any(value.strip() for value in values):
            continue
        count += 1
        if count > MAX_ROWS:
            raise ValueError
        if len(values) != len(columns):
            errors.append({"row": line, "field": "", "code": "invalid_column_count"})
            continue

        raw = dict(zip(columns, values))
        item = {"row": line}
        before = len(errors)
        for field, limit in (("sku", 64), ("category_code", 64), ("unit_code", 32),
                             ("name_ar", 200), ("name_en", 200), ("barcode", 64)):
            value = raw.get(field, "").strip()
            if not value and field not in REQUIRED_COLUMNS:
                continue
            try:
                item[field] = barcode_text(value) if field == "barcode" else bounded_text(value, limit)
            except ValueError:
                errors.append({"row": line, "field": field, "code": "invalid_field"})
        if not item.get("name_ar") and not item.get("name_en"):
            errors.append({"row": line, "field": "name_ar/name_en", "code": "name_required"})
        if len(errors) == before:
            rows.append(item)

    if not count:
        raise ValueError
    return count, rows, errors


def import_items(handler):
    correlation_id = str(uuid4())
    token = request_token(handler.headers)
    if not token:
        catalog_error(handler, 401, "authentication_required", correlation_id)
        return

    try:
        organization, = query_parameters(handler, ("organization",))
        organization = str(UUID(organization))
        payload = json_request(handler, {"csv", "commit", "mode"}, max_size=1_200_000)
        commit = payload.get("commit", False)
        mode = payload.get("mode", "create")
        if type(commit) is not bool or mode not in ("create", "update"):
            raise ValueError
        request_id = str(UUID(handler.headers["Idempotency-Key"] or "")) if commit else None
        if "X-Correlation-ID" in handler.headers:
            correlation_id = str(UUID(handler.headers["X-Correlation-ID"]))
        count, rows, errors = read_import(payload["csv"])
    except (ValueError, TypeError, KeyError, AttributeError, csv.Error):
        catalog_error(handler, 400, "invalid_import", correlation_id)
        return

    row_json = json.dumps(rows, ensure_ascii=False)
    update = mode == "update"
    hash_input = ("update:" + row_json) if update else row_json
    request_hash = hashlib.sha256(hash_input.encode("utf-8")).digest()
    with database_cursor() as cursor:
        cursor.execute(
            "EXEC catalog.ImportSessionItems ?, ?, ?, ?, ?, ?, ?, ?",
            token_digest(token), organization, row_json, commit and not errors, request_id,
            pyodbc.Binary(request_hash), correlation_id, update,
        )
        result = cursor.fetchone()

    status = result.StatusCode
    if status == 201:
        handler.send_json(201, {"imported": result.ImportedCount, "correlation_id": correlation_id})
        return
    if status in (401, 403):
        send_access_error(handler, status, correlation_id)
        return
    if status in (400, 409):
        code = "invalid_import" if status == 400 else result.ErrorCode
        catalog_error(handler, status, code, correlation_id)
        return

    errors.extend(json.loads(result.Errors or "[]"))
    errors.sort(key=lambda error: (error["row"], error["field"], error["code"]))
    handler.send_json(422 if commit else 200, {"rows": count, "errors": errors, "ready": not errors})

