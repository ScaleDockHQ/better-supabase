-- better-supabase module: orders
-- @bsb-block-data orders
-- @bsb-hash sha256:f9225dde3e2f376a8c1b4e441a76a2d6e75aa5b72c77a3e449bb6b55cd27a21f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('orders', 7, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
