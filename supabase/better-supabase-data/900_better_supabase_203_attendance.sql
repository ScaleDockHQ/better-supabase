-- better-supabase module: attendance
-- @bsb-block-data attendance
-- @bsb-hash sha256:56b08bd0a7a64c6ad28ac5a1063b955378ec33c3dfb731164ed8d9ab0e2486f5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('attendance', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
