# 1360: Subscriptions bill a tenant's customers through invoices

- Status: accepted
- Date: 2026-12-11
- Summary: Subscriptions bill a tenant's own customers through the invoices block, with idempotent periods, day proration and a pro forma that rolls back

## Context

The `billing` block serves the platform's own plans: the organizations that use
a SaaS built on better-supabase pay it. A business that sells on repeat to its
own customers (a gym, a maintenance contract, a box) had no block for it. CK-N1
and BS-N1 ask for plans, recurring invoices through the invoices block,
mandates and saved methods through the payments provider v2 of BS-I3,
proration, pause and cancel, and dunning hooks. The two concepts must not merge:
`billing` bills a tenant, and the new block bills the tenant's customers.

## Decision

- A new block `subscriptions` with the SQL module of the same name. It requires
  `memberships`, `permissions`, `subjects`, `state-machine` and `invoices`, and
  integrates `outbox` and `audit`. It reuses no table of `billing`.
- Seven tables: plans, plan prices (pricelist and currency), subscriptions,
  lines, periods, events and changes. A subscription copies its plan's terms at
  signup. The status (`draft`, `active`, `paused`, `closed`) runs on the
  `state-machine` block through `contributes["state-machine"]`.
- A billing run bills a period once. The `(subscription, period_no)` pair is
  unique and the insert uses `on conflict do nothing`, so a repeated or
  concurrent run creates nothing new. The invoice goes through
  `create_invoice` and `issue_invoice`, so numbering, taxes and ledger posting
  stay in the invoices block. At most `maxCatchUp` periods bill per
  subscription and run.
- Proration counts days. A line's amount for a partial period is its amount
  times the days it applies over the nominal days of the period. An upsell bills
  the rest of the current period at once. A termination bills the current
  period in full and the last one by the days it serves, and refuses every later
  change except removing a line (`SUBSCRIPTION_TERMINATING`). An index
  correction adds the difference for past periods to the next invoice.
- A pro forma run executes the same function and raises the private SQLSTATE
  `BS204` inside a sub-block, which rolls back every row it wrote and returns the
  result built before the raise. The preview cannot drift from the real run
  because it is the real run.
- Charging is TypeScript, as in `donations`: `collect` lists the periods that
  wait, calls `chargeSavedMethod` with the idempotency key
  `subscription:<period>:<attempt>` and the `retry` schedule, and records the
  outcome with `record_subscription_charge`. A decline with no try left, or a
  reversal, sets `in_exception` on the subscription, the run skips it, and a
  person clears it. `onChargeFailed` and the SQL hook
  `after_subscription_charge_failed` are the dunning entry points. The SQL
  does no provider call.
- MRR, ARR and retention come from the SQL function `subscription_metrics`. The
  `metrics` block is configured by the app and takes no contribution from a
  block, so the block exposes the measure itself.

## Alternatives considered

- Extend `billing` with a customer mode. Rejected: its tables key on the
  organization as the payer and carry the platform's plan and entitlement
  model, so a second payer would touch every function.
- Create the invoice lines from a recurring-invoice template in the invoices
  block. Rejected: the invoices block has no schedule, and proration, pause and
  termination are subscription facts.
- Compute a pro forma with a separate read function. Rejected: two code paths
  for the same arithmetic drift apart.

## Consequences

An app that sells on repeat installs one block and one cron job (`bill`, then
`collect`). The proration is by day, so a month of 28 and one of 31 days bill
different amounts for a mid-period change, which is what the customer sees on
the invoice. A paused subscription does not bill the days between its last
billed period and its resume date. Revisit if a customer needs those days
billed or a credit note for a downgrade.
