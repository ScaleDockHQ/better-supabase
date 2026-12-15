# 1351: Charge rules queue pending charges for approval before invoicing

- Status: accepted
- Date: 2026-12-10
- Summary: Charge rules queue pending charges for approval before invoicing; approval is its own permission and time stays on the rate card

## Context

`billable-time` bills logged hours from a rate card. Accountants, law firms and
planners also earn fixed fees on a milestone or a date and pass costs through
with a markup. NetSuite models this as charge rules that create pending
charges, which a person reviews on the project, approves and invoices (report
item BS-I21).

## Decision

`billable-time` gains two tables, `billing_charge_rules` and `billing_charges`.
A charge is unique per rule and trigger key, so generation is idempotent. Rules
fire on a completed task or project (a trigger when `tasks` is installed), on
`fire_charges` for percent, date and source triggers, and the app calls
`fire_charges` from its own events. `approve_charges` needs the new
`billable_time.approve` permission, and a member can't approve the charge for a
cost they logged. `invoice_charges` bills approved charges one line each, and
voiding the invoice returns them to approved. Time stays with `invoice_from_time`.

## Alternatives considered

A charge rule kind for time: rejected, the rate card and `unbilled_time` already
cover it and a second path would double bill. Reacting to the outbox in SQL:
rejected, the outbox is delivered asynchronously and idempotency needs a key in
the transaction.

## Consequences

Expenses do not fire charges by themselves; the app calls `fire_charges` when an
expense is approved. Milestone rows of `tasks` have no completion state yet, so a
milestone rule fires through `fire_charges`. Self approval is enforced only for
charges with a logged cost, so a single admin can still approve fixed fees.
