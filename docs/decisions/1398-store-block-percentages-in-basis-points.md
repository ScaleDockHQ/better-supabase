# 1398: Store block percentages in basis points

- Status: accepted
- Date: 2026-12-15

## Context

ADR 1357 makes every percentage an integer in basis points. Four blocks still
stored a percentage: `billing_charge_rules.percent` as `numeric(5, 2)`, and the
whole percentages of sick leave, the auto-confirm share of a booking policy and
the warning and escalation shares of a service level policy.

The percentage of a charge rule is also part of a key. `billing_charges` holds
one charge per rule and `trigger_key`, and the key of a `percent` rule ends in
the percentage as text, such as `percent:milestone:m1:50.00`.

## Decision

The columns, arguments and wire fields take basis points and a `_bps` name. The
module upgrade steps multiply the stored values by 100 in place.

| Block           | Old                                                                     | New                                   |
| --------------- | ----------------------------------------------------------------------- | ------------------------------------- |
| `billable-time` | `billing_charge_rules.percent`                                          | `threshold_bps`                       |
| `sick-leave`    | `sick_leave_cases.percent`, `sick_leave_updates.percent`                | `absence_bps`                         |
| `bookings`      | `booking_policies.auto_confirm_percent`                                 | `auto_confirm_bps`                    |
| `sla`           | `sla_policies.warn_at_percent`, `sla_escalations.at_percent`, step `at` | `warn_at_bps`, `at_bps`, step `atBps` |

The billable-time step also rewrites the stored trigger keys to the new form.
Without that, a threshold that was billed has a key no new charge matches, and
the customer is billed again. The service level step rewrites the steps stored
on each policy along with the steps that fired, for the same reason.

Sick leave stores how much of the work is out, so the column is `absence_bps`
and not a capacity: 10000 is fully sick.

## Alternatives considered

- **List whole percentages as a deviation.** An integer a person types in reads
  well as a percentage, but the column name then decides the unit per table, and
  the ratchet could never reach zero.
- **Keep the old key format and compare both.** Every later change to the keys
  would carry the old one along.

## Consequences

The `percent-column` count is zero in every module, so any new percentage
column fails the practices test. Apps rename the fields they read and write.
