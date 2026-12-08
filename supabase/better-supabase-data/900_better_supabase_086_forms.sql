-- better-supabase module: forms
-- @bsb-block-data forms
-- @bsb-hash sha256:1c5a2e41957fd4c9af42cf320bf67cc89da4c3c43d1d9e98b72e70d7bfe900d9
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('forms', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
