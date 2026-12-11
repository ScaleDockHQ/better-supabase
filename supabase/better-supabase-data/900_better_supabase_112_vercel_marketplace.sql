-- better-supabase module: vercel-marketplace
-- @bsb-block-data vercel-marketplace
-- @bsb-hash sha256:4dc28b298b775c5d235d5ae2a04a41376fa759eb2299d9aed2da73741d1e4663
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('vercel-marketplace', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
