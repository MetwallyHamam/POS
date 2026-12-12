# BH-DOC-008 — API and Integration Specifications

Version 0.1 | Proposed internal contracts; external vendor contracts must be verified separately.

## API conventions
HTTPS JSON REST `/api/v1`; OpenAPI generated and versioned. Organization/branch scope validated from authenticated assignment, never trusted from request alone. UUID correlation and idempotency keys for writes; cursor pagination; explicit decimal strings for money/quantity; ISO 8601 server-local timestamps with an explicit offset. Errors use `{code,message_key,field_errors,correlation_id}`. 400 validation, 401 authentication, 403 scope, 404 inaccessible/not found, 409 conflict, 429 rate limit, 503 temporary failure. Use optimistic concurrency for edits. WebSocket notifications are hints; authoritative state fetched via API.

| Method / path | Purpose | Permission |
|---|---|---|
| POST /auth/login | Authenticate | public/rate limited |
| GET /me/scopes | Authorized scopes | authenticated |
| GET /organizations/{id}/branches | Branch list | org.read |
| POST /items?organization= | Create item | catalog.item.manage |
| GET /barcodes/resolve?organization=&code= | Resolve item/unit | catalog.read |
| POST /pricing/quote | Calculate price and provenance | pricing.quote |
| POST /pricelists/{id}/publish | Publish approved version | pricing.publish |
| GET /inventory/balances | Scoped stock | inventory.read |
| POST /purchase-orders | Purchase order | procurement.order.manage |
| POST /goods-receipts | Post receipt | inventory.movement.post |
| POST /register-sessions | Open register | cashier.session.operate |
| POST /sales/drafts | Create draft | pos.sale.create |
| POST /sales/{id}/checkout | Commit sale or return pending state | pos.sale.create |
| POST /sales/{id}/returns | Linked return | pos.return.create |
| POST /register-sessions/{id}/close | Count/close | cashier.session.operate |
| POST /attendance/events | Device event ingestion | device-scoped credential |
| GET /integrations/jobs | Integration status | integration.read |
| POST /integrations/jobs/{id}/retry | Controlled replay | integration.retry |
| POST /sync/transactions | Idempotent offline replay | enrolled terminal + scope |
| GET /reports/sales | Scoped reporting | reports.sales.read |
| GET /health/live | Process liveness | restricted network or minimal public response |
| GET /health/ready | Dependency readiness | restricted |

## Retail catalog

Both routes use a local sign-in bearer token and take the organization's public UUID in the `organization` query parameter. Grant the route's permission through an organization-level role assignment. Branch and warehouse assignments do not grant organization-level catalog access.

Send `POST /api/v1/items` with a UUID in the `Idempotency-Key` header and a JSON body containing `sku`, the public UUID `base_unit_id`, and at least one of `name_ar` or `name_en`. The optional `tracking_mode` is `None` (default) or `Batch`. The base unit must be active in the requested organization. The request creates the item, its base-unit conversion and an audit event together, then returns HTTP 201 with `{"id":"<item UUID>"}`. A UUID in `X-Correlation-ID` is optional. For the same user and organization, retrying the same normalized request with the same key returns the original item UUID. Reusing a key with different data or submitting a duplicate SKU returns HTTP 409.

Send `GET /api/v1/barcodes/resolve` with a URL-encoded `code` of up to 64 printable ASCII characters. The lookup trims surrounding whitespace and preserves case and leading zeroes. The response includes the item and unit public IDs, item SKU and names, tracking mode, barcode, decimal string conversion factor, and sell and purchase flags. Missing or inactive barcodes, items, units and item-unit mappings return HTTP 404.

## Checkout example (illustrative)
```json
{"transaction_id":"550e8400-e29b-41d4-a716-446655440000","register_session_id":"rs-123","draft_version":4,"lines":[{"item_unit_id":"iu-1","quantity":"2.000000"}],"payments":[{"method":"CASH","amount":"100.00","currency":"EGP"}]}
```
Server recomputes price/tax/permissions, rejects mismatch or requests confirmation, returns document ID, posting state, receipt reference and external status. Repeated same key/payload returns original result; changed payload with same key conflicts.

## Adapter architecture
Provider adapter interface: validate configuration, health check, submit, query status, normalize response, verify callback, reconcile. Durable outbox/inbox, unique event IDs, capped retries, dead-letter review, credential rotation and redacted request/response diagnostics. Never retry unknown payment blindly. Provider-specific capability flags.

| Integration | Stage | Required validation |
|---|---|---|
| ETA e-invoice/e-receipt | S1 | Current official SDK/schema, codes, signing/auth, taxpayer/POS registration, offline rules, test environment |
| SMS | S1 | Provider contract, sender registration, delivery callback and consent |
| WhatsApp | S1 notifications / S8 commerce | Authorized business API, templates, opt-in, webhook validation |
| Payments | S1 basic / later adapters | Provider sandbox, idempotency, settlement, refunds, unknown outcomes; no raw card data |
| Fingerprint | S1 | Device model, SDK/protocol, network, time zone, event deduplication |
| Printers/scanners/drawers | S1 | Actual devices, Arabic raster/native fonts, secure Windows agent, receipt routing |
| Scales/RFID/sensors | S4/S5+ | Device protocols, accuracy and calibration |
| E-commerce/delivery | S8 | Partner access, order IDs, stock sync and reconciliation |
| AI providers | S11 | Opt-in, data controls, budget, scoped tools, no automatic posting |

## Device agent
Enroll device with scoped credentials; prefer outbound HTTPS to server; local browser bridge binds loopback with origin allowlist and authenticated requests. Only allow registered printer/drawer/device commands, no arbitrary shell. Queue print jobs with unique IDs and report uncertain outcomes. Signed updates and revocation supported.

## Contract deliverables before integration coding
Vendor source/version, request/response schemas, auth, sandbox credentials outside repo, error matrix, retry and reconciliation rules, test evidence and operational owner. This document does not claim actual provider API compatibility.
