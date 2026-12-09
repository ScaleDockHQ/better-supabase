---
"better-supabase": patch
---

`db diff` no longer writes a migration that drops `uuid-ossp` or revokes Supabase's default grants on a clean local stack. Its in-stack shadow does not start from the baseline a Supabase database starts with, so the plan of a clean stack held default privilege changes, revokes in `public` and extension drops. `db diff` now stops with `check_failed`, lists those statements and says why; use `supabase db schema declarative sync` until the shadow gains that baseline, or pass `--allow-platform-statements` when you mean to make such a change. A schema file that uses an extension the shadow lacks gets the same explanation. `db diff --prove` now fails when the stack cannot be cloned (a stack that runs pg_cron cannot be cloned by the `postgres` role) and names the sessions that held it; pass `--allow-unproven` to write the plan anyway.
