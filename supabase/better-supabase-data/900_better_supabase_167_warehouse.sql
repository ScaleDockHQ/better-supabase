-- better-supabase module: warehouse
-- @bsb-block-data warehouse
-- @bsb-hash sha256:442e9e27fb51833947c5aada64896377242b394a08e836c01d2cbbfdc8fdb3b9
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('warehouse', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
