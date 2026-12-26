-- ==== alone: schema supabase/schemas/900_better_supabase_213_database_policies.sql
-- better-supabase module: database-policies
-- @bsb-block database-policies@1 managed
-- @bsb-hash sha256:73d47b4e5b91805ef43c6648a9916e599c4e857548f5b47bafb9b561ccd21df7
-- The database records who may change it and what a change may do: only migrations or direct changes too, and whether losing data or widening access is forbidden, needs consent or is permitted. The CLI reads it before every change; options.enforce adds event triggers that refuse forbidden changes from anywhere else.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- What this database allows to be done to it. One row, written by
-- better-supabase db policy set; without it every change is allowed after
-- consent. Only the owner reads or writes it: the API roles and the service
-- role get no grant.
create table better_supabase.database_policies (
  id boolean primary key default true constraint bsb_database_policies_id_check check (id),
  change text[] not null default '{migrate,reconcile}'
    constraint bsb_database_policies_change_check check (cardinality(change) > 0 and change <@ '{migrate,reconcile}'::text[]),
  data_loss text not null default 'consent' constraint bsb_database_policies_data_loss_check check (data_loss in ('forbidden', 'consent', 'permitted')),
  access_widening text not null default 'consent' constraint bsb_database_policies_access_widening_check check (access_widening in ('forbidden', 'consent', 'permitted')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  updated_by text not null default session_user
);
alter table better_supabase.database_policies enable row level security;
revoke all on better_supabase.database_policies from public, anon, authenticated;
revoke all on better_supabase.database_policies from service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_213_database_policies.sql
-- better-supabase module: database-policies
-- @bsb-block-data database-policies
-- @bsb-hash sha256:8eef095510d13fc6a03859e0686fbb7fce50aeb5f22e47a1aa6179a57623a49f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('database-policies', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_213_database_policies.sql
-- better-supabase module: database-policies
-- @bsb-block database-policies@1 managed
-- @bsb-hash sha256:73d47b4e5b91805ef43c6648a9916e599c4e857548f5b47bafb9b561ccd21df7
-- The database records who may change it and what a change may do: only migrations or direct changes too, and whether losing data or widening access is forbidden, needs consent or is permitted. The CLI reads it before every change; options.enforce adds event triggers that refuse forbidden changes from anywhere else.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- What this database allows to be done to it. One row, written by
-- better-supabase db policy set; without it every change is allowed after
-- consent. Only the owner reads or writes it: the API roles and the service
-- role get no grant.
create table better_supabase.database_policies (
  id boolean primary key default true constraint bsb_database_policies_id_check check (id),
  change text[] not null default '{migrate,reconcile}'
    constraint bsb_database_policies_change_check check (cardinality(change) > 0 and change <@ '{migrate,reconcile}'::text[]),
  data_loss text not null default 'consent' constraint bsb_database_policies_data_loss_check check (data_loss in ('forbidden', 'consent', 'permitted')),
  access_widening text not null default 'consent' constraint bsb_database_policies_access_widening_check check (access_widening in ('forbidden', 'consent', 'permitted')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  updated_by text not null default session_user
);
alter table better_supabase.database_policies enable row level security;
revoke all on better_supabase.database_policies from public, anon, authenticated;
revoke all on better_supabase.database_policies from service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_213_database_policies.sql
-- better-supabase module: database-policies
-- @bsb-block-data database-policies
-- @bsb-hash sha256:8eef095510d13fc6a03859e0686fbb7fce50aeb5f22e47a1aa6179a57623a49f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('database-policies', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_213_database_policies.sql
-- better-supabase module: database-policies
-- @bsb-block database-policies@1 managed
-- @bsb-hash sha256:3fb05908bc07805ba2cdcbe7cbd9e520d84ec768aa733cb5669586a3764ae195
-- The database records who may change it and what a change may do: only migrations or direct changes too, and whether losing data or widening access is forbidden, needs consent or is permitted. The CLI reads it before every change; options.enforce adds event triggers that refuse forbidden changes from anywhere else.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- What this database allows to be done to it. One row, written by
-- better-supabase db policy set; without it every change is allowed after
-- consent. Only the owner reads or writes it: the API roles and the service
-- role get no grant.
create table better_supabase.database_policies (
  id boolean primary key default true constraint bsb_database_policies_id_check check (id),
  change text[] not null default '{migrate,reconcile}'
    constraint bsb_database_policies_change_check check (cardinality(change) > 0 and change <@ '{migrate,reconcile}'::text[]),
  data_loss text not null default 'consent' constraint bsb_database_policies_data_loss_check check (data_loss in ('forbidden', 'consent', 'permitted')),
  access_widening text not null default 'consent' constraint bsb_database_policies_access_widening_check check (access_widening in ('forbidden', 'consent', 'permitted')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  updated_by text not null default session_user
);
alter table better_supabase.database_policies enable row level security;
revoke all on better_supabase.database_policies from public, anon, authenticated;
revoke all on better_supabase.database_policies from service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_213_database_policies.sql
-- better-supabase module: database-policies
-- @bsb-block-data database-policies
-- @bsb-hash sha256:8eef095510d13fc6a03859e0686fbb7fce50aeb5f22e47a1aa6179a57623a49f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('database-policies', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_213_database_policies.sql
-- better-supabase module: database-policies
-- @bsb-block database-policies@1 managed
-- @bsb-hash sha256:73d47b4e5b91805ef43c6648a9916e599c4e857548f5b47bafb9b561ccd21df7
-- The database records who may change it and what a change may do: only migrations or direct changes too, and whether losing data or widening access is forbidden, needs consent or is permitted. The CLI reads it before every change; options.enforce adds event triggers that refuse forbidden changes from anywhere else.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- What this database allows to be done to it. One row, written by
-- better-supabase db policy set; without it every change is allowed after
-- consent. Only the owner reads or writes it: the API roles and the service
-- role get no grant.
create table better_supabase.database_policies (
  id boolean primary key default true constraint bsb_database_policies_id_check check (id),
  change text[] not null default '{migrate,reconcile}'
    constraint bsb_database_policies_change_check check (cardinality(change) > 0 and change <@ '{migrate,reconcile}'::text[]),
  data_loss text not null default 'consent' constraint bsb_database_policies_data_loss_check check (data_loss in ('forbidden', 'consent', 'permitted')),
  access_widening text not null default 'consent' constraint bsb_database_policies_access_widening_check check (access_widening in ('forbidden', 'consent', 'permitted')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  updated_by text not null default session_user
);
alter table better_supabase.database_policies enable row level security;
revoke all on better_supabase.database_policies from public, anon, authenticated;
revoke all on better_supabase.database_policies from service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_213_database_policies.sql
-- better-supabase module: database-policies
-- @bsb-block-data database-policies
-- @bsb-hash sha256:8eef095510d13fc6a03859e0686fbb7fce50aeb5f22e47a1aa6179a57623a49f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('database-policies', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
