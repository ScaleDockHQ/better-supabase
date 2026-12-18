-- better-supabase module: knowledge
-- @bsb-block-data knowledge
-- @bsb-hash sha256:d15776928dc40e5fa4fa7206de46d5979d6ac7d3c20ffd448ca6e15aede3975d
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 10, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
