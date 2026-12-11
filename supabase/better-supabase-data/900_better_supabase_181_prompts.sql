-- better-supabase module: prompts
-- @bsb-block-data prompts
-- @bsb-hash sha256:94f5a9ca61ff6b84c3276db2d86fd7fe6634e92b19e9ef152f3dee0e55e06cf5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('prompts', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
