-- better-supabase module: campaigns
-- @bsb-block-data campaigns
-- @bsb-hash sha256:10f23da678ce3aebfd450699d43d2230c1546a430fec7baf16f84605ab19e601
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('campaigns', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
