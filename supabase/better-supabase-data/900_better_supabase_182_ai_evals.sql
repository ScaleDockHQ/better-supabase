-- better-supabase module: ai-evals
-- @bsb-block-data ai-evals
-- @bsb-hash sha256:3ea89c222d850b20056cd428219c8dd3d925fb8af110dc27260a4a0b3b81f4d2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('ai-evals', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
