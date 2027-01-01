-- better-supabase module: database-policies
-- @bsb-block-data database-policies
-- @bsb-hash sha256:2d2387b3c3bd37fe99b9ca1d0664dbf78c0f5e91d0f33de94f2a5485e3f99ad2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

drop event trigger if exists bsb_database_policy_begin;
create event trigger bsb_database_policy_begin on ddl_command_start
  when tag in ('ALTER DEFAULT PRIVILEGES', 'ALTER EXTENSION', 'ALTER FUNCTION', 'ALTER POLICY', 'ALTER PROCEDURE', 'ALTER ROUTINE', 'ALTER TABLE', 'ALTER TYPE', 'ALTER VIEW', 'CREATE EXTENSION', 'CREATE FUNCTION', 'CREATE MATERIALIZED VIEW', 'CREATE POLICY', 'CREATE PROCEDURE', 'CREATE SCHEMA', 'CREATE VIEW', 'DROP MATERIALIZED VIEW', 'DROP SCHEMA', 'DROP TABLE', 'GRANT')
  execute function better_supabase.begin_database_policy();
drop event trigger if exists bsb_database_policy_access;
create event trigger bsb_database_policy_access on ddl_command_end
  when tag in ('ALTER DEFAULT PRIVILEGES', 'ALTER EXTENSION', 'ALTER FUNCTION', 'ALTER POLICY', 'ALTER PROCEDURE', 'ALTER ROUTINE', 'ALTER TABLE', 'ALTER TYPE', 'ALTER VIEW', 'CREATE EXTENSION', 'CREATE FUNCTION', 'CREATE MATERIALIZED VIEW', 'CREATE POLICY', 'CREATE PROCEDURE', 'CREATE SCHEMA', 'CREATE VIEW', 'DROP MATERIALIZED VIEW', 'DROP SCHEMA', 'DROP TABLE', 'GRANT')
  execute function better_supabase.refuse_access_widening();
drop event trigger if exists bsb_database_policy_drop;
create event trigger bsb_database_policy_drop on sql_drop
  execute function better_supabase.refuse_policy_drops();
drop event trigger if exists bsb_database_policy_rewrite;
create event trigger bsb_database_policy_rewrite on table_rewrite
  execute function better_supabase.refuse_lossy_rewrite();

insert into better_supabase.blocks (name, version, mode)
values ('database-policies', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
