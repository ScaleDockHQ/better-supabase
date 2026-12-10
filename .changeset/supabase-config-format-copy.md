---
"better-supabase": patch
---

The pgTAP helpers, the missing signing key error and the Supabase Lite `[db] url` error no longer say `config.toml` when the project uses `config.jsonc` or `config.json`. Run `better-supabase upgrade` to rewrite `supabase/tests/000_better_supabase_pgtap.test.sql` with the new comments.
