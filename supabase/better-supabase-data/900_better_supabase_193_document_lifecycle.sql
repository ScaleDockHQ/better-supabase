-- better-supabase module: document-lifecycle
-- @bsb-block-data document-lifecycle
-- @bsb-hash sha256:2eeade303bebf86fdc2494cf6d729e6c576f399e0180286de0c28af1373d370f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-lifecycle', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
