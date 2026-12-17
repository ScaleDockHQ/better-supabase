-- better-supabase module: print-formats
-- @bsb-block-data print-formats
-- @bsb-hash sha256:f3021263e4037a282814f5c507eb5d8b951c0c2a8e57d3a25ddd38e43b6813cb
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('print-formats', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
