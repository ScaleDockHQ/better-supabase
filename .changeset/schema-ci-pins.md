---
"better-supabase": minor
---

Blocks now add a `<table>_tenant_idx` index on the tenant column of every tenant table whose policies filter on it and whose keys don't start with it, so a row policy no longer scans the table (132 tables with every block installed). Run `better-supabase upgrade`, then generate a migration (`supabase db schema declarative sync` or your diff command); `blocks.<name>.indexes.skip` leaves out one you don't want.

Doctor reports BS118 when `anon` or `authenticated` reach a table, view or function in an exposed schema only through default privileges, with no grant in `supabase/schemas` or `supabase/migrations`. Supabase is moving new objects in `public` to opt-in Data API exposure, so such objects stop answering on a project created without those defaults.

The CLI is now tested against `@supabase/postgrest-typegen` 0.9.0, and the peer floor moves to 0.9.0: `gen` prints a notice for 0.8.x. Typegen 0.9.0 orders function arguments itself, so `gen` no longer reads `pg_proc` for them. `db diff` runs on `@supabase/pg-delta` 1.0.0-alpha.62 and `@supabase/pg-topo` 1.0.0-alpha.9. The `@supabase/supabase-js` peer floor is 2.120.0, `@supabase/server` 1.10.0 and `@supabase/config` 1.14.1, and doctor suggests Supabase CLI 3.5.0. The exported `GeneratorMetadata` types now match typegen 0.9.0 exactly: optional fields no longer accept an explicit `undefined`.
