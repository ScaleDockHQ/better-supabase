-- better-supabase module: telephony
-- @bsb-block-data telephony
-- @bsb-hash sha256:41629ad2c8c002b4a5b06257435443c872d0c196faecbf0c953b6cbc4fb02585
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('telephony', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
