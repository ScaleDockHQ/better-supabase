-- better-supabase module: database-signature
-- @bsb-block-data database-signature
-- @bsb-hash sha256:226c6d556be76d0cbd8f9d3d1e1293be45c10e149e3b5386b9cb633565159a0b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('database-signature', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
