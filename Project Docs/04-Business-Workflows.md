# BH-DOC-004 — Business Workflows and Transaction Lifecycles

Version 0.1 | Draft. S0/S1 workflows are baseline; later workflows are design outlines.

## WF-01: onboarding (FR-ORG-001)
Administrator creates organization -> selects industry -> creates branches/warehouses/registers -> sets language, currency, tax profile -> grants roles -> imports master data -> opening stock/account balances -> validates readiness -> activates branch. Audit configuration changes. No default unrestricted users.

## WF-02: procure to pay (FR-PUR-001)
Requisition Draft -> Submitted -> Approved/Rejected -> PO Open -> Partially Received -> Received -> Closed. Receiving verifies unit, quantities, batch/expiry where applicable and posts stock with source references. Supplier invoice matches PO/receipts; differences require approval. Supplier payment allocates to open balances. Return is separate linked transaction; cancellation allowed only for unposted quantities.

## WF-03: retail checkout (FR-POS-001/FR-PAY-001)
Active register -> draft -> scan/search -> resolve unit, price, tax, stock -> approve exceptions -> confirm payment -> atomically post invoice, inventory, applicable ledger and outbox -> issue receipt -> integration status tracked independently. Cashier may suspend/resume draft; draft is not revenue. Payment timeout becomes Unknown/Pending and must reconcile before retry. External authorization and local posting use durable recovery workflow; no external call within SQL transaction.

```mermaid
stateDiagram-v2
 [*] --> Draft
 Draft --> Suspended
 Suspended --> Draft
 Draft --> PaymentPending
 PaymentPending --> Posted: confirmed and local commit
 PaymentPending --> PaymentReview: timeout or mismatch
 PaymentReview --> Posted: verified success
 PaymentReview --> Draft: verified no charge
 Draft --> Cancelled
 Posted --> PartiallyReturned
 Posted --> FullyReturned
 PartiallyReturned --> FullyReturned
```

## WF-04: returns/exchanges
Find original invoice -> verify remaining refundable line quantity, original payment and policy -> select disposition (sellable/quarantine/waste) -> approval if needed -> post linked return and reverse relevant stock/ledger -> refund via original or authorized method -> queue tax return as applicable. Exchange = linked return + new sale; never overwrite original invoice.

## WF-05: register close (FR-CASH-001)
Open with opening float -> sales/refunds/cash-in/out -> suspend new operations -> blind count -> expected cash = opening + cash sales + cash-in - cash refunds - cash-out -> variance -> approval -> closed. Card settlement is separate reconciliation. Employee attendance and cashier session independent; overnight business date configurable.

## WF-06: inventory transfer/count
Transfer Draft -> Approved -> Dispatched (source decreases, in-transit increases) -> Partially Received -> Received (in-transit decreases, destination increases). Record discrepancy and authorized adjustment. Count snapshot -> blind count -> recount -> approval -> adjustment ledger; never replace balance directly.

## WF-07: price publication
Draft version -> validate units, currency, margin, overlapping dates -> approval -> scheduled/active -> retired. Resolve deterministic priority: eligible customer-specific, customer group, branch/channel, organization default; tie-break priority then reject ambiguous overlaps. Promotion stacking policy explicit. Save price explanation and snapshot at posting.

## WF-08: attendance
Device/manual event -> deduplicate -> match employee -> assign to scheduled shift including overnight -> derive attendance -> exception review -> approved correction -> KPI report. Preserve original event; do not import biometric templates by default.

## WF-09: integrations
Outbox Pending -> Processing -> Accepted/Rejected/RetryScheduled/Unknown -> DeadLetter if exhausted. Use provider correlation, capped backoff, authenticated callbacks, redacted logs and authorized replay. Local invoice status separate from ETA/payment submission status.

## WF-10: offline (proposed)
Device enrolled -> cache versioned catalog/prices -> restricted cash transaction local durable ID -> print marked receipt per compliance policy -> reconnect -> submit idempotently -> validate conflict -> acknowledge or review. Never silently discard or duplicate. Provisional stock cannot guarantee availability across disconnected terminals.

## Later industry workflows
Restaurant: table open -> order -> station tickets -> preparing -> ready -> served -> settlement -> table cleaning/available; version recipe and post consumption once; void requires authorization. Café: counter order -> queue number -> preparation -> pickup; bakery production consumes ingredients and creates finished batches. Pharmacy: identify medicine -> eligible batch FEFO -> pharmacist review if required -> dispense -> post sale; block expired/recall/quarantine. Wholesale: quote -> order -> credit approval -> reserve -> pick -> dispatch -> delivery -> invoice/collection. Services: appointment -> resource allocation -> work order -> completion -> invoice. Commerce: channel order -> dedupe -> fulfillment routing -> payment -> delivery/collection. Enterprise: intercompany source/destination documents and reconciliation; no cross-entity stock shortcut.
