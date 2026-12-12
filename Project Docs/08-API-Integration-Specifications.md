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
| GET /items?organization= | Search or list items | catalog.read |
| PUT /items?organization=&item= | Update item names and active status | catalog.item.manage |
| GET /barcodes/resolve?organization=&code= | Resolve item/unit | catalog.read |
| GET /item-barcodes?organization=&item= | List an item's active barcodes | catalog.read |
| PUT /item-barcodes?organization=&item= | Assign or remove a barcode | catalog.item.manage |
| GET /item-units?organization=&item= | List an item's unit conversions | catalog.read |
| PUT /item-units?organization=&item= | Set an alternate-unit conversion | catalog.item.manage |
| POST /item-import?organization= | Preview or commit a CSV item import | catalog.item.manage |
| GET /categories?organization= | List organization categories | catalog.read |
| POST /categories?organization= | Create category | catalog.item.manage |
| GET /item-categories?organization=&item= | List an item's categories | catalog.read |
| PUT /item-categories?organization=&item= | Replace an item's category links | catalog.item.manage |
| PUT /category-item-code?organization=&category= | Set a category's item code suffix width | catalog.item.manage |
| GET /units?organization= | List active base units | catalog.read |
| POST /units?organization= | Create a unit | catalog.item.manage |
| POST /pricing/quote | Calculate price and provenance | pricing.quote |
| POST /price-workbook?organization= | Export Excel prices, preview or commit updates, and look up an active retail price | catalog.item.manage |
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

Send `POST /api/v1/items` with a UUID in the `Idempotency-Key` header and a JSON body containing public UUIDs `category_id` and `base_unit_id` and at least one of `name_ar` or `name_en`. The category and active base unit must belong to the requested organization. Enter `sku` to set the item code manually, or leave it blank to generate it. The optional `tracking_mode` is `None` (default) or `Batch`. The request creates the item, base-unit conversion, category link, and audit event together. HTTP 201 returns the item `id` and `sku`. A UUID in `X-Correlation-ID` is optional. Retrying the same normalized request with the same key returns the original item ID and code. Reusing a key with different data or submitting a duplicate manual SKU returns HTTP 409.

Send `GET /api/v1/barcodes/resolve` with a URL-encoded `code` of up to 64 printable ASCII characters. The lookup trims surrounding whitespace and preserves case and leading zeroes. The response includes the item and unit public IDs, item SKU and names, tracking mode, barcode, decimal string conversion factor, and sell and purchase flags. Missing or inactive barcodes, items, units and item-unit mappings return HTTP 404.

Use `GET /api/v1/item-barcodes?organization=<uuid>&item=<uuid>` to list active barcode assignments and their unit codes and public IDs. Send `PUT` to the same route with `{"code":"000123","is_active":true,"unit_id":"<unit UUID>"}` to assign a barcode to a mapped active unit. Omit `unit_id` to assign a new barcode to the base unit. Set `is_active` to false to remove that item's assignment. Repeating a successful request leaves the same assignment with a single audit event. A code in use by another item or mapped unit in the organization returns HTTP 409. New assignments to inactive items or unavailable item units return HTTP 422.

Use `GET /api/v1/item-units?organization=<uuid>&item=<uuid>` to list base and alternate mappings, including conversion factors as decimal strings and sell, purchase, and active flags. Send `PUT` with `unit_id`, a positive decimal string `factor_to_base` with at most six decimal places, and booleans `can_sell`, `can_purchase`, and `is_active`. The base unit has a fixed factor of one and rejects edits with HTTP 409. Deactivating an alternate mapping keeps its barcode assignments and excludes them from lookup until the mapping is reactivated.

Use `POST /api/v1/item-import?organization=<uuid>` with `{"csv":"<UTF-8 CSV text>","commit":false}` to preview a file with 1–200 item rows. Required columns are `sku`, `category_code`, and `unit_code`, with at least one of `name_en` and `name_ar` populated on each row. The optional `barcode` maps to the base unit. Category and unit codes resolve inside the selected organization. The preview returns `rows`, `ready`, and `errors` with the source line, field, and error code.

Send the same CSV with `commit:true` and a UUID `Idempotency-Key` to create the whole batch in one transaction. The import accepts explicit new SKUs. Existing SKUs and duplicate active barcodes are reported as conflicts, and any invalid row prevents the batch from saving. HTTP 201 returns the number imported. Each created item has an audit event linked to the import correlation ID.

Set `mode:"update"` on preview and commit to match existing items by case-insensitive SKU within the organization. Each row must specify the item's current base unit. Supplied names replace the corresponding names and blank names preserve the stored values. The specified category and optional base-unit barcode are added while preserving existing assignments. Missing SKUs, base-unit changes, and barcodes already assigned to another item or unit produce row errors. All rows must pass before any updates are applied. The response uses the same `imported` count for updated rows.

### Retail price workbooks

Send `POST /api/v1/price-workbook?organization=<uuid>` with a bearer token and a three-letter `currency`. Use `action: "export"` with `items` (SKU array), `categories` (category code array), or both. The response contains a base64-encoded `workbook` in XLSX format with up to 1,000 sellable item-unit rows.

Send the edited workbook as base64 in `workbook` with `action: "preview"` to see affected rows, amounts, start dates and validation errors. Resubmit with `action: "commit"` and a UUID `Idempotency-Key` to apply the workbook atomically. A stale price reference requires a fresh export. Use `action: "quote"` with `sku` and `unit_code` to retrieve the currently effective unit price, price ID and validity dates.

Use `GET /api/v1/items?organization=<uuid>` to list active and inactive catalog items. The optional `search` parameter matches a literal substring in the item code or either name. The response contains up to 50 `items` and a `next` cursor for the next page. Send that cursor as `after` with the same search. Each item includes its `version` for editing.

Use `PUT /api/v1/items?organization=<uuid>&item=<uuid>` with the item's current `version`, an `is_active` boolean, and at least one of `name_ar` and `name_en`. Omitted names are cleared. The response returns the current `version`. If another change has already updated the item, the API returns HTTP 409 and the client must reload before editing. Deactivated items remain visible in the item list and are excluded from barcode lookup.

### Categories

Category routes use the same bearer token and organization-level permissions as the item and barcode routes. Each category has a public UUID, a case-insensitive code unique within its organization, and an Arabic or English name. An item can belong to multiple categories in its organization.

Send `POST /api/v1/categories?organization=<uuid>` with a JSON body containing `code` and at least one of `name_ar` or `name_en`. Creation returns HTTP 201 with the category `id`. Repeating the code with the same names returns the existing ID with HTTP 200. Using the same code with different names returns HTTP 409.

Send `PUT /api/v1/item-categories?organization=<uuid>&item=<uuid>` with `{"category_ids":["<category uuid>"]}` to replace an item's complete category list. An empty array clears the links. The request accepts up to 100 IDs and rejects the entire update if a category belongs to another organization or does not exist. Use GET on the same route to read the item's assigned categories. Category creation and changes to assignments are audited.

Generated codes concatenate the selected category's code and a zero-padded sequence starting at 1. Each category has its own sequence and defaults to eight suffix digits. Category responses include `item_code_digits`. Set it with `PUT /api/v1/category-item-code?organization=<uuid>&category=<uuid>` and a body such as `{"digits":7}`. The allowed range is 1 to 18, and the full item code must fit within 64 characters. A width change applies to future codes and keeps the sequence position. Manual codes keep their supplied value and generated codes skip values already in use.

Send `POST /api/v1/units?organization=<uuid>` with `code` and an Arabic or English name to add a selectable base unit. GET on the same route returns active units.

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
