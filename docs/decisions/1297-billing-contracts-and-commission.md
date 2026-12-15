# 1297: Keep contracts and partner commission inside billing

- Status: accepted
- Date: 2026-12-07
- Summary: Billing contracts and an append-only partner commission ledger, both opt-in

## Context

A partner earns commission on a multi-year contract the customer pays to the
platform. The existing commissions block pays a seller inside one tenant and
updates its rows. That is a different ledger.

## Decision

`blocks.billing.options.contracts` adds `billing_contracts`. The discount cap
is checked for the offering party in `offer_billing_contract` and by a trigger.
Money columns are bigint minor units plus `currency` (ADR 0024).
`partnerCommission` adds `partner_commission_rates` and an append-only
`partner_commission_entries` ledger, and only when `partners` is installed.
`record_partner_commission` writes nothing after `term_years`. A credit note
reuses the invoice rate and stores a negative amount. Status moves only
through `set_partner_commission_status`.

## Alternatives considered

Reusing the commissions block was rejected because those rows are updated in
place and scoped to one tenant.

## Consequences

Neither option changes a billing install that leaves them unset.
