-- better-supabase module: facilities
-- @bsb-block-data facilities
-- @bsb-hash sha256:3da7752895c5b5be63a4bad2b1fb8ad4db6bdcbb0a0ae21b378bd3133a1f2c2f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, block, version, mode)
values ('facilities', 'tasks', 11, 'managed')
on conflict (name) do update
  set block = excluded.block, version = excluded.version, mode = excluded.mode, updated_at = now();
