---
"better-supabase": minor
---

Percentages in the billable-time, sick-leave, bookings and sla blocks are integers in basis points, where 10000 is 100 percent.

**Breaking.** Run `better-supabase upgrade` for `billable-time`, `sick-leave`, `bookings` and `sla`. The steps multiply the stored values by 100 and rename the columns. The billable-time step also rewrites the trigger keys of charges, so a threshold that was billed does not bill again. Multiply the values your code passes by 100 and rename the fields:

| Block           | Old                                                        | New                           |
| --------------- | ---------------------------------------------------------- | ----------------------------- |
| `billable-time` | `percent` on `saveChargeRule`, `fireCharges` and rules     | `thresholdBps`, a number      |
| `billable-time` | `billing_charge_rules.percent`, `generate_charges.percent` | `threshold_bps`               |
| `sick-leave`    | `percent` on `report`, `update`, cases, updates and events | `absenceBps`                  |
| `sick-leave`    | `sick_leave_cases.percent`, `sick_leave_updates.percent`   | `absence_bps`                 |
| `bookings`      | `autoConfirmPercent`                                       | `autoConfirmBps`              |
| `bookings`      | `booking_policies.auto_confirm_percent`                    | `auto_confirm_bps`            |
| `sla`           | `warnAtPercent`, escalation step `at`, event `atPercent`   | `warnAtBps`, `atBps`, `atBps` |
| `sla`           | `sla_policies.warn_at_percent`                             | `warn_at_bps`                 |
| `sla`           | `sla_escalations.at_percent`                               | `at_bps`                      |

If one of these tables is your own, convert its column yourself before you upgrade.
