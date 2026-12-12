-- better-supabase module: document-links
-- @bsb-block-data document-links
-- @bsb-hash sha256:df43b3a3da9bdb8ffff156457d42fa0c37ed037520b21068a2d03b6f2d17b879
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-links', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
