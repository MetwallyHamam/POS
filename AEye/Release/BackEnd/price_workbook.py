"""Excel round trip for organization-wide retail item-unit prices."""

import base64
import hashlib
import io
import json
import re
from datetime import date, datetime, timezone
from decimal import Decimal, InvalidOperation
from uuid import UUID, uuid4
from xml.parsers import expat
from zipfile import BadZipFile, ZipFile

import pyodbc

from local_auth import database_cursor, request_token, token_digest
from retail_catalog import bounded_text, catalog_error, json_request, query_parameters, send_access_error


ITEM_COLUMNS = (
    "SKU", "Unit Code", "Categories", "Current Price", "Price Date From", "Price Date To",
    "Open Price ID", "Open Price Date From", "Open Price", "New Price", "New Price Date From",
)
CATEGORY_COLUMNS = ("Category Code", "Unit Code", "New Price", "New Price Date From")
MAX_ROWS = 1000


def make_workbook(items, categories, organization, currency):
    from openpyxl import Workbook
    from openpyxl.styles import Font
    from openpyxl.utils import get_column_letter

    workbook = Workbook()
    metadata = workbook.active
    metadata.title = "Scope"
    metadata.append(["Organization", organization])
    metadata.append(["Currency", currency])
    metadata.append(["Date format", "YYYY-MM-DD (UTC midnight) or ISO timestamp with UTC offset"])
    sheet = workbook.create_sheet("Item Prices")
    sheet.append(ITEM_COLUMNS)
    for item in items:
        sheet.append([
            item["sku"], item["unit_code"], json.dumps(
                [category["code"] for category in item.get("categories", [])], ensure_ascii=False
            ), item.get("current_price"), item.get("price_date_from"), item.get("price_date_to"),
            item.get("open_price_id"), item.get("open_price_date_from"), item.get("open_price"),
        ])
    category_sheet = workbook.create_sheet("Category Updates")
    category_sheet.append(CATEGORY_COLUMNS)
    for category in categories:
        category_sheet.append([category])
    for tab, widths in (
        (metadata, (20, 70)),
        (sheet, (20, 16, 25, 18, 32, 32, 18, 32, 18, 18, 32)),
        (category_sheet, (24, 16, 18, 32)),
    ):
        tab.freeze_panes = "A2"
        for index, width in enumerate(widths, 1):
            tab.column_dimensions[get_column_letter(index)].width = width
        for row in tab.iter_rows():
            for cell in row:
                if isinstance(cell.value, str):
                    cell.data_type = "s"
                if cell.row == 1:
                    cell.font = Font(bold=True)
    sheet.auto_filter.ref = sheet.dimensions
    stream = io.BytesIO()
    workbook.save(stream)
    return stream.getvalue()


def price_change(amount, starts_at):
    amount = Decimal(str(amount))
    if not amount.is_finite() or not 0 <= amount < Decimal("1000000000000000"):
        raise ValueError("Invalid price.")
    if amount != amount.quantize(Decimal(".0001")):
        raise ValueError("Use at most four decimal places.")
    if isinstance(starts_at, str):
        starts_at = datetime.fromisoformat(starts_at.strip())
    if isinstance(starts_at, date) and not isinstance(starts_at, datetime):
        starts_at = datetime.combine(starts_at, datetime.min.time())
    if not isinstance(starts_at, datetime) or starts_at.microsecond:
        raise ValueError("Enter an effective date or timestamp to the second.")
    if starts_at.utcoffset() is None:
        if starts_at.time() != datetime.min.time():
            raise ValueError("Times must have a UTC offset.")
        starts_at = starts_at.replace(tzinfo=timezone.utc)
    return format(amount, ".4f"), starts_at.astimezone(timezone.utc).isoformat()


def workbook_rows(source, organization, currency):
    from openpyxl import load_workbook
    from openpyxl.utils.exceptions import InvalidFileException

    raw = base64.b64decode(source, validate=True)
    if len(raw) > 2_000_000:
        raise ValueError("Workbook is too large.")
    try:
        with ZipFile(io.BytesIO(raw)) as archive:
            if len(archive.infolist()) > 100 or sum(entry.file_size for entry in archive.infolist()) > 12_000_000:
                raise ValueError("Workbook is too large.")
            for entry in archive.infolist():
                if entry.filename.lower().endswith((".xml", ".rels")):
                    parser = expat.ParserCreate()
                    parser.StartDoctypeDeclHandler = reject_doctype
                    parser.Parse(archive.read(entry), True)
        workbook = load_workbook(io.BytesIO(raw), read_only=True, keep_links=False)
    except (BadZipFile, InvalidFileException, KeyError, OSError, RuntimeError, expat.ExpatError) as error:
        raise ValueError("Invalid Excel workbook.") from error
    try:
        return read_sheets(workbook, organization, currency)
    finally:
        workbook.close()


def reject_doctype(*_):
    raise ValueError("Workbook XML cannot contain a document type declaration.")


def sheet_rows(workbook, name, columns):
    sheet = workbook[name]
    if sheet.max_row is None or sheet.max_row > MAX_ROWS + 1 or sheet.max_column is None or sheet.max_column > len(columns):
        raise ValueError("Worksheet dimensions exceed the template.")
    rows = sheet.iter_rows(max_col=len(columns))
    if tuple(cell.value for cell in next(rows, ())) != columns:
        raise ValueError("Worksheet headers must match the export.")
    for number, cells in enumerate(rows, 2):
        if any(cell.data_type in ("f", "e") for cell in cells):
            raise ValueError(f"{name}, row {number}: formulas and Excel errors are invalid.")
        yield number, tuple(cell.value for cell in cells)


def read_sheets(workbook, organization, currency):
    if workbook["Scope"]["B1"].value != organization or workbook["Scope"]["B2"].value != currency:
        raise ValueError("Workbook organization or currency does not match.")
    category_updates = {}
    matched = set()
    for number, (category, unit, amount, starts_at) in sheet_rows(workbook, "Category Updates", CATEGORY_COLUMNS):
        if amount is None and starts_at is None:
            continue
        try:
            key = (bounded_text(category, 64).casefold(), bounded_text(unit, 32).casefold())
            if key in category_updates:
                raise ValueError
            category_updates[key] = price_change(amount, starts_at)
        except (ValueError, TypeError, InvalidOperation) as error:
            raise ValueError(f"Category Updates, row {number}: invalid or duplicate update.") from error

    changes = []
    for number, row in sheet_rows(workbook, "Item Prices", ITEM_COLUMNS):
        sku, unit, categories, _, _, _, open_id, _, _, amount, starts_at = row
        if not any(value is not None for value in row):
            continue
        try:
            sku, unit = bounded_text(sku, 64), bounded_text(unit, 32)
            keys = {(category.casefold(), unit.casefold()) for category in json.loads(categories)}
            matching = keys & category_updates.keys()
            matched.update(matching)
            if amount is not None or starts_at is not None:
                change = price_change(amount, starts_at)
            elif matching:
                distinct = {category_updates[key] for key in matching}
                if len(distinct) != 1:
                    raise ValueError
                change = distinct.pop()
            else:
                continue
            if open_id is not None and (
                not re.fullmatch(r"[1-9][0-9]{0,18}", str(open_id)) or int(open_id) >= 2**63
            ):
                raise ValueError
        except (ValueError, TypeError, InvalidOperation, AttributeError) as error:
            raise ValueError(f"Item Prices, row {number}: invalid price or conflicting category updates.") from error
        changes.append({"row": number, "sku": sku, "unit_code": unit,
                        "amount": change[0], "starts_at": change[1], "expected_id": open_id})
    if unmatched := category_updates.keys() - matched:
        category, unit = sorted(unmatched)[0]
        raise ValueError(f"No exported rows match category {category} and unit {unit}.")
    if not changes:
        raise ValueError("Enter at least one new price and effective date.")
    return changes


def selection(values):
    if not isinstance(values, list) or len(values) > MAX_ROWS:
        raise ValueError("Invalid selection.")
    return list(dict.fromkeys(bounded_text(value, 64) for value in values))


def price_request(handler):
    correlation = str(uuid4())
    token = request_token(handler.headers)
    if not token:
        catalog_error(handler, 401, "authentication_required", correlation)
        return
    request_id = None
    try:
        organization, = query_parameters(handler, ("organization",))
        organization = str(UUID(organization))
        payload = json_request(handler, {"action", "currency", "items", "categories", "workbook", "sku", "unit_code"},
                               max_size=2_800_000)
        action = payload.get("action")
        currency = str(payload.get("currency", "")).strip().upper()
        if not re.fullmatch(r"[A-Z]{3}", currency):
            raise ValueError("Enter a three-letter currency code.")
        if action == "export":
            items = selection(payload.get("items", []))
            categories = selection(payload.get("categories", []))
            if not items and not categories:
                raise ValueError("Select items or categories.")
            rows = {"items": items, "categories": categories}
        elif action == "quote":
            rows = {"items": [bounded_text(payload.get("sku"), 64)],
                    "unit": bounded_text(payload.get("unit_code"), 32)}
        elif action in ("preview", "commit"):
            if action == "commit":
                request_id = str(UUID(handler.headers["Idempotency-Key"] or ""))
            rows = workbook_rows(payload["workbook"], organization, currency)
        else:
            raise ValueError("Invalid workbook action.")
    except (KeyError, TypeError, AttributeError, OverflowError, ValueError) as error:
        handler.send_json(400, {"code": "invalid_price_workbook", "detail": str(error)})
        return
    except ImportError:
        catalog_error(handler, 503, "excel_support_unavailable", correlation)
        return

    source = json.dumps(rows, ensure_ascii=False, sort_keys=True)
    digest = hashlib.sha256((currency + source).encode()).digest()
    with database_cursor() as cursor:
        cursor.execute("EXEC pricing.Workbook ?, ?, ?, ?, ?, ?, ?, ?",
                       token_digest(token), organization, currency, action, source,
                       request_id, pyodbc.Binary(digest), correlation)
        result = cursor.fetchone()

    status = result.StatusCode
    if status in (401, 403):
        send_access_error(handler, status, correlation)
        return
    if status == 409:
        catalog_error(handler, 409, "idempotency_conflict", correlation)
        return
    if status == 400:
        catalog_error(handler, 400, "invalid_price_workbook", correlation)
        return
    result_rows = json.loads(result.Result or "[]")
    if action == "export":
        if not 0 < len(result_rows) <= MAX_ROWS:
            catalog_error(handler, 422, "invalid_price_selection_size", correlation)
            return
        try:
            workbook = make_workbook(result_rows, categories, organization, currency)
        except ImportError:
            catalog_error(handler, 503, "excel_support_unavailable", correlation)
            return
        handler.send_json(200, {"workbook": base64.b64encode(workbook).decode("ascii")})
    elif action == "quote":
        if not result_rows:
            catalog_error(handler, 404, "price_not_found", correlation)
            return
        price = result_rows[0]
        handler.send_json(200, {"currency": currency, "sku": price["sku"], "unit_code": price["unit_code"],
                                "price_id": price["active_price_id"], "unit_price": price["current_price"],
                                "price_date_from": price["price_date_from"], "price_date_to": price.get("price_date_to")})
    else:
        handler.send_json(status, {"rows": result_rows, "ready": not any(row.get("error") for row in result_rows),
                                   "correlation_id": correlation})
