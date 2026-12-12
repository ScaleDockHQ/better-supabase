-- better-supabase module: sick-leave
-- @bsb-block-data sick-leave
-- @bsb-hash sha256:dc40440f8747dc90c135ca745be9d5a01fc6076a00dafa14e2c91e26722fa840
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sick-leave', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
