# 1352: Service entitlements resolve per job from versioned coverages

- Status: accepted
- Date: 2026-12-10
- Summary: Service entitlements resolve per job from versioned coverages; approval and override are their own permissions and a warning never blocks

## Context

A service business needs to know, when a job opens, whether it is covered by a
warranty or a service agreement, at what price, in which hours and with which
response target. Business One, IFS, Acumatica and Dynamics 365 Field Service
answer this from contracts and warranty records (report item BS-I22). better-supabase
had `contracts`, `warranty`, `sla` and `dispatch`, but nothing that answered it.

## Decision

`contracts` gains a `contract_coverages` table and the functions
`resolve_entitlement`, `entitlement_price`, `save_contract_coverage`,
`revise_contract_coverage`, `approve_contract_coverage`,
`activate_contract_coverage`, `grant_warranty` and `list_contract_coverages`.
A coverage belongs to a contract or is a warranty on one asset. Coverages are
versions (draft, approved, active, retired) with one active per contract and
asset, and approving or activating needs `contracts.revise`. The winner is the
eligible coverage with the lowest priority number (warranty 10, contract 100),
then the asset itself, then the cheaper price rule, then the latest start. A
warning (`expired`, `outside_hours`, `not_covered`) is advisory and never blocks.
Forcing a line covered or billable needs `contracts.override` and emits
`contract_coverage.override_applied`. `dispatch.create_work_order` returns the
lookup as `entitlement` when `contracts` is installed. A coverage names an SLA
policy by id, so `sla` and `warranty` stay unchanged.

## Alternatives considered

A column on contracts for coverage: rejected, a contract has several coverages
and versions. Reading `warranty` claims as coverage: rejected, claims are
requests to a manufacturer, not entitlements of the customer. A hard block when
a job is not covered: rejected, the reference systems only warn.

## Consequences

Holidays and included hours per period are not modeled. Warranty creation on
delivery needs the caller (an order or shipment handler) to call
`grant_warranty`. The ticket and quote line hooks of a consuming
app call `entitlement_price` themselves; there is no database trigger for them.
