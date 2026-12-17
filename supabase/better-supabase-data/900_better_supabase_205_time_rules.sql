-- better-supabase module: time-rules
-- @bsb-block-data time-rules
-- @bsb-hash sha256:7f12c91953e0e922aae85713485bf1e8b1ba04afb37b94cc8486570107c629fa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('time-rules', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
