-- better-supabase module: webhooks
-- @bsb-block-data webhooks
-- @bsb-hash sha256:9bbe485907b1327b7199b73c5a60b820523ebfcdd8fb5eed646cdc42a1832f73
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('webhooks', 8, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
