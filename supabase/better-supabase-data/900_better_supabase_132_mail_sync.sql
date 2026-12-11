-- better-supabase module: mail-sync
-- @bsb-block-data mail-sync
-- @bsb-hash sha256:aab0799680301f4c069c433816d1bf08c74a3b113b05b9e2fe6c09f0263afe71
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mail-sync', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
