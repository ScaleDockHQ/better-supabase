-- @bsb-migration module_data 0.126.0
-- better-supabase add --adopt: the rows and settings of database-policies that no data migration holds yet.

set lock_timeout = '5s';

-- database-policies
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
