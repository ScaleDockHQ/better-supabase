-- better-supabase module: project-budgets
-- @bsb-block-data project-budgets
-- @bsb-hash sha256:9c5009c40951f3cf59a207824900c5b6570a4b022f838101bbd57a94859a555f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('project-budgets', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
