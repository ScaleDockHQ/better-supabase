---
"better-supabase": minor
---

Add the `time-rules` block. A profile of ordered rules turns logged hours into hour types such as evening, Sunday, holiday and overtime with a wage component and a multiplier. A dry run shows which rule claimed each stretch and how the result differs from the lines already applied, a run can be reversed without touching the time entries, and `payroll-export` can pay the applied runs through its new `time-rules` source.
