"""Resolve published retail prices and calculate quote line totals."""

from dataclasses import dataclass, replace
from datetime import datetime
from decimal import Decimal, ROUND_HALF_UP, localcontext


@dataclass(frozen=True)
class PublishedPrice:
    organization_id: int
    branch_id: int | None
    item_unit_id: int
    currency: str
    priority: int
    minimum_quantity: Decimal
    starts_at: datetime
    ends_at: datetime | None
    unit_price: Decimal
    revision_id: int
    line_id: int


def replace_open_price(current: PublishedPrice, replacement: PublishedPrice):
    """Return the closed predecessor and its open-ended successor."""
    rule_fields = (
        "organization_id", "branch_id", "item_unit_id", "currency",
        "priority", "minimum_quantity",
    )
    if any(getattr(current, field) != getattr(replacement, field) for field in rule_fields):
        raise ValueError("Replacement must apply to the same pricing rule.")
    if current.ends_at is not None or replacement.ends_at is not None:
        raise ValueError("Price replacement requires an open predecessor and successor.")
    if current.starts_at.utcoffset() is None or replacement.starts_at.utcoffset() is None:
        raise ValueError("Price dates must include a UTC offset.")
    if replacement.starts_at <= current.starts_at:
        raise ValueError("Replacement must start after the current price starts.")
    if replacement.line_id == current.line_id:
        raise ValueError("Replacement must have a new price line ID.")
    if not replacement.unit_price.is_finite() or replacement.unit_price < 0:
        raise ValueError("Replacement price must be finite and nonnegative.")
    return replace(current, ends_at=replacement.starts_at), replacement


def resolve_price(prices, *, organization_id, branch_id, item_unit_id,
                  currency, quantity, quoted_at):
    if not isinstance(quantity, Decimal) or not quantity.is_finite() or quantity <= 0:
        raise ValueError("Quantity must be a positive decimal.")
    if quoted_at.utcoffset() is None:
        raise ValueError("Quote timestamp must include a UTC offset.")

    eligible = [
        price for price in prices
        if price.organization_id == organization_id
        and price.branch_id in (None, branch_id)
        and price.item_unit_id == item_unit_id
        and price.currency == currency
        and price.minimum_quantity <= quantity
        and price.starts_at <= quoted_at
        and (price.ends_at is None or quoted_at < price.ends_at)
    ]
    if not eligible:
        return None

    def precedence(price):
        return price.branch_id is not None, price.priority, price.minimum_quantity

    selected = max(eligible, key=precedence)
    if sum(precedence(price) == precedence(selected) for price in eligible) > 1:
        raise ValueError("Multiple published prices have the same precedence.")
    return selected


@dataclass(frozen=True)
class TaxPolicy:
    version: str
    rate: Decimal
    inclusive: bool
    currency_scale: int


@dataclass(frozen=True)
class LineTotals:
    net: Decimal
    tax: Decimal
    gross: Decimal
    tax_policy_version: str


def calculate_line(*, unit_price: Decimal, quantity: Decimal,
                   discount: Decimal, policy: TaxPolicy) -> LineTotals:
    values = (unit_price, quantity, discount, policy.rate)
    if any(not isinstance(value, Decimal) or not value.is_finite() for value in values):
        raise ValueError("Price, quantity, discount and tax rate must be finite decimals.")
    if unit_price < 0 or quantity <= 0 or discount < 0 or policy.rate < 0:
        raise ValueError("Quantity must be positive and price, discount and rate nonnegative.")
    if not policy.version or type(policy.currency_scale) is not int or not 0 <= policy.currency_scale <= 4:
        raise ValueError("A policy version and currency scale between zero and four are required.")

    # SQL Server price and quantity inputs can each have up to 19 digits.
    with localcontext() as context:
        context.prec = 80
        increment = Decimal(1).scaleb(-policy.currency_scale)
        discounted_price = unit_price * quantity - discount
        if discounted_price < 0:
            raise ValueError("Discount exceeds the extended price.")
        basis = discounted_price.quantize(increment, rounding=ROUND_HALF_UP)
        if policy.inclusive:
            gross = basis
            tax = (gross * policy.rate / (1 + policy.rate)).quantize(
                increment, rounding=ROUND_HALF_UP
            )
            net = gross - tax
        else:
            net = basis
            tax = (net * policy.rate).quantize(increment, rounding=ROUND_HALF_UP)
            gross = net + tax
        return LineTotals(net, tax, gross, policy.version)
