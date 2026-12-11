# BH-DOC-007 — Security and Privilege Matrix

Version 0.1 | Proposed default roles; permissions are explicit, scoped and configurable.

## Authorization model
User -> role/profile -> permission -> organization/branch/warehouse scope -> record/action/field/limit checks. Deny by default; UI visibility is not authorization. Explicit sensitive actions require approval or step-up authentication where configured. Support administrator access only with authorized, time-limited, audited scope. No role bypasses tenant boundaries implicitly.

| Permission | Owner | Branch mgr | Cashier | Inventory | Finance | HR | Auditor | IT |
|---|---|---|---|---|---|---|---|---|
| org.settings.manage | A | R | - | - | - | - | R | T |
| security.roles.manage | A | - | - | - | - | - | R | T |
| catalog.item.manage | A | A | R | A | R | - | R | - |
| pricing.publish | A | P | - | - | P | - | R | - |
| pos.sale.create | - | A | A | - | - | - | R | - |
| pos.discount.override | P | P | L | - | - | - | R | - |
| pos.return.create | - | A | L | - | - | - | R | - |
| cashier.session.operate | - | A | A | - | - | - | R | - |
| cashier.variance.approve | P | P | - | - | P | - | R | - |
| inventory.movement.post | - | A | - | A | R | - | R | - |
| inventory.adjust.approve | P | P | - | - | P | - | R | - |
| procurement.order.manage | A | A | - | A | R | - | R | - |
| finance.journal.post | - | - | - | - | A | - | R | - |
| finance.period.close | P | - | - | - | P | - | R | - |
| cost.view | R | R | - | L | R | - | R | - |
| crm.customer.manage | A | A | L | - | R | - | L | - |
| hr.attendance.correct | - | L | - | - | - | A | R | - |
| hr.sensitive.view | L | - | - | - | - | A | L | - |
| audit.read | R | L | - | - | L | L | R | T |
| integration.retry | - | L | - | - | L | - | R | T |
| ops.backup.restore | P | - | - | - | - | - | R | T |

A = allowed within assigned scope; R = read only; P = approval authority subject to segregation; L = limited by assigned policy; T = explicitly delegated technical access; - = denied. Later waiter/kitchen/pharmacist roles get dedicated permissions. No self-approval of own high-risk actions by default.

## Security controls
TLS, secure cookies/session or short-lived tokens, CSRF for cookie-auth writes, rate limits, password hashing with supported framework, MFA for privileged users, account lockout safeguards, secrets in protected store, least-privilege SQL and Windows service accounts. Validate file uploads, signed webhooks and agent enrollment; restrict local agent origins and commands. No card PAN/CVV storage. Restrict biometric collection to attendance events. Mask personal data in exports/logs and define retention with legal review.

## Audit specification
Append actor, role/scope, action, target, server-local datetime with offset, terminal, correlation, result, reason and redacted changes. Audit role grants, price changes, returns, discounts, stock corrections, cash variance, attendance corrections, tax retries, backup/restore and updates. Protect audit write/read identities; monitor tampering. Do not log credentials or raw payment secrets.

## Verification
Cross-tenant ID guessing, scope switching, denied API mutations, field leakage, export permissions, disabled modules, concurrent approvals, self-approval, session revocation, device credential rotation and log redaction. Threat model and privacy review required before pilot. Exact retention and approval limits are unapproved configuration decisions.
