-- better-supabase module: reactions
-- @bsb-block-data reactions
-- @bsb-hash sha256:e3d3c6a077aa5889d42887ef5d5ce8ea9477b2edae42dd510749b8aa0d92cd75
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('reactions', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
