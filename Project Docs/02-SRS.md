# BH-DOC-002 — Software Requirements Specification

Version 0.1 | Draft | Detailed baseline: S0/S1; later industries are planned extensions.

## Functional requirements
Each requirement is mandatory in its assigned stage unless marked proposed. All mutations require scoped authorization, validation and audit as appropriate.

| ID | Stage | Requirement | Acceptance criterion |
|---|---|---|---|
| FR-ORG-001 | S0 | Create group, organization, branch, warehouse and scoped settings | Two organizations cannot read/write each other's data; branch overrides obey locked settings |
| FR-AUTH-001 | S0 | Authenticate, manage profiles and scoped permissions | Denied requests return 403 without leaking data; logout revokes session |
| FR-LOC-001 | S0 | Switch Arabic/English and RTL/LTR | Forms, navigation, errors and print render correctly in both languages |
| FR-AUD-001 | S0 | Append audit of critical operations | Actor, scope, timestamp, reason and correlation retrievable; secrets redacted |
| FR-CFG-001 | S0 | Activate industry modules and inherit settings | Disabled module inaccessible through UI and API |
| FR-DEP-001 | S0 | Publish the web frontend and backend API through IIS and use Microsoft SQL Server as the application database | The frontend loads through IIS, an API request through IIS succeeds, and a backend smoke test writes and reads data in SQL Server |
| FR-OPS-001 | S0 | Install, backup, restore and upgrade | Clean install and test restore pass; upgrade preserves records |
| FR-ITEM-001 | S1 | Create item with units, variants and barcodes | Scan resolves exact item/unit; duplicate barcode policy enforced |
| FR-PRICE-001 | S1 | Resolve effective price by scope, channel, customer, unit and quantity | Deterministic price and explanation; historical invoices unchanged |
| FR-INV-001 | S1 | Post immutable stock movements and calculate availability | Receipt/sale/return/transfer reconcile to ledger; concurrent sales respect stock policy |
| FR-PUR-001 | S1 | Purchase order, partial receipt, supplier invoice and return | Remaining quantity and supplier balances reconcile |
| FR-POS-001 | S1 | Scan/search, change quantity, suspend/resume and checkout | Authorized cashier completes transaction by keyboard or touch |
| FR-POS-002 | S1 | Apply discount and price override within authorization | Exceeding limit triggers approval, no bypass through API |
| FR-PAY-001 | S1 | Record split payments and external status | Payment sum reconciles; unknown provider result cannot create duplicate charge |
| FR-RET-001 | S1 | Return against original invoice | Cannot exceed remaining refundable quantity/amount; inventory disposition recorded |
| FR-CASH-001 | S1 | Open, move cash, count and close register | Expected versus counted cash calculated and variance approved |
| FR-CRM-001 | S1 | Maintain customer and purchase history, credit limits | Credit policy enforced; communication consent retained |
| FR-FIN-001 | S1 | Post balanced accounting entries for supported transactions | Debit equals credit; source and reversal linked; closed periods protected |
| FR-HR-001 | S1 | Manage employee, attendance, work shifts and KPI reports | Overnight shifts correctly matched; corrections separately audited |
| FR-HR-002 | S1 | Import fingerprint attendance events through adapter | Duplicate event ignored; unmatched employee flagged; model compatibility validated |
| FR-PRN-001 | S1 | Version receipt/label templates and route print jobs | Arabic and English thermal/A4 samples accepted on supported devices |
| FR-TAX-001 | S1 | Queue applicable ETA documents and reconcile responses | Official test scenarios pass; retries idempotent; rejected docs visible |
| FR-MSG-001 | S1 | Queue SMS/WhatsApp/email with templates and consent | Delivery status tracked; failed sends retried within policy |
| FR-RPT-001 | S1 | Sales, stock, profit, cashier, HR dashboards and exports | Totals reconcile to source data and respect scope |
| FR-OFF-001 | S1 | Proposed bounded offline cash sales with replay | Duplicate replay does not double post; conflicts routed for review |
| FR-RES-001 | S2 | Tables, recipes, modifiers and kitchen tickets | Order routed to station; consumption occurs once at configured event |
| FR-CAF-001 | S3 | Counter orders, queue, bakery production | Pickup status and production/waste reconcile |
| FR-MKT-001 | S4 | Weighted barcodes, scales and rapid checkout | Weight parsed per configured scheme; price verified |
| FR-PHR-001 | S5 | Batch, FEFO, recall and prescription controls | Expired/quarantined stock blocked; pharmacist authorization enforced |
| FR-WHL-001 | S6 | B2B credit, picking, dispatch and collections | Partial fulfillment and account balances reconcile |
| FR-SRV-001 | S7 | Appointment, resources, work orders | Resource conflicts prevented; service materials posted |
| FR-COM-001 | S8 | Unified digital order channels | Unique external order IDs and scoped fulfillment |
| FR-ENT-001 | S9 | Group purchasing, consolidated reporting, advanced HR | Separate books and elimination rules validated |
| FR-AUTO-001 | S10 | Rule-based automation and forecasting | Rule versions, dry runs, execution history and loop prevention |
| FR-AI-001 | S11 | Optional Arabic/English assistant and OCR | Off by default; scoped read tools, cost caps and human review |

## Nonfunctional requirements (proposed targets)
| ID | Target and test |
|---|---|
| NFR-PERF-001 | Barcode lookup p95 <= 250 ms and checkout posting p95 <= 2 s on agreed LAN/pilot workload, excluding external providers |
| NFR-LOAD-001 | Initial test: 20 concurrent terminals, 100k items, 1m historical invoice lines; revise against actual deployment |
| NFR-SEC-001 | TLS, least privilege, secure session, CSRF as appropriate, parameterized queries, no secrets in logs; threat model and tenant isolation tests |
| NFR-REL-001 | Atomic local posting, durable outbox, idempotency and concurrency tests; provider outage cannot silently corrupt state |
| NFR-REC-001 | Proposed RPO 15 minutes and RTO 4 hours where infrastructure permits; demonstrate recovery |
| NFR-UX-001 | Keyboard checkout, responsive 360px+ layouts, accessible focus and contrast, Arabic/English visual tests |
| NFR-MNT-001 | Versioned migrations, health endpoints, structured logs, repeatable install/update/restore |
| NFR-DATA-001 | Decimal money/quantity, offset-bearing server-local timestamps plus a separate business date, Unicode, explicit retention policies |

## Failure behavior
Validation errors identify fields; insufficient access denies by default; conflicts return explicit status; external timeouts become pending/unknown, not success. Never hold a database transaction while waiting on a provider. Failed printing does not reverse a committed sale. Offline transactions are not shown as centrally posted until acknowledged.

## Traceability and testing
Requirement IDs appear in stories, migrations, API specs and test cases. Each PR includes positive, negative, scope and relevant concurrency tests. Later-stage requirements must be expanded into detailed actor/precondition/input/output/exception contracts before coding.
