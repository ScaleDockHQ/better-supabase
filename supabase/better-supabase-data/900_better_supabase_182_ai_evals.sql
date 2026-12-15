-- better-supabase module: ai-evals
-- @bsb-block-data ai-evals
-- @bsb-hash sha256:897a6593f7fe28e47e0970dc6530a04a5c0600f6d6d4131e3fcad3d00556f8be
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('ai-evals', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
