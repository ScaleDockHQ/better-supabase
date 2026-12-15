---
"better-supabase": minor
---

Four helpers work in more apps.

- `startOnce` no longer needs the `workflows` block on the Vercel, Postgres and Local Worlds: it claims the key with an atomic start hook, held for `keyRetentionMs`.
- `problem429` takes the decision of any rate limiter or billing service: `{ retryAfter, kind, detail, code, policy, quota, window }`.
- `explainPermissionTool` and `registerExplainPermission` take `tenant`, so a call can name the tenant to explain in, plus `self` and `description`. An `explain` function gets the tenant and the call's context as its third argument. `registerExplainPermission` also takes `outputSchema` and `meta`.
- `doctor` no longer reports an empty `columns` (BS427) for a block whose tables come from `@bsb block-table` tags.

`startFor` and `startOnce` now look an existing run up by the key and the tenant on a World without run keys, so two tenants with the same key no longer get each other's run.
