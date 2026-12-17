-- better-supabase module: public-holidays
-- @bsb-block-data public-holidays
-- @bsb-hash sha256:39d83cc8c62f777c923302332df57e91a123352c659ae810eec5db13a5a0b04b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('public-holidays', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
