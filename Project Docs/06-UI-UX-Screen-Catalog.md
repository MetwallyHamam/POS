# BH-DOC-006 — UI/UX Standards and Screen Catalog

Version 0.1 | Proposed design system, not rendered mockups.

## Design standards
Responsive React/TypeScript proposed; semantic components, consistent spacing, accessible contrast/focus, touch targets around 44px where practical, keyboard navigation, readable tables and loading/empty/error states. Arabic RTL mirrors logical layout while numeric values, identifiers and barcodes retain appropriate direction. Locale switch retains current route and draft. Use translation keys, not hardcoded labels. Theme and branding per organization; light/dark optional. Show branch, user, register, connectivity and business date persistently in POS.

## Navigation and workspaces
Role-based navigation: Home, Sales/POS, Products, Pricing, Inventory, Purchasing, CRM, Finance, People, Reports, Integrations, Administration. Global search and command palette only return authorized records. Mobile prioritizes operational tasks; wide desktop supports keyboard-intensive grids. Hide unavailable actions but enforce security server-side.

## Screen catalog
| Screen ID | Stage | Screen / key actions |
|---|---|---|
| UI-001 | S0 | Login, language, MFA challenge, recovery |
| UI-002 | S0 | Organization/branch switcher and onboarding wizard |
| UI-003 | S0 | Users, roles, permission matrix, scope assignments |
| UI-004 | S0 | Settings, module activation, audit explorer |
| UI-005 | S0 | Maintenance dashboard, backup/restore/update history |
| UI-006 | S1 | Product list/editor, categories, brands, variants, units, barcodes |
| UI-007 | S1 | Smart import wizard, mapping, validation and error download |
| UI-008 | S1 | Pricelist editor, version compare, schedule and approve |
| UI-009 | S1 | Stock overview, ledger, batches, locations, transfers, count |
| UI-010 | S1 | Supplier, PO, goods receiving, invoice matching, returns |
| UI-011 | S1 | Cashier open/register status, cash movements, close/count |
| UI-012 | S1 | POS: scan, search, cart, customer, discounts, hold, payment |
| UI-013 | S1 | Invoice search/detail, return/exchange, reprint |
| UI-014 | S1 | Customer 360, credit, loyalty, consent |
| UI-015 | S1 | Journal, accounts, expenses, periods, settlements |
| UI-016 | S1 | Employees, roster calendar, attendance events/exceptions, KPIs |
| UI-017 | S1 | Tax submission monitor, messaging queue, integration setup |
| UI-018 | S1 | Device enrollment, printer routing/test, diagnostics |
| UI-019 | S1 | Receipt/label designer, bilingual preview and publication |
| UI-020 | S1 | Owner/branch dashboards, report filters, drilldown, exports |
| UI-021 | S1 | Approval inbox, offline sync review, notification center |
| UI-022 | S2 | Floor designer, table map, waiter order, menu/recipe, kitchen display |
| UI-023 | S3 | Counter POS, queue/pickup, bakery production, kiosk |
| UI-024 | S4 | High-speed market POS, scale setup, shelf price and self-checkout |
| UI-025 | S5 | Pharmacy POS with batch/expiry, prescription review, recall |
| UI-026 | S6 | B2B orders, picking/dispatch, collection and routes |
| UI-027 | S7 | Appointment calendar, resource/work order |
| UI-028 | S8 | Web shop, customer portal, digital order control |
| UI-029 | S9 | Group control tower, consolidated finance and advanced HR |
| UI-030 | S10 | Workflow/form/dashboard designer and simulations |
| UI-031 | S11 | Optional AI assistant and usage/cost settings |

## POS interaction contract
Scanner field listens when safe; distinguish scanner input from manual text; unknown barcode opens controlled search, not automatic product creation. Cart displays unit, quantity, price, discount, tax and totals. Shortcuts proposed: F2 search, F4 customer, F8 hold, F9 payment; allow remapping. Confirm destructive/financial actions; prevent double-submit; show payment pending distinctly. Receipt reprint labeled according to policy. Support offline badge and last sync timestamp.

## Acceptance checklist
Test 360px mobile, tablet portrait/landscape and desktop; keyboard-only checkout; both locales; long Arabic names; currency rounding; slow/offline network; denied actions; print on supported 58/80mm and A4 hardware. Actual visual mockups and component tokens require approval before frontend implementation.
