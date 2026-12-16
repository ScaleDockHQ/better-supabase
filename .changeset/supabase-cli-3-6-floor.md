---
"better-supabase": minor
---

Supabase CLI 3.6.0 is the minimum. Update it with `pnpm add -D supabase@3.6.0`; doctor BS710 reports an older one, and `db diff` fails on it with `supabase_cli_too_old`. Breaking: better-supabase reads the stack engine only from `enabled` under `[experimental.stack]` and from `SUPABASE_EXPERIMENTAL_STACK_ENABLED`. A project that still has `stack = true` under `[experimental]`, or sets `SUPABASE_EXPERIMENTAL_STACK`, keeps its stack engine, because the CLI reads the old names with a warning until version 4; the new doctor check BS717 names the new form for your config file. Doctor reads the local advisors from `supabase issues` only, and `db test --json` no longer has `data.slow`, because the CLI no longer fails a pgTAP file that stays silent for minutes.
