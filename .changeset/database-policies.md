---
"better-supabase": minor
---

A database can record how it may change, and no flag gets past it. The new `database-policies` block adds `better_supabase.database_policies`, and `better-supabase db policy show` and `db policy set` read and write it: whether the database takes migrations only (`migrate`) or direct changes too (`reconcile`), and whether losing data and widening access are `forbidden`, need `consent` or are `permitted`. `db diff`, `db reset`, `db query`, `baseline apply`, `db partition`, `db backfill --delete`, `workflows prune` and `doctor --yes` read it first and fail with `CLI.POLICY_FORBIDS` or `CLI.POLICY_UNREADABLE`. `db diff --policy-url-stdin` also obeys the database a migration is meant for. With `options.enforce` the block adds event triggers that refuse the same changes from raw SQL. A database without a recorded policy behaves as before.

**Breaking:** `db diff` now stops on a change that lets more people read or write rows (row level security off, a dropped or loosened policy, a grant to `anon` or `authenticated`, a view that stops being `security_invoker`) and needs `--allow-access-widening`; `--allow-data-loss` does not cover it. `gatePlan` from `better-supabase/create` reads the plan's `deltas`, takes `allowAccessWidening` and returns `widening`, so a hand-made plan needs `deltas`.

`db diff` no longer fails with `schema "auth" already exists` when a `-- bsb: rename` hint is accepted on a Supabase stack: the second plan gets a new shadow database.
