---
"better-supabase": minor
---

`leave` adds accrual plan levels. `leave.accruePlan` (SQL `accrue_leave_plan`) accrues by a plan whose levels start after months of service, grant an amount monthly or yearly, and can cap the balance (`balanceCap`) and the carried-over days (`carryoverCap`, expiring on `carryoverExpires` such as `"07-01"`). Every accrual is a keyed ledger entry, so running the plan again or late writes only what is missing. It needs the ledger-backed balances. Run `better-supabase upgrade` to add the function.
