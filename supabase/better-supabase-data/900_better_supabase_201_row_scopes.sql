-- better-supabase module: row-scopes
-- @bsb-block-data row-scopes
-- @bsb-hash sha256:2b01cb05ccbf8736343b98035b139e9fbb9720af9e827804bf4379c840b2fbcf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('row-scopes', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
