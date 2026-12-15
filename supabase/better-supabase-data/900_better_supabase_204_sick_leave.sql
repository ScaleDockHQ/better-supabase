-- better-supabase module: sick-leave
-- @bsb-block-data sick-leave
-- @bsb-hash sha256:2153f6deb8a7cdf5155351d8a9b85da04c7e732f1b54eee975693d182330b1cf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sick-leave', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
