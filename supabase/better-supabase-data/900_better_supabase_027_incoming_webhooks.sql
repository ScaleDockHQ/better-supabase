-- better-supabase module: incoming-webhooks
-- @bsb-block-data incoming-webhooks
-- @bsb-hash sha256:c9b3c997e5987123b01f7ba985aa2e025f5096cbfa0f56da084694c8049e5804
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('incoming-webhooks', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
