---
"better-supabase": patch
---

better-supabase is now tested on Supabase CLI 3.6.0, and doctor (BS710) suggests that version. The lowest supported version stays 3.3.0.

- To turn on the native stack on 3.6.0, set `enabled = true` under `[experimental.stack]`, or `SUPABASE_EXPERIMENTAL_STACK_ENABLED=1`. The old names still work and print a warning.
- Doctor (BS323) and `db test` now say which of their warnings only apply before 3.6.0.
- `db diff` no longer says that its refusal of platform statements waits for an upstream fix. Supabase does not plan one, so write migrations with `supabase db schema declarative sync`.
