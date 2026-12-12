# BH-DOC-010 — Phased Development Plan and Acceptance Criteria

Version 0.1 | Industry-based roadmap; release numbers provisional. No effort estimate until detailed discovery and team capacity are known.

| Stage | Release | Scope | Exit gate |
|---|---|---|---|
| S0 | Foundation | Architecture proof, tenancy, localization, security, audit, jobs, installer/backup/update skeleton | Clean install, frontend and API accessible through IIS, SQL Server read/write and migration smoke tests, scope isolation, Arabic/English, recovery |
| S1 | V1 Retail | Catalog, units, barcode, pricing, inventory, procurement, POS, payments, cashier, CRM, finance, HR/shifts/fingerprint, tax, messaging, print, reporting, offline | Full retail lifecycle, balanced postings, real device tests, applicable ETA sandbox/compliance validation and pilot sign-off |
| S2 | V2 Restaurants | Tables, menus, recipes, kitchen, waiter, delivery, QR | Order to payment and ingredient consumption exactly once; table transfers/splits tested |
| S3 | V3 Cafés/Bakeries | Counter, queue, modifiers, bakery production, kiosk | Pickup flow, production yield and waste reconciliation |
| S4 | V4 Supermarkets | High-volume POS, scales, weighted barcode, shelf labels, advanced stock | Agreed throughput and concurrency targets, scale and stock validation |
| S5 | V5 Pharmacies | Medicine attributes, FEFO, batch/expiry, prescription controls, recalls | Expired/quarantined stock blocked, recall traceability and pharmacist/legal review |
| S6 | V6 Distribution | B2B credit, orders, warehouse fulfillment, route and collections | Partial dispatch, proof of delivery and balance reconciliation |
| S7 | V7 Services | Appointments, resources, work orders, packages | No double-booking, completion and materials/finance posting |
| S8 | V8 Commerce | Online/WhatsApp orders, payment links, portal, unified channels | Idempotent external orders, stock reservation, fulfillment and settlement |
| S9 | V9 Enterprise | Franchise, central control, consolidated finance, advanced HR, licensing | Group scope isolation, consolidation validation, controlled fleet upgrades |
| S10 | V10 Automation/BI | Rule engine, designers, statistical forecasting, risk alerts, what-if | Dry-run, approval, explainable calculations, no paid AI dependency |
| S11 | V11 AI | Optional assistant, OCR, voice, recommendations | Disabled by default, scoped data, budget limits, human review and non-AI regression |

## S0 work packages
WP0.1 approve scope and decisions; WP0.2 compatibility spike (Python/SQL/IIS, Arabic thermal, device SDK); WP0.3 repo/CI, design system/i18n; WP0.4 tenant/identity/permission/config; WP0.5 audit/outbox/jobs; WP0.6 deployment/backup/update/health; WP0.7 security and acceptance tests. Exit requires approved physical data design for S1.

## S1 work packages in dependency order
WP1.1 product/unit/barcode and imports -> WP1.2 pricing/tax calculation -> WP1.3 stock ledger/costing/procurement -> WP1.4 register/POS/payment and atomic posting -> WP1.5 returns/finance/CRM -> WP1.6 HR/attendance/shifts -> WP1.7 printer/label designer and messaging/ETA adapters -> WP1.8 offline policy and reconciliation -> WP1.9 reports/dashboards -> WP1.10 load/security/localization/UAT/pilot. Design offline identity, accounting and integrations early; do not postpone their architecture until implementation.

## Quality gates for every release
Approved requirement IDs and workflows; reviewed migration/API/UI contracts; automated unit/integration/end-to-end tests; security/tenant and concurrency tests; Arabic/English and responsive tests; measured performance; backup/restore and upgrade rehearsal; documentation; business UAT; pilot defect triage. No unresolved critical defects or unexplained financial/stock discrepancies. External integrations require actual sandbox and operational approval.

## S1 acceptance scenarios
| Test | Scenario | Expected |
|---|---|---|
| AC-01 | Two tenants request same record ID | Unauthorized scope denied |
| AC-02 | Purchase 10 cartons of 24 units, sell 2 units | 238 base units remain |
| AC-03 | Two cashiers compete for final unit | Stock policy enforced atomically |
| AC-04 | Change price after invoice | Historical values unchanged |
| AC-05 | Retry checkout same ID | One invoice and one set of postings |
| AC-06 | Partial return twice | No excess refund/stock increase |
| AC-07 | Close cash with variance | Authorized approval required |
| AC-08 | Overnight attendance | Correct shift/business date |
| AC-09 | ETA timeout and retry | No silent success or duplicate submission |
| AC-10 | Arabic/English thermal print | Readable and correct totals/layout |
| AC-11 | Offline reconnect/replay | Deduplication and visible conflict handling |
| AC-12 | Restore and upgrade | Reconciled data and supported version |

## Governance
Track stage, feature, requirement, dependency, owner, test, status and approval. Maintain stable branches/releases for existing customers while developing next industry. Changes require impact assessment. Commercial release is a gate, not an automatic result of code completion.

## Stage 0 status on the development PC

| Work package | Verified or pending |
|---|---|
| WP0.1 Decisions | IIS publication, SQL Server and General Retail first are recorded. The first migration uses a shared database (D04). Shared catalog policy remains open. |
| WP0.2 Compatibility | IIS 10 serves the frontend and starts Python 3.11 through HTTP Platform Handler. The backend queries SQL Server Standard 15.0.2220.5 through ODBC Driver 18 using its IIS Windows identity. A SQL probe created and altered a table, wrote and read Arabic text in an NVARCHAR column, and rolled back the changes. The SQL migration suite passed on an empty database. Framework compatibility and device SDK tests remain open. The development PC has PDF, OneNote and AnyDesk printer queues, with no configured thermal printer. |
| WP0.3 Repository and localization | Initial commit is on main. The published frontend and backend have separate folders under AEye/Release. Live SQL files in AEye/DB are excluded from Git. The published UI script passed English and Arabic string checks and LTR/RTL switching. Chrome displayed the English LTR and Arabic RTL sign-in layouts with the server timestamp. CI and the production framework decision are pending. |
| WP0.4–WP0.5 Application foundation | The tenant tables, scoped permission checks, audit storage and durable outbox are installed. Database smoke tests covered lease claims, retry scheduling and expired-claim review. Local sign-in, scoped organization, branch and warehouse visibility, revocation and session audit events passed through IIS. Per-action authorization for business endpoints, business audit producers and the integration worker service are pending. |
| WP0.6–WP0.7 Operations and acceptance | Local IIS liveness and database readiness passed. SQL backup, checksum verification, isolated restore, integrity check and clean migration replay passed. A fresh loopback IIS site and application pool passed frontend, SQL readiness and backend source blocking on this PC. A separate host, production HTTPS and final acceptance remain pending. |

The first tenant migration uses a shared AEye database. SQL Server rejects cross-organization warehouse references. Tenant-scoped reads and writes require application authorization and dedicated isolation tests before user access is enabled. Accounting (D05), offline rules (D06) and hardware selection (D07) remain open for their dependent work packages.

The [General Retail physical schema proposal](05-Database-Architecture-ERD.md#general-retail-physical-schema-proposal) records the accepted catalog ownership and code rules. Migration 008 is applied and passed clean installation, replay and database constraint checks. Migration 009 adds tenant-authorized item creation and barcode lookup. It passed clean installation, replay and loopback HTTP tests against isolated SQL Server using the restricted runtime role. Migration 009 is applied to the local AEye database. Both catalog routes reached SQL Server through IIS and returned the expected HTTP 401 for an unrecognized session. SQL readiness and Python source blocking also passed. The full catalog editor and imports remain pending. Pricing, stock, checkout and finance policies still require decisions before their dependent migrations.

Migration 010 adds bilingual categories and allows items to belong to multiple categories in their organization. Isolated SQL Server HTTP tests covered category creation, duplicate codes, retry behavior, assignment, clearing links and tenant isolation. Migration 010 is applied to the local AEye database. IIS forwarded all four category operations to SQL Server and returned HTTP 401 for an unrecognized session.

Migration 011 and the organization workspace form require a category when creating an item. Operators can enter an item code or leave it blank to use the selected category's sequence and digit setting. Isolated SQL Server tests covered retries, manual codes, separate category sequences, changes to the digit setting and concurrent creation. A browser test with fixture responses covered required category selection, the digit setting, and both item-code paths. Migration 011 is applied locally, and IIS served the form and reached SQL Server through the updated routes. Signing in to the local form requires an active operator with organization-level catalog permissions.

Migration 012 adds searchable item listing and versioned updates to item names and active status. The organization workspace also lets operators edit category assignments for existing items. Isolated SQL Server HTTP tests passed for paging, literal search, tenant isolation, deactivation, and stale edit rejection. Migration 012 is applied locally. IIS served the editor and both item routes reached SQL Server.

Migration 013 adds audited barcode assignment and removal for existing items. Isolated SQL Server tests covered leading zeroes, case-sensitive lookup, retries, duplicate prevention, removal, and tenant isolation. Browser fixture tests covered adding and removing a code. Migration 013 is applied locally and both barcode management methods reached SQL Server through IIS.

Migration 014 adds editable alternate-unit conversions, sell and purchase flags, and barcode assignments to active item units. Isolated SQL Server tests covered decimal precision, base-unit protection, cross-organization unit rejection, barcode lookup with alternate conversion factors, and mapping deactivation and reactivation. Browser fixture tests covered conversion and barcode entry. Migration 014 is applied locally and the unit and barcode routes reached SQL Server through IIS.

Migration 015 adds CSV imports for new items with explicit SKUs, category and base-unit codes, bilingual names, and optional base-unit barcodes. The workspace has a CSV template, preview, row errors, and a separate import action. Isolated SQL Server tests passed for rejected batches, duplicates, Unicode, retry behavior, tenant scope, and audit events. Browser fixture tests passed for preview and confirmation. Migration 015 is applied locally and the import route reached SQL Server through IIS.

Migration 016 adds an explicit CSV update mode for existing SKUs. It updates supplied names and adds category and barcode assignments while preserving stored base units. Isolated SQL Server tests passed for rollback on row errors, barcode collisions, preservation of existing links, and retries. The update selection and preview passed a browser fixture test. Migration 016 is applied locally, and preview and commit requests reached SQL Server through IIS.

Migration 017 adds an Excel price workflow for selected items and categories and a current price lookup. Imports preserve price history by closing the previous interval at the new start. Excel round-trip checks covered item overrides, category prices, effective dates and formula rejection. Isolated SQL Server checks covered restricted-role authorization, category selection, tenant isolation, atomic imports, idempotency, audit, and lookup before a scheduled cutover. Migration 017 is applied locally and IIS serves the updated workspace and route. Branch and tier price lists, tax policy assignment, and checkout posting remain pending.
