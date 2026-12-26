---
"better-supabase": minor
---

`toErrorEnvelope(error)` from the new subpath `better-supabase/error-envelope` explains a `DbError` or `DbException`: a stable code such as `DB.FORBIDDEN`, the severity, a docs URL, and whether a retry or a person can fix it. Pass `{ expose: true }` on the server to add the cause, the fix and the commands to run, for example whether `42501` is a missing grant or a policy that refused the row. Without it the envelope is safe to send to a browser, and it never holds the raw Postgres message or row values. `explainProblem()` adds the same fields to `problemResponse`. The new [database errors](https://bettersupabase.com/docs/database-errors) page lists every kind and code.
