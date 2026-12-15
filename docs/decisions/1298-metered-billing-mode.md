# 1298: Bill metered usage monthly beside a yearly contract

- Status: accepted
- Date: 2026-12-07
- Summary: A yearly contract can bill metered usage monthly, in one flexible schedule or a separate subscription

## Context

A contract phase is yearly. Metered usage is monthly. Stripe can put both in
one schedule when the account allows flexible billing, and refuses it
otherwise.

## Decision

`contracts.metered` is `auto`, `mixed` or `separate`. `mixed` creates the
schedule with `billing_mode.type` of `flexible` and the metered price in the
same phase. `separate` creates a monthly subscription beside the yearly
schedule. `auto` tries mixed and falls back to separate. The mode that
succeeded is stored on the contract and returned by
`billing_contract_metered_mode`.

## Alternatives considered

Always using two subscriptions was rejected because accounts that allow mixed
intervals should have one schedule. Always requiring flexible billing was
rejected because Stripe refuses it on some accounts.

## Consequences

`billing.acceptContract` needs a Stripe client with `subscriptionSchedules`.
The structural client stays inside the tested `stripe` peer range.
