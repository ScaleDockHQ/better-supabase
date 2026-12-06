---
"better-supabase": minor
---

`server.warm()`, `bsb.warm()` and `warm(bsb)` add an `authorization` step. The `Authorizer` and `AuthorizationHooks` contracts take an optional `warm()` that resolves `{ ok, ms }`; the step calls both in parallel once per process, skips when neither has one, and reports a rejection or `ok: false` as a failed step without throwing. `evaluate`, `evaluations` and the hooks are unchanged.
