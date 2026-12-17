-- better-supabase module: field-access
-- @bsb-block-data field-access
-- @bsb-hash sha256:d28d6d72e2fa44973b5bf935c0f44d3d3c466df381d084e0ce3de6a5d72b1726
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('field-access', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
