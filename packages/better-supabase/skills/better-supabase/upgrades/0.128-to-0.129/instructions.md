---
from: "0.128"
to: "0.129"
breaking:
  database-policies: "`db diff` stops on a change that widens access, and `gatePlan` needs `deltas`."
codemods: []
---

# 0.128 to 0.129

## database-policies

`db diff` used to pass a plan that lets more people read or write rows: row
level security off, a dropped or loosened policy, a grant to `anon` or
`authenticated`, a view that stops being `security_invoker`. It now stops and
lists the changes. Read them, then run it with `--allow-access-widening`;
`--allow-data-loss` doesn't cover them. Don't add the flag to a script or to CI
without asking the user, because it accepts every later change too.

A caller of `gatePlan` from `better-supabase/create` passes the plan's `deltas`
and reads `widening` from the result.
