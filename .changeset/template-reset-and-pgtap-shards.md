---
"better-supabase": minor
---

Local database resets and pgTAP runs are faster, and the CLI is ready for Supabase CLI 3.6.0.

- `better-supabase db reset` keeps a template database keyed on the migrations, seed files and bucket files, and swaps it in for `postgres` in seconds when nothing changed. Otherwise it runs `supabase db reset` and saves a new template. `db template save`, `db template ls` and `db template drop` manage the templates.
- `better-supabase db test` runs pgTAP files on several template copies at once. The `000_*` setup files run once, files run slowest first, and a line every minute keeps a long file from looking idle.
- The stack opt-in is read from both `[experimental] stack` and `[experimental.stack] enabled`, and from both `SUPABASE_EXPERIMENTAL_STACK` and `SUPABASE_EXPERIMENTAL_STACK_ENABLED`. The 3.6.0 deprecation warning on stderr no longer breaks JSON reads. `supabase status --env` is used where only the environment is needed.
- Doctor reads `supabase issues` on CLI 3.5.0 and later, and falls back to `db advisors`. `db diff` passes `--exit-code` to declarative sync when the CLI has it.
- `dev stack prune` destroys only this repository's stacks unless you pass `--all-projects`, and removes the empty folders `supabase stack destroy` leaves. Doctor warns at 24 of 32 shared memory segments (BS700) and lists stacks of removed checkouts (BS716).
