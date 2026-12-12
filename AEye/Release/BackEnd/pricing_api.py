"""Authenticated retail quotes and tax policy publication."""

import json
import re
from decimal import Decimal, DecimalException, localcontext
from uuid import UUID, uuid4

from local_auth import database_cursor, request_token, token_digest
from retail_catalog import bounded_text, catalog_error, json_request, query_parameters, send_access_error
from retail_pricing import TaxPolicy, calculate_line


def decimal_field(value, whole_digits, fractional_digits):
    if not isinstance(value, str) or not re.fullmatch(
        rf"[0-9]{{1,{whole_digits}}}(?:\.[0-9]{{1,{fractional_digits}}})?", value
    ):
        raise ValueError("Invalid decimal.")
    return Decimal(value)


def pricing_request(handler, *, publish=False):
    correlation_id = str(uuid4())
    token = request_token(handler.headers)
    if not token:
        catalog_error(handler, 401, "authentication_required", correlation_id)
        return

    try:
        organization, = query_parameters(handler, ("organization",))
        organization = str(UUID(organization))
        fields = {"currency", "rate", "tax_inclusive", "currency_scale"} if publish else {
            "currency", "sku", "unit_code", "quantity"
        }
        payload = json_request(handler, fields)
        currency = bounded_text(payload["currency"], 3).upper()
        if not re.fullmatch(r"[A-Z]{3}", currency):
            raise ValueError("Invalid currency.")
        if publish:
            rate = decimal_field(payload["rate"], 4, 8)
            inclusive = payload["tax_inclusive"]
            scale = payload["currency_scale"]
            if type(inclusive) is not bool or type(scale) is not int or not 0 <= scale <= 4:
                raise ValueError("Invalid rounding configuration.")
            sku = unit = None
        else:
            sku = bounded_text(payload["sku"], 64)
            unit = bounded_text(payload["unit_code"], 32)
            quantity = decimal_field(payload["quantity"], 13, 6)
            if quantity <= 0:
                raise ValueError("Quantity must be positive.")
            rate = inclusive = scale = None
    except (ValueError, TypeError, KeyError):
        catalog_error(handler, 400, "invalid_tax_policy" if publish else "invalid_quote", correlation_id)
        return

    with database_cursor() as cursor:
        result = cursor.execute(
            "EXEC pricing.SessionQuote ?, ?, ?, ?, ?, ?, ?, ?, ?",
            token_digest(token), organization, currency, sku, unit, rate, inclusive, scale, correlation_id,
        ).fetchone()

    status = result.StatusCode
    if status in (401, 403):
        send_access_error(handler, status, correlation_id)
    elif status in (400, 404, 409):
        errors = {400: "invalid_tax_policy", 404: "price_not_found", 409: "tax_policy_required"}
        catalog_error(handler, status, errors[status], correlation_id)
    elif publish:
        handler.send_json(status, {"tax_policy_version": result.PolicyVersion, "correlation_id": correlation_id})
    else:
        source = json.loads(result.Result, parse_float=Decimal)
        policy = TaxPolicy(source["tax_policy_version"], Decimal(source["tax_rate"]),
                           source["tax_inclusive"], source["currency_scale"])
        discount = Decimal(0)
        try:
            totals = calculate_line(unit_price=Decimal(source["unit_price"]), quantity=quantity,
                                    discount=discount, policy=policy)
            with localcontext() as context:
                context.prec = 40
                base_quantity = quantity * Decimal(source["factor_to_base"])
            if base_quantity >= Decimal("10000000000000") or totals.gross >= Decimal("1000000000000000"):
                raise ValueError("Quote exceeds supported posting precision.")
        except (ValueError, DecimalException):
            catalog_error(handler, 422, "quote_amount_out_of_range", correlation_id)
            return
        source.update(
            currency=currency, quantity=format(quantity, "f"), base_quantity=format(base_quantity, "f"),
            tax_rate=format(policy.rate, "f"), discount=format(discount, "f"), net=format(totals.net, "f"),
            tax=format(totals.tax, "f"), gross=format(totals.gross, "f"),
        )
        handler.send_json(200, source)


def publish_tax_policy(handler):
    pricing_request(handler, publish=True)
