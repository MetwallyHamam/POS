# BH-DOC-001 — Master Business Requirements Document

Version: 0.1 | Status: Proposed baseline for approval | Product: AEye system

## Vision and scope
A unified, modular, bilingual POS and business management platform for independent businesses, groups, organizations and branches. Deliver commercially usable industry packages incrementally, starting with General Retail. The Python backend and web frontend must both be published through IIS. Microsoft SQL Server is the required application database. React and the remaining implementation choices are proposed. Core operation must never depend on paid AI. AI is the final stage.

## Stakeholders and outcomes
| Stakeholder | Outcome |
|---|---|
| Owner/group manager | Consolidated sales, margin, cash, inventory and branch KPIs |
| Branch manager | Operational control, approvals and reconciliation |
| Cashier/salesperson | Fast barcode and touch checkout, returns, reliable receipts |
| Warehouse/procurement | Accurate stock, units, costs, purchasing and traceability |
| Finance | Balanced postings, settlement and tax reconciliation |
| HR | Attendance, shifts, fingerprint events and transparent KPIs |
| Restaurant staff | Table, waiter, recipe and kitchen workflows |
| Pharmacist | Batch, expiry and controlled dispensing workflows |
| Administrator/auditor | Scoped access, audit, recoverability and safe updates |
| Customer | Accurate prices, receipts, communication and convenient orders |

## Mandatory business requirements
| ID | Requirement |
|---|---|
| BR-001 | Multiple organizations and branches, with enforced data isolation and configurable shared catalog policies |
| BR-002 | English and Arabic from foundation: RTL/LTR, UI, master data, messages, reports and print |
| BR-003 | PC, mobile and tablet; keyboard, scanner and touch interaction |
| BR-004 | Shared item, unit, barcode, pricing, stock, sales, payment, CRM and finance engines |
| BR-005 | Cashier registers, cash movements, shifts, returns and reconciliation |
| BR-006 | Purchasing, suppliers, stock transfers, counts, adjustments and costing |
| BR-007 | Egyptian electronic invoice/receipt integration as applicable; validate current official requirements before go-live |
| BR-008 | SMS, WhatsApp and email through replaceable providers; consent and delivery tracking |
| BR-009 | Dynamic thermal/A4 receipts, barcode labels, reports and dashboards |
| BR-010 | Employee records, attendance, shifts, fingerprint integration and KPIs |
| BR-011 | Profile privileges, organization/branch scope, approvals and audit |
| BR-012 | Scheduled backups, maintenance, monitoring and versioned updates |
| BR-013 | Restaurants: tables, meals, ingredients, modifiers, kitchen and split bills |
| BR-014 | Pharmacies: drug attributes, batches, expiry, FEFO, recall and authorized dispensing |
| BR-015 | AI optional, cost-controlled and final stage only |
| BR-016 | Offline sales with bounded risk and reconciliation (proposed) |
| BR-017 | Industry activation and configuration templates; no duplicated business engines (proposed) |

## Release boundaries
S0 Foundation; S1 General Retail; S2 Restaurants; S3 Cafés/Bakeries; S4 Supermarkets; S5 Pharmacies; S6 Wholesale/Distribution; S7 Services; S8 Unified Commerce; S9 Enterprise/Franchise; S10 Non-AI Automation/BI; S11 Optional AI. Each release preserves earlier industries. See BH-DOC-010 for gates.

## Business policies
Posted financial and inventory transactions are corrected by reversal, never physical deletion. Store original prices, discounts, tax and costs. Stock movement ledger is authoritative. Every write checks permissions and scope server-side. Approval thresholds and business calendars are configurable. Employee shifts, register sessions and business days are separate concepts. Arabic content must not depend on browser auto-translation.

## Success measures
Pilot completion of procure-to-stock-to-sale-to-return-to-close, reconciliation without unexplained differences, zero cross-tenant exposure in tests, bilingual acceptance, tested recovery and successful supported device workflows. Numeric targets in SRS are provisional pending pilot workload.

## Exclusions and decisions
No production AI, full payroll, advanced pharmacy clinical advice, or all-industry rollout in S1. Proposed commercial licensing, tenancy topology, accounting depth, costing policy, offline limits, supported printers/fingerprint devices and tax applicability require approval. Provider contracts and regulatory validation are external dependencies.

## Change control
Record change ID, requirement IDs, rationale, affected releases/data/API/security, cost and test impact; product owner approves before implementation. Baseline versions are tagged in Git. No implied approval from this draft.
