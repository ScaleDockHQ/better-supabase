---
"better-supabase": patch
---

`better-supabase doctor` now runs splinter at its 2026.11.0 release, which adds the `anon_dynamic_sql_function_executable` and `authenticated_dynamic_sql_function_executable` advisor lints, and passes the database password to `supabase db advisors` in `PGPASSWORD` instead of on the command line. `baseline` now finds the Postgres tools newer Supabase CLI releases cache under a content hash, so it no longer falls back to an older cached version. `SupabaseMcpFeature` adds the `notebooks` and `feedback` groups of `@supabase/mcp-server-supabase` 0.21. A new Upstream issues docs page lists the Supabase issues better-supabase works around and what changes when each one is fixed, and the Supabase packages page now shows the current peer ranges.
