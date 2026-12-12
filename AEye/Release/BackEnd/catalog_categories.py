import json
from uuid import UUID, uuid4

from local_auth import database_cursor, request_token, token_digest
from retail_catalog import bounded_text, catalog_error, catalog_names, json_request, query_parameters


CATEGORY_ERRORS = {
    401: ("authentication_required", None),
    403: ("catalog_access_denied", None),
    404: ("item_not_found", None),
    409: ("duplicate_category_code", "code"),
}


def category_request(handler):
    correlation_id = str(uuid4())
    token = request_token(handler.headers)
    if not token:
        catalog_error(handler, 401, "authentication_required", correlation_id)
        return

    route = handler.path.partition("?")[0].rsplit("/", 1)[1]
    item_route = route == "item-categories"
    unit_route = route == "units"
    digits_route = route == "category-item-code"
    try:
        fields = ("organization", "item") if item_route else ("organization",)
        if digits_route:
            fields = ("organization", "category")
        scope = [str(UUID(value)) for value in query_parameters(handler, fields)]
        if "X-Correlation-ID" in handler.headers:
            correlation_id = str(UUID(handler.headers["X-Correlation-ID"]))

        if digits_route:
            statement = "EXEC catalog.SetSessionCategoryDigits ?, ?, ?, ?, ?"
            digits = json_request(handler, {"digits"})["digits"]
            if type(digits) is not int or not 1 <= digits <= 18:
                raise ValueError
            parameters = [*scope, digits, correlation_id]
        elif unit_route and handler.command == "GET":
            statement = "EXEC catalog.SessionUnits ?, ?"
            parameters = scope
        elif handler.command == "GET":
            statement = "EXEC catalog.ListSessionCategories ?, ?, ?"
            parameters = scope if item_route else [*scope, None]
        elif handler.command == "POST":
            statement = (
                "EXEC catalog.SessionUnits ?, ?, ?, ?, ?, ?" if unit_route else
                "EXEC catalog.CreateSessionCategory ?, ?, ?, ?, ?, ?"
            )
            payload = json_request(handler, {"code", "name_ar", "name_en"})
            max_code = 32 if unit_route else 64
            parameters = [*scope, bounded_text(payload["code"], max_code), *catalog_names(payload), correlation_id]
        else:
            statement = "EXEC catalog.SetSessionItemCategories ?, ?, ?, ?, ?"
            payload = json_request(handler, {"category_ids"}, max_size=8192)
            category_ids = payload["category_ids"]
            if not isinstance(category_ids, list) or len(category_ids) > 100:
                raise ValueError
            category_ids = sorted({str(UUID(value)) for value in category_ids})
            parameters = [*scope, json.dumps(category_ids), correlation_id]
    except (ValueError, TypeError, KeyError, AttributeError):
        catalog_error(handler, 400, "invalid_request", correlation_id)
        return

    with database_cursor() as cursor:
        cursor.execute(statement, token_digest(token), *parameters)
        result = cursor.fetchone()

    status = result.StatusCode
    if status in (200, 201):
        if digits_route:
            payload = {"digits": digits}
        elif unit_route and handler.command == "GET":
            payload = {"units": json.loads(result.Units or "[]")}
        elif unit_route:
            payload = {"id": str(result.PublicID)}
        elif handler.command == "GET":
            payload = {"categories": json.loads(result.Categories or "[]")}
        elif handler.command == "POST":
            payload = {"id": str(result.CategoryPublicID)}
        else:
            payload = {"category_ids": category_ids}
        handler.send_json(status, payload)
    elif status == 400:
        code, field = ("invalid_item_code_digits", "digits") if digits_route else ("invalid_categories", "category_ids")
        catalog_error(handler, status, code, correlation_id, field)
    else:
        code, field = CATEGORY_ERRORS[status]
        if digits_route and status == 404:
            code = "category_not_found"
        if unit_route and status == 409:
            code = "duplicate_unit_code"
        catalog_error(handler, status, code, correlation_id, field)

