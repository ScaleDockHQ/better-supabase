-- better-supabase module: custom-fields
-- @bsb-block-data custom-fields
-- @bsb-hash sha256:f7d12d0b0287e6c1c7a3759db1eedc75045691767e9b49c4425f0f8caf23375c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('custom-fields', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
