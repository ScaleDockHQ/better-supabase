-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
