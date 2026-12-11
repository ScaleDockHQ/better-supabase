-- better-supabase module: stored-value
-- @bsb-block-data stored-value
-- @bsb-hash sha256:23400a55930bbff0caf06b7caf294847a2b71d7db60aa63b4fb7e55ba32471aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('stored-value', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
