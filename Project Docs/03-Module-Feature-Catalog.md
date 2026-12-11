# BH-DOC-003 — Module and Feature Catalog

Version 0.1 | Planned scope, not completed functionality. IDs are stable; first delivery stage shown. Later stages extend existing modules.

| Module ID | Module | Stage | Features |
|---|---|---|---|
| M01 | Platform | S0 | Groups, organizations, branches, departments, settings inheritance, industry templates, module flags |
| M02 | Identity/security | S0 | Users, profiles, roles, permission scopes, MFA design, session policies, approvals |
| M03 | Localization | S0 | Arabic/English resources, RTL/LTR, Unicode, translation administration |
| M04 | Audit | S0 | Business/security audit, correlation, export, retention |
| M05 | Operations | S0 | Installer, migrations, update manager, backups, restore, monitoring, logs, job scheduler |
| M06 | Integration core | S0 | Adapter registry, credentials, outbox/inbox, retries, health, webhooks |
| M07 | Product | S1 | Categories, brands, variants, stock/service types, images, supplier mappings, bulk import, duplicate validation |
| M08 | Units/barcodes | S1 | Base/purchase/sales units, conversions, multiple barcodes, camera/USB/Bluetooth scan, label generation |
| M09 | Pricing | S1 | Retail/wholesale/VIP/customer/branch/channel prices, effective dates, tiers, promotions, bundles, margin guard, version/approval |
| M10 | Inventory | S1 | Warehouses, locations, ledger, reservations, transfers, receipts, issue, counts, waste, adjustments, batch/serial/expiry foundation, costing |
| M11 | Procurement | S1 | Suppliers, quotations, requisitions, PO, partial receipt, invoice matching, returns, reorder rules |
| M12 | POS/sales | S1 | Scan/search, keyboard/touch, hold/resume, invoices, returns, exchange, credit, draft recovery, offline policy |
| M13 | Payments/cashier | S1 | Split tender, deposits, registers, cash-in/out, safe, blind closing, variance approval, settlement reconciliation |
| M14 | CRM | S1 | Customers, groups, credit, history, consent, basic loyalty, complaints |
| M15 | Finance | S1 | Chart of accounts, posting rules, journal, AR/AP, expenses, periods, trial balance, P&L foundation |
| M16 | Tax | S1 | ETA e-invoice/e-receipt eligibility, codes, credentials, queue, validation, response reconciliation |
| M17 | HR/shifts | S1 | Employees, departments, job positions, attendance, fingerprint adapter, rosters, overnight shifts, basic KPIs |
| M18 | Communications | S1 | SMS/WhatsApp/email templates, consent, scheduling, delivery and retry |
| M19 | Printing/designer | S1 | Thermal 58/80mm, A4, labels, QR/barcode, drag/drop template blocks, versioning, preview |
| M20 | Device gateway | S1 | Scanner, printer, cash drawer, local Windows agent, enrollment and diagnostics |
| M21 | Reports/dashboards | S1 | Sales, inventory, margin, cash, finance, HR, exports, filters, owner mobile views |
| M22 | Restaurant | S2 | Floor designer, tables, reservations, waiter, menu, recipes/subrecipes, modifiers, KDS, stations, table merge/transfer, split bills, tips, waste, delivery, QR ordering |
| M23 | Café/bakery | S3 | Quick service, sizes, modifiers, queue, pickup display, happy hour, stamp cards, production batches, freshness, weighted products, kiosk, signage |
| M24 | Supermarket | S4 | PLU, weighted barcode, scales, shelf labels, self-checkout, price checker, replenishment, cycle count, loss prevention, high-volume optimization |
| M25 | Pharmacy | S5 | Medicine attributes, ingredients, validated alternatives, FEFO, batch recall, quarantine, prescriptions, pharmacist approval, cold chain, refill reminders |
| M26 | Distribution | S6 | B2B contracts, quotes, orders, territory, commissions, van sales, picking/packing/dispatch, proof of delivery, collection |
| M27 | Services | S7 | Appointments, resources, packages, subscriptions, work orders, materials, service commission |
| M28 | Commerce | S8 | Web shop, WhatsApp orders, payment links, customer portal, order routing, click/collect, cross-branch returns, delivery/e-commerce adapters, advanced loyalty, coupons, gift cards, referrals |
| M29 | Enterprise | S9 | Franchise, central procurement/catalog/pricing, intercompany, consolidation, budgeting, assets, advanced HR, payroll subject to validation, employee self-service, control tower, licensing, deployment fleet |
| M30 | Automation/BI | S10 | No-code rules, workflow/form/dashboard designers, statistical anomalies, ABC/XYZ, RFM, forecast, price simulation, menu engineering, scheduled reports, what-if |
| M31 | AI | S11 | Optional assistant, OCR, voice, product suggestions, executive summaries, conversational support/orders, advanced forecast, provider budgets and governance |

## Feature governance
Use IDs `Mxx-Fnnn` for individual backlog features; map to BR/FR IDs and release. Required fields: name EN/AR, actor, dependencies, priority, status, permissions, screen/API, test and acceptance. Every industry template declares enabled modules and defaults; disabling a module never deletes historical records. Catalog is a proposed inventory, not an approved estimate.
