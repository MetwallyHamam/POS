# BH-DOC-005 — Database Architecture and ERD

Version 0.1 | Logical design, not executable DDL. Microsoft SQL Server is required. Final physical schema requires workload and tenancy decisions.

## Standards
Schemas: core, sec, catalog, pricing, inv, procure, sales, pay, crm, fin, hr, integ, audit, ops; later res, pharm, commerce. Use BIGINT internal keys and UUID public/offline IDs as appropriate. Every tenant-owned entity carries OrganizationID; branch-owned entities also carry BranchID. Composite foreign keys enforce organization consistency where feasible. Use NVARCHAR, DECIMAL(19,4) money and DECIMAL(19,6) quantity as provisional precision, DATETIME2 UTC and separate business date, rowversion for optimistic concurrency. Define currency-specific rounding centrally. Never use float for money. No NOLOCK on authoritative financial/stock operations.

## Logical ERD
```mermaid
erDiagram
 BUSINESS_GROUP ||--o{ ORGANIZATION : contains
 ORGANIZATION ||--o{ BRANCH : operates
 ORGANIZATION ||--o{ ITEM : owns
 ORGANIZATION ||--o{ CUSTOMER : owns
 ORGANIZATION ||--o{ SUPPLIER : owns
 BRANCH ||--o{ WAREHOUSE : contains
 WAREHOUSE ||--o{ STOCK_LOCATION : contains
 ITEM ||--o{ ITEM_UNIT : has
 UNIT ||--o{ ITEM_UNIT : defines
 ITEM_UNIT ||--o{ BARCODE : identifies
 PRICELIST ||--o{ PRICE_LINE : contains
 ITEM_UNIT ||--o{ PRICE_LINE : priced
 ITEM ||--o{ BATCH : tracks
 ITEM ||--o{ STOCK_MOVEMENT : moves
 STOCK_LOCATION ||--o{ STOCK_MOVEMENT : records
 BATCH o|--o{ STOCK_MOVEMENT : traces
 SUPPLIER ||--o{ PURCHASE_ORDER : supplies
 PURCHASE_ORDER ||--o{ PURCHASE_LINE : contains
 PURCHASE_ORDER ||--o{ GOODS_RECEIPT : fulfills
 GOODS_RECEIPT ||--o{ RECEIPT_LINE : contains
 BRANCH ||--o{ REGISTER : operates
 REGISTER ||--o{ REGISTER_SESSION : opens
 EMPLOYEE ||--o{ REGISTER_SESSION : operates
 REGISTER_SESSION ||--o{ INVOICE : posts
 CUSTOMER o|--o{ INVOICE : purchases
 INVOICE ||--|{ INVOICE_LINE : contains
 ITEM_UNIT ||--o{ INVOICE_LINE : sold_as
 INVOICE ||--o{ PAYMENT_ALLOCATION : settled_by
 PAYMENT ||--o{ PAYMENT_ALLOCATION : allocates
 INVOICE ||--o{ RETURN_DOCUMENT : reverses
 JOURNAL ||--|{ JOURNAL_LINE : contains
 ACCOUNT ||--o{ JOURNAL_LINE : posts_to
 EMPLOYEE ||--o{ SHIFT_ASSIGNMENT : scheduled
 EMPLOYEE ||--o{ ATTENDANCE_EVENT : records
 USER_ACCOUNT ||--o{ USER_ROLE_SCOPE : assigned
 ROLE ||--o{ USER_ROLE_SCOPE : grants
 ROLE ||--o{ ROLE_PERMISSION : includes
 PERMISSION ||--o{ ROLE_PERMISSION : defines
 ITEM ||--o{ RECIPE_VERSION : meal
 RECIPE_VERSION ||--o{ RECIPE_COMPONENT : contains
 ITEM ||--o{ RECIPE_COMPONENT : ingredient
```

## Entity dictionary (key fields)
| Entity | Key fields and constraints |
|---|---|
| Organization/Branch | ID, GroupID, Code, NameAR/EN, timezone, currency; scoped unique code |
| UserRoleScope | UserID, RoleID, OrganizationID, optional BranchID; deny by default |
| Item | ItemID, OrganizationID, Code, NameAR/EN, Type, BaseUnitID, tracking policy, active |
| ItemUnit/Barcode | ItemUnitID, ItemID, UnitID, factor > 0; barcode unique in defined scope |
| Pricelist/PriceLine | Scope, priority, validity, currency, status; ItemUnitID, quantity tier, price; prevent ambiguous overlap |
| StockMovement | ID, Org/Branch, ItemID, LocationID, BatchID, signed base qty, valuation, source type/ID/line, event ID, UTC; immutable |
| StockBalance | Org, location, item, batch, on-hand, reserved, rowversion; derived/reconciled projection |
| Batch | ItemID, lot code, expiry, status; scope-specific uniqueness |
| PurchaseOrder/Receipt | Supplier, branch, status, lines, quantities, unit snapshots and source links |
| Invoice/InvoiceLine | Public UUID, scoped document number, business date, session, customer, status; quantity, unit factor, price, discount, tax, cost snapshots |
| Payment/Allocation | Provider reference, method, currency, amount, status, invoice allocation; unique idempotency reference |
| ReturnDocument/Line | Original invoice/line, qty, disposition, amount, approval, reversal links |
| RegisterSession | Register, cashier, business date, open/close, float, count, variance; one active session per register policy |
| Journal/JournalLine | Source ID, period, posting rule version, account, debit/credit, cost center; balanced before posting |
| AttendanceEvent | DeviceID, external event ID, employee mapping, UTC, raw metadata; immutable unique event |
| ShiftAssignment | Employee, start/end UTC, local date, shift definition, breaks |
| Outbox/Inbox | UUID, type, payload version, scope, attempts, next attempt, status, correlation; unique provider event |
| AuditEvent | Actor, scope, event, record reference, redacted before/after, reason, UTC; append-only |
| TemplateVersion | Type, locale, size, scope, version, layout JSON, publish status |

## Integrity and performance
Atomic sale/return/ledger/outbox posting; lock stock keys in deterministic order or use validated optimistic concurrency. Unique source-event keys prevent duplicate posting. Index scoped lookups (OrgID, BranchID, date), barcode, item/unit, stock key, provider reference, queue status/next attempt. Validate actual execution plans; avoid speculative excessive indexes. Use reporting views or snapshots for heavy reports. Never grant application sysadmin. Separate migration identity; encrypted backup and documented recovery.

## Open design decisions
Shared database versus isolated tenant databases; exact document numbering and tax identity rules; FIFO versus weighted average scope; price/tax rounding; accounting chart and periods; stock reservation/negative policy; retention; expected load. Produce physical ERD, migration scripts and data dictionary after approval. Later schemas extend shared items/orders/ledger without duplicating them.
