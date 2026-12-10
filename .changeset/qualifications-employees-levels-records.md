---
"better-supabase": minor
---

The `qualifications` block takes three opt-in options for staff planning. `holderTypes` accepts `employee`, so a row of the employees block's table holds a qualification, also without an account. `levels` adds a `level` from 1 to 5 to holdings and a `min_level` to requirements. `records` adds the `record` requirement target (`<subject type>:<id>`, such as a task) and `check_qualification_requirements`, which lists the missing, expired or too low qualifications of each holder for a record; the client calls it as `checkRecord` and adds such requirements with `requireForRecord`. The defaults render the same SQL as before.
