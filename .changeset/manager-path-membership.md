---
"better-supabase": patch
---

Expenses, leave and shifts with `owner: "employee"`: a manager reaches their reports' records only while they still hold the block's member key (`expenses.submit`, `leave.request`, `shifts.request`) in the tenant, so a suspended manager, or a token whose scopes leave that key out, no longer reads or changes them. `get_expense` also checks the submit key for an expense's own employee, as `list_expenses` already did.
