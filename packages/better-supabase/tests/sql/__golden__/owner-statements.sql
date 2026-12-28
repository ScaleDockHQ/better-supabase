-- ==== alone: schema supabase/schemas/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block owner-statements@1 managed
-- @bsb-hash sha256:1bac22d54a7483bd1eef6e7faba726d1f3065d617e7fae4231ba588a6c53e6dc
-- Periodic owner payout statements over leases and rentals: owner agreements with management fee in basis points, owner costs, idempotent statement runs per owner and period, approval and payout.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Periodic owner payout statements over leases and rentals (R9).
create table "better_supabase"."owner_agreements" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  fee_bps integer not null default 0 constraint bsb_owner_agreements_fee_bps_check check (fee_bps >= 0 and fee_bps <= 10000),
  period text not null default 'monthly' constraint bsb_owner_agreements_period_check check (period in ('monthly', 'quarterly', 'annual')),
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, asset_id)
);
grant select, delete on "better_supabase"."owner_agreements" to service_role;

create table "better_supabase"."owner_costs" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  amount bigint not null,
  description text not null,
  occurred_on date not null default current_date,
  currency text not null default 'EUR',
  statement_id uuid,
  created_at timestamptz not null default now()
);
grant select, delete on "better_supabase"."owner_costs" to service_role;
create index bsb_owner_costs_tenant_idx on "better_supabase"."owner_costs" (tenant_id);

create table "better_supabase"."owner_statements" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  period_start date not null,
  period_end date not null,
  gross_amount bigint not null default 0,
  fee_amount bigint not null default 0,
  cost_amount bigint not null default 0,
  net_amount bigint not null default 0,
  currency text not null default 'EUR',
  status text not null default 'draft' constraint bsb_owner_statements_status_check check (status in ('draft', 'approved', 'paid')),
  approved_at timestamptz,
  paid_at timestamptz,
  payment_key text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, owner_type, owner_id, period_start, period_end)
);
grant select, delete on "better_supabase"."owner_statements" to service_role;

create table "better_supabase"."owner_statement_lines" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  statement_id uuid not null references "better_supabase"."owner_statements"(id) on delete cascade,
  asset_id uuid,
  kind text not null constraint bsb_owner_statement_lines_kind_check check (kind in ('rent', 'fee', 'cost')),
  description text not null,
  amount bigint not null,
  source_type text,
  source_id text,
  created_at timestamptz not null default now()
);
grant select, delete on "better_supabase"."owner_statement_lines" to service_role;
create index bsb_owner_statement_lines_tenant_idx on "better_supabase"."owner_statement_lines" (tenant_id);
create index bsb_owner_statement_lines_statement_idx on "better_supabase"."owner_statement_lines" (statement_id);

-- Creates or updates the owner management agreement for an asset (R9).
create or replace function "better_supabase"."set_owner_agreement"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  fee_bps integer,
  period text default 'monthly',
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."owner_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_owner_agreement.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to manage owner agreements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "better_supabase"."owner_agreements" (tenant_id, asset_id, owner_type, owner_id, fee_bps, period, currency, active)
  values (set_owner_agreement.tenant, set_owner_agreement.asset_id, set_owner_agreement.owner_type, set_owner_agreement.owner_id, set_owner_agreement.fee_bps, set_owner_agreement.period, set_owner_agreement.currency, true)
  on conflict (tenant_id, asset_id) do update
    set owner_type = excluded.owner_type,
        owner_id = excluded.owner_id,
        fee_bps = excluded.fee_bps,
        period = excluded.period,
        currency = excluded.currency,
        active = true,
        updated_at = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) from public, anon;
grant execute on function "better_supabase"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) to authenticated, service_role;

-- Records an owner-charged cost to be deducted on the next statement run (R9).
create or replace function "better_supabase"."add_owner_cost"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  amount bigint,
  description text,
  occurred_on date default null,
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."owner_costs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', add_owner_cost.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to record owner costs' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "better_supabase"."owner_costs" (tenant_id, asset_id, owner_type, owner_id, amount, description, occurred_on, currency)
  values (add_owner_cost.tenant, add_owner_cost.asset_id, add_owner_cost.owner_type, add_owner_cost.owner_id, add_owner_cost.amount, add_owner_cost.description, coalesce(add_owner_cost.occurred_on, current_date), add_owner_cost.currency)
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) from public, anon;
grant execute on function "better_supabase"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) to authenticated, service_role;

-- Generates one statement per owner for [period_start, period_end]; a second run adds nothing (R9).
create or replace function "better_supabase"."run_owner_statements"(
  tenant uuid,
  period_start date,
  period_end date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner record;
  v_stmt "better_supabase"."owner_statements"%rowtype;
  v_gross bigint;
  v_fee bigint;
  v_cost bigint;
  v_net bigint;
  v_created integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_owner_statements.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to run owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  for v_owner in
    select distinct owner_type, owner_id, currency
    from "better_supabase"."owner_agreements"
    where tenant_id = run_owner_statements.tenant and active
  loop
    if exists (
      select 1 from "better_supabase"."owner_statements"
      where tenant_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and period_start = run_owner_statements.period_start
        and period_end = run_owner_statements.period_end
    ) then
      continue;
    end if;
    v_gross := 0;
    v_fee := 0;
    select coalesce(sum(c.amount), 0) into v_cost
      from "better_supabase"."owner_costs" c
      where c.tenant_id = run_owner_statements.tenant
        and c.owner_type = v_owner.owner_type
        and c.owner_id = v_owner.owner_id
        and c.statement_id is null
        and c.occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_net := v_gross - v_fee - v_cost;
    insert into "better_supabase"."owner_statements" (tenant_id, owner_type, owner_id, period_start, period_end, gross_amount, fee_amount, cost_amount, net_amount, currency)
    values (run_owner_statements.tenant, v_owner.owner_type, v_owner.owner_id, run_owner_statements.period_start, run_owner_statements.period_end, v_gross, v_fee, v_cost, v_net, v_owner.currency)
    returning * into v_stmt;
    update "better_supabase"."owner_costs" set statement_id = v_stmt.id
      where tenant_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and statement_id is null
        and occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_created := v_created + 1;
    null;
  end loop;
  return jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "better_supabase"."run_owner_statements"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."run_owner_statements"(uuid, date, date) to authenticated, service_role;

-- Approves a draft owner statement (R9).
create or replace function "better_supabase"."approve_owner_statement"(statement uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "better_supabase"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "better_supabase"."owner_statements" where id = approve_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to approve owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'draft' then
    update "better_supabase"."owner_statements" set status = 'approved', approved_at = now(), updated_at = now()
      where id = v_stmt.id returning * into v_stmt;
    null;
  end if;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "better_supabase"."approve_owner_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."approve_owner_statement"(uuid) to authenticated, service_role;

-- Marks an approved owner statement paid, idempotently by idempotency_key (R9).
-- @bsb-human-only
create or replace function "better_supabase"."pay_owner_statement"(statement uuid, idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "better_supabase"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "better_supabase"."owner_statements" where id = pay_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to pay owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'paid' then
    return to_jsonb(v_stmt);
  end if;
  update "better_supabase"."owner_statements"
    set status = 'paid',
        paid_at = now(),
        payment_key = coalesce(pay_owner_statement.idempotency_key, payment_key),
        updated_at = now()
    where id = v_stmt.id
    returning * into v_stmt;
  null;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "better_supabase"."pay_owner_statement"(uuid, text) from public, anon;
grant execute on function "better_supabase"."pay_owner_statement"(uuid, text) to authenticated, service_role;

create trigger bsb_updated_at before update on "better_supabase"."owner_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."owner_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What owner-statements declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_owner_statements"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"owner-statements","level":4,"operations":{"read":"owner_statements.read","manage":"owner_statements.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_owner_statements"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_owner_statements"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block-data owner-statements
-- @bsb-hash sha256:1be0bc3de898180d7c778f959e149f2cf1c169f4eaca95c4663466da8de6cf5c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('owner-statements', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block owner-statements@1 managed
-- @bsb-hash sha256:8347de89df81d3d00804dc22f841977ce6af0a01b6ffc55a43e3e4004c948c7d
-- Periodic owner payout statements over leases and rentals: owner agreements with management fee in basis points, owner costs, idempotent statement runs per owner and period, approval and payout.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Periodic owner payout statements over leases and rentals (R9).
create table "better_supabase"."owner_agreements" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  fee_bps integer not null default 0 constraint bsb_owner_agreements_fee_bps_check check (fee_bps >= 0 and fee_bps <= 10000),
  period text not null default 'monthly' constraint bsb_owner_agreements_period_check check (period in ('monthly', 'quarterly', 'annual')),
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, asset_id)
);
grant select, delete on "better_supabase"."owner_agreements" to service_role;

create table "better_supabase"."owner_costs" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  amount bigint not null,
  description text not null,
  occurred_on date not null default current_date,
  currency text not null default 'EUR',
  statement_id uuid,
  created_at timestamptz not null default now()
);
grant select, delete on "better_supabase"."owner_costs" to service_role;
create index bsb_owner_costs_tenant_idx on "better_supabase"."owner_costs" (tenant_id);

create table "better_supabase"."owner_statements" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  period_start date not null,
  period_end date not null,
  gross_amount bigint not null default 0,
  fee_amount bigint not null default 0,
  cost_amount bigint not null default 0,
  net_amount bigint not null default 0,
  currency text not null default 'EUR',
  status text not null default 'draft' constraint bsb_owner_statements_status_check check (status in ('draft', 'approved', 'paid')),
  approved_at timestamptz,
  paid_at timestamptz,
  payment_key text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, owner_type, owner_id, period_start, period_end)
);
grant select, delete on "better_supabase"."owner_statements" to service_role;

create table "better_supabase"."owner_statement_lines" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  statement_id uuid not null references "better_supabase"."owner_statements"(id) on delete cascade,
  asset_id uuid,
  kind text not null constraint bsb_owner_statement_lines_kind_check check (kind in ('rent', 'fee', 'cost')),
  description text not null,
  amount bigint not null,
  source_type text,
  source_id text,
  created_at timestamptz not null default now()
);
grant select, delete on "better_supabase"."owner_statement_lines" to service_role;
create index bsb_owner_statement_lines_tenant_idx on "better_supabase"."owner_statement_lines" (tenant_id);
create index bsb_owner_statement_lines_statement_idx on "better_supabase"."owner_statement_lines" (statement_id);

-- Creates or updates the owner management agreement for an asset (R9).
create or replace function "better_supabase"."set_owner_agreement"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  fee_bps integer,
  period text default 'monthly',
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."owner_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_owner_agreement.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to manage owner agreements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "better_supabase"."owner_agreements" (tenant_id, asset_id, owner_type, owner_id, fee_bps, period, currency, active)
  values (set_owner_agreement.tenant, set_owner_agreement.asset_id, set_owner_agreement.owner_type, set_owner_agreement.owner_id, set_owner_agreement.fee_bps, set_owner_agreement.period, set_owner_agreement.currency, true)
  on conflict (tenant_id, asset_id) do update
    set owner_type = excluded.owner_type,
        owner_id = excluded.owner_id,
        fee_bps = excluded.fee_bps,
        period = excluded.period,
        currency = excluded.currency,
        active = true,
        updated_at = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) from public, anon;
grant execute on function "better_supabase"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) to authenticated, service_role;

-- Records an owner-charged cost to be deducted on the next statement run (R9).
create or replace function "better_supabase"."add_owner_cost"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  amount bigint,
  description text,
  occurred_on date default null,
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."owner_costs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', add_owner_cost.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to record owner costs' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "better_supabase"."owner_costs" (tenant_id, asset_id, owner_type, owner_id, amount, description, occurred_on, currency)
  values (add_owner_cost.tenant, add_owner_cost.asset_id, add_owner_cost.owner_type, add_owner_cost.owner_id, add_owner_cost.amount, add_owner_cost.description, coalesce(add_owner_cost.occurred_on, current_date), add_owner_cost.currency)
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) from public, anon;
grant execute on function "better_supabase"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) to authenticated, service_role;

-- Generates one statement per owner for [period_start, period_end]; a second run adds nothing (R9).
create or replace function "better_supabase"."run_owner_statements"(
  tenant uuid,
  period_start date,
  period_end date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner record;
  v_stmt "better_supabase"."owner_statements"%rowtype;
  v_gross bigint;
  v_fee bigint;
  v_cost bigint;
  v_net bigint;
  v_created integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_owner_statements.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to run owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  for v_owner in
    select distinct owner_type, owner_id, currency
    from "better_supabase"."owner_agreements"
    where tenant_id = run_owner_statements.tenant and active
  loop
    if exists (
      select 1 from "better_supabase"."owner_statements"
      where tenant_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and period_start = run_owner_statements.period_start
        and period_end = run_owner_statements.period_end
    ) then
      continue;
    end if;
    v_gross := 0;
    v_fee := 0;
    select coalesce(sum(c.amount), 0) into v_cost
      from "better_supabase"."owner_costs" c
      where c.tenant_id = run_owner_statements.tenant
        and c.owner_type = v_owner.owner_type
        and c.owner_id = v_owner.owner_id
        and c.statement_id is null
        and c.occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_net := v_gross - v_fee - v_cost;
    insert into "better_supabase"."owner_statements" (tenant_id, owner_type, owner_id, period_start, period_end, gross_amount, fee_amount, cost_amount, net_amount, currency)
    values (run_owner_statements.tenant, v_owner.owner_type, v_owner.owner_id, run_owner_statements.period_start, run_owner_statements.period_end, v_gross, v_fee, v_cost, v_net, v_owner.currency)
    returning * into v_stmt;
    update "better_supabase"."owner_costs" set statement_id = v_stmt.id
      where tenant_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and statement_id is null
        and occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_created := v_created + 1;
    perform "better_supabase".emit_event('owner_statement.created', jsonb_build_object('organizationId', v_stmt.tenant_id, 'id', v_stmt.id, 'ownerType', v_stmt.owner_type, 'ownerId', v_stmt.owner_id, 'periodStart', v_stmt.period_start::text, 'periodEnd', v_stmt.period_end::text, 'netAmount', v_stmt.net_amount::text, 'currency', v_stmt.currency), 'owner-statements/' || v_stmt.id::text, (v_stmt.tenant_id)::text, 'owner_statement.created:' || v_stmt.id::text, 'better-supabase/owner-statements');
  end loop;
  return jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "better_supabase"."run_owner_statements"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."run_owner_statements"(uuid, date, date) to authenticated, service_role;

-- Approves a draft owner statement (R9).
create or replace function "better_supabase"."approve_owner_statement"(statement uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "better_supabase"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "better_supabase"."owner_statements" where id = approve_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to approve owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'draft' then
    update "better_supabase"."owner_statements" set status = 'approved', approved_at = now(), updated_at = now()
      where id = v_stmt.id returning * into v_stmt;
    perform "better_supabase".emit_event('owner_statement.approved', jsonb_build_object('organizationId', v_stmt.tenant_id, 'id', v_stmt.id, 'ownerType', v_stmt.owner_type, 'ownerId', v_stmt.owner_id, 'periodStart', v_stmt.period_start::text, 'periodEnd', v_stmt.period_end::text, 'netAmount', v_stmt.net_amount::text, 'currency', v_stmt.currency), 'owner-statements/' || v_stmt.id::text, (v_stmt.tenant_id)::text, 'owner_statement.approved:' || v_stmt.id::text, 'better-supabase/owner-statements');
  end if;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "better_supabase"."approve_owner_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."approve_owner_statement"(uuid) to authenticated, service_role;

-- Marks an approved owner statement paid, idempotently by idempotency_key (R9).
-- @bsb-human-only
create or replace function "better_supabase"."pay_owner_statement"(statement uuid, idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "better_supabase"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "better_supabase"."owner_statements" where id = pay_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to pay owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'paid' then
    return to_jsonb(v_stmt);
  end if;
  update "better_supabase"."owner_statements"
    set status = 'paid',
        paid_at = now(),
        payment_key = coalesce(pay_owner_statement.idempotency_key, payment_key),
        updated_at = now()
    where id = v_stmt.id
    returning * into v_stmt;
  perform "better_supabase".emit_event('owner_statement.paid', jsonb_build_object('organizationId', v_stmt.tenant_id, 'id', v_stmt.id, 'ownerType', v_stmt.owner_type, 'ownerId', v_stmt.owner_id, 'periodStart', v_stmt.period_start::text, 'periodEnd', v_stmt.period_end::text, 'netAmount', v_stmt.net_amount::text, 'currency', v_stmt.currency), 'owner-statements/' || v_stmt.id::text, (v_stmt.tenant_id)::text, 'owner_statement.paid:' || v_stmt.id::text, 'better-supabase/owner-statements');
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "better_supabase"."pay_owner_statement"(uuid, text) from public, anon;
grant execute on function "better_supabase"."pay_owner_statement"(uuid, text) to authenticated, service_role;

create trigger bsb_updated_at before update on "better_supabase"."owner_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."owner_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What owner-statements declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_owner_statements"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"owner-statements","level":4,"operations":{"read":"owner_statements.read","manage":"owner_statements.manage"},"tables":[
  {"name":"better_supabase.owner_agreements","table":"\"better_supabase\".\"owner_agreements\"","tenant":"tenant_id"},
  {"name":"better_supabase.owner_statements","table":"\"better_supabase\".\"owner_statements\"","tenant":"tenant_id"},
  {"name":"better_supabase.owner_statement_lines","table":"\"better_supabase\".\"owner_statement_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.owner_costs","table":"\"better_supabase\".\"owner_costs\"","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_owner_statements"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_owner_statements"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.owner_statements deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"owner_statement","event_prefix":"owner_statement"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block-data owner-statements
-- @bsb-hash sha256:1be0bc3de898180d7c778f959e149f2cf1c169f4eaca95c4663466da8de6cf5c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('owner-statements', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block owner-statements@1 managed
-- @bsb-hash sha256:4f2f735d1de0988b34950b819e25c2844993acac427686cf0f42a32b70e4461c
-- Periodic owner payout statements over leases and rentals: owner agreements with management fee in basis points, owner costs, idempotent statement runs per owner and period, approval and payout.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Periodic owner payout statements over leases and rentals (R9).
create table "app_private"."owner_agreements" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  fee_bps integer not null default 0 constraint bsb_owner_agreements_fee_bps_check check (fee_bps >= 0 and fee_bps <= 10000),
  period text not null default 'monthly' constraint bsb_owner_agreements_period_check check (period in ('monthly', 'quarterly', 'annual')),
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, asset_id)
);
grant select, delete on "app_private"."owner_agreements" to service_role;

create table "app_private"."owner_costs" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  amount bigint not null,
  description text not null,
  occurred_on date not null default current_date,
  currency text not null default 'EUR',
  statement_id uuid,
  created_at timestamptz not null default now()
);
grant select, delete on "app_private"."owner_costs" to service_role;
create index bsb_owner_costs_tenant_idx on "app_private"."owner_costs" (tenant_id);

create table "app_private"."owner_statements" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  period_start date not null,
  period_end date not null,
  gross_amount bigint not null default 0,
  fee_amount bigint not null default 0,
  cost_amount bigint not null default 0,
  net_amount bigint not null default 0,
  currency text not null default 'EUR',
  status text not null default 'draft' constraint bsb_owner_statements_status_check check (status in ('draft', 'approved', 'paid')),
  approved_at timestamptz,
  paid_at timestamptz,
  payment_key text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, owner_type, owner_id, period_start, period_end)
);
grant select, delete on "app_private"."owner_statements" to service_role;

create table "app_private"."owner_statement_lines" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  statement_id uuid not null references "app_private"."owner_statements"(id) on delete cascade,
  asset_id uuid,
  kind text not null constraint bsb_owner_statement_lines_kind_check check (kind in ('rent', 'fee', 'cost')),
  description text not null,
  amount bigint not null,
  source_type text,
  source_id text,
  created_at timestamptz not null default now()
);
grant select, delete on "app_private"."owner_statement_lines" to service_role;
create index bsb_owner_statement_lines_tenant_idx on "app_private"."owner_statement_lines" (tenant_id);
create index bsb_owner_statement_lines_statement_idx on "app_private"."owner_statement_lines" (statement_id);

-- Creates or updates the owner management agreement for an asset (R9).
create or replace function "app_private"."set_owner_agreement"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  fee_bps integer,
  period text default 'monthly',
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."owner_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_owner_agreement.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to manage owner agreements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "app_private"."owner_agreements" (tenant_id, asset_id, owner_type, owner_id, fee_bps, period, currency, active)
  values (set_owner_agreement.tenant, set_owner_agreement.asset_id, set_owner_agreement.owner_type, set_owner_agreement.owner_id, set_owner_agreement.fee_bps, set_owner_agreement.period, set_owner_agreement.currency, true)
  on conflict (tenant_id, asset_id) do update
    set owner_type = excluded.owner_type,
        owner_id = excluded.owner_id,
        fee_bps = excluded.fee_bps,
        period = excluded.period,
        currency = excluded.currency,
        active = true,
        updated_at = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "app_private"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) from public, anon;
grant execute on function "app_private"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) to authenticated, service_role;

-- Records an owner-charged cost to be deducted on the next statement run (R9).
create or replace function "app_private"."add_owner_cost"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  amount bigint,
  description text,
  occurred_on date default null,
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."owner_costs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', add_owner_cost.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to record owner costs' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "app_private"."owner_costs" (tenant_id, asset_id, owner_type, owner_id, amount, description, occurred_on, currency)
  values (add_owner_cost.tenant, add_owner_cost.asset_id, add_owner_cost.owner_type, add_owner_cost.owner_id, add_owner_cost.amount, add_owner_cost.description, coalesce(add_owner_cost.occurred_on, current_date), add_owner_cost.currency)
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "app_private"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) from public, anon;
grant execute on function "app_private"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) to authenticated, service_role;

-- Generates one statement per owner for [period_start, period_end]; a second run adds nothing (R9).
create or replace function "app_private"."run_owner_statements"(
  tenant uuid,
  period_start date,
  period_end date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner record;
  v_stmt "app_private"."owner_statements"%rowtype;
  v_gross bigint;
  v_fee bigint;
  v_cost bigint;
  v_net bigint;
  v_created integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_owner_statements.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to run owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  for v_owner in
    select distinct owner_type, owner_id, currency
    from "app_private"."owner_agreements"
    where tenant_id = run_owner_statements.tenant and active
  loop
    if exists (
      select 1 from "app_private"."owner_statements"
      where tenant_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and period_start = run_owner_statements.period_start
        and period_end = run_owner_statements.period_end
    ) then
      continue;
    end if;
    v_gross := 0;
    v_fee := 0;
    select coalesce(sum(c.amount), 0) into v_cost
      from "app_private"."owner_costs" c
      where c.tenant_id = run_owner_statements.tenant
        and c.owner_type = v_owner.owner_type
        and c.owner_id = v_owner.owner_id
        and c.statement_id is null
        and c.occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_net := v_gross - v_fee - v_cost;
    insert into "app_private"."owner_statements" (tenant_id, owner_type, owner_id, period_start, period_end, gross_amount, fee_amount, cost_amount, net_amount, currency)
    values (run_owner_statements.tenant, v_owner.owner_type, v_owner.owner_id, run_owner_statements.period_start, run_owner_statements.period_end, v_gross, v_fee, v_cost, v_net, v_owner.currency)
    returning * into v_stmt;
    update "app_private"."owner_costs" set statement_id = v_stmt.id
      where tenant_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and statement_id is null
        and occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_created := v_created + 1;
    null;
  end loop;
  return jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "app_private"."run_owner_statements"(uuid, date, date) from public, anon;
grant execute on function "app_private"."run_owner_statements"(uuid, date, date) to authenticated, service_role;

-- Approves a draft owner statement (R9).
create or replace function "app_private"."approve_owner_statement"(statement uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "app_private"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "app_private"."owner_statements" where id = approve_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to approve owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'draft' then
    update "app_private"."owner_statements" set status = 'approved', approved_at = now(), updated_at = now()
      where id = v_stmt.id returning * into v_stmt;
    null;
  end if;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "app_private"."approve_owner_statement"(uuid) from public, anon;
grant execute on function "app_private"."approve_owner_statement"(uuid) to authenticated, service_role;

-- Marks an approved owner statement paid, idempotently by idempotency_key (R9).
-- @bsb-human-only
create or replace function "app_private"."pay_owner_statement"(statement uuid, idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "app_private"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "app_private"."owner_statements" where id = pay_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to pay owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'paid' then
    return to_jsonb(v_stmt);
  end if;
  update "app_private"."owner_statements"
    set status = 'paid',
        paid_at = now(),
        payment_key = coalesce(pay_owner_statement.idempotency_key, payment_key),
        updated_at = now()
    where id = v_stmt.id
    returning * into v_stmt;
  null;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "app_private"."pay_owner_statement"(uuid, text) from public, anon;
grant execute on function "app_private"."pay_owner_statement"(uuid, text) to authenticated, service_role;

create trigger bsb_updated_at before update on "app_private"."owner_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."owner_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What owner-statements declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_owner_statements"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"owner-statements","level":4,"operations":{"read":"owner_statements.read","manage":"owner_statements.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_owner_statements"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_owner_statements"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block-data owner-statements
-- @bsb-hash sha256:1be0bc3de898180d7c778f959e149f2cf1c169f4eaca95c4663466da8de6cf5c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('owner-statements', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block owner-statements@1 managed
-- @bsb-hash sha256:957623b485a55708e91cd1bdbaa7831393e97e39e5b012d48687cf1bffc51350
-- Periodic owner payout statements over leases and rentals: owner agreements with management fee in basis points, owner costs, idempotent statement runs per owner and period, approval and payout.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Periodic owner payout statements over leases and rentals (R9).
create table "better_supabase"."owner_agreements" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  fee_bps integer not null default 0 constraint bsb_owner_agreements_fee_bps_check check (fee_bps >= 0 and fee_bps <= 10000),
  period text not null default 'monthly' constraint bsb_owner_agreements_period_check check (period in ('monthly', 'quarterly', 'annual')),
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, asset_id)
);
grant select, delete on "better_supabase"."owner_agreements" to service_role;

create table "better_supabase"."owner_costs" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  amount bigint not null,
  description text not null,
  occurred_on date not null default current_date,
  currency text not null default 'EUR',
  statement_id uuid,
  created_at timestamptz not null default now()
);
grant select, delete on "better_supabase"."owner_costs" to service_role;
create index bsb_owner_costs_tenant_idx on "better_supabase"."owner_costs" (tenant_id);

create table "better_supabase"."owner_statements" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  period_start date not null,
  period_end date not null,
  gross_amount bigint not null default 0,
  fee_amount bigint not null default 0,
  cost_amount bigint not null default 0,
  net_amount bigint not null default 0,
  currency text not null default 'EUR',
  status text not null default 'draft' constraint bsb_owner_statements_status_check check (status in ('draft', 'approved', 'paid')),
  approved_at timestamptz,
  paid_at timestamptz,
  payment_key text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, owner_type, owner_id, period_start, period_end)
);
grant select, delete on "better_supabase"."owner_statements" to service_role;

create table "better_supabase"."owner_statement_lines" (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  statement_id uuid not null references "better_supabase"."owner_statements"(id) on delete cascade,
  asset_id uuid,
  kind text not null constraint bsb_owner_statement_lines_kind_check check (kind in ('rent', 'fee', 'cost')),
  description text not null,
  amount bigint not null,
  source_type text,
  source_id text,
  created_at timestamptz not null default now()
);
grant select, delete on "better_supabase"."owner_statement_lines" to service_role;
create index bsb_owner_statement_lines_tenant_idx on "better_supabase"."owner_statement_lines" (tenant_id);
create index bsb_owner_statement_lines_statement_idx on "better_supabase"."owner_statement_lines" (statement_id);

-- Creates or updates the owner management agreement for an asset (R9).
create or replace function "better_supabase"."set_owner_agreement"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  fee_bps integer,
  period text default 'monthly',
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."owner_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_owner_agreement.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to manage owner agreements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "better_supabase"."owner_agreements" (tenant_id, asset_id, owner_type, owner_id, fee_bps, period, currency, active)
  values (set_owner_agreement.tenant, set_owner_agreement.asset_id, set_owner_agreement.owner_type, set_owner_agreement.owner_id, set_owner_agreement.fee_bps, set_owner_agreement.period, set_owner_agreement.currency, true)
  on conflict (tenant_id, asset_id) do update
    set owner_type = excluded.owner_type,
        owner_id = excluded.owner_id,
        fee_bps = excluded.fee_bps,
        period = excluded.period,
        currency = excluded.currency,
        active = true,
        updated_at = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) from public, anon;
grant execute on function "better_supabase"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) to authenticated, service_role;

-- Records an owner-charged cost to be deducted on the next statement run (R9).
create or replace function "better_supabase"."add_owner_cost"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  amount bigint,
  description text,
  occurred_on date default null,
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."owner_costs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', add_owner_cost.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to record owner costs' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "better_supabase"."owner_costs" (tenant_id, asset_id, owner_type, owner_id, amount, description, occurred_on, currency)
  values (add_owner_cost.tenant, add_owner_cost.asset_id, add_owner_cost.owner_type, add_owner_cost.owner_id, add_owner_cost.amount, add_owner_cost.description, coalesce(add_owner_cost.occurred_on, current_date), add_owner_cost.currency)
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) from public, anon;
grant execute on function "better_supabase"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) to authenticated, service_role;

-- Generates one statement per owner for [period_start, period_end]; a second run adds nothing (R9).
create or replace function "better_supabase"."run_owner_statements"(
  tenant uuid,
  period_start date,
  period_end date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner record;
  v_stmt "better_supabase"."owner_statements"%rowtype;
  v_gross bigint;
  v_fee bigint;
  v_cost bigint;
  v_net bigint;
  v_created integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_owner_statements.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to run owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  for v_owner in
    select distinct owner_type, owner_id, currency
    from "better_supabase"."owner_agreements"
    where tenant_id = run_owner_statements.tenant and active
  loop
    if exists (
      select 1 from "better_supabase"."owner_statements"
      where tenant_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and period_start = run_owner_statements.period_start
        and period_end = run_owner_statements.period_end
    ) then
      continue;
    end if;
    v_gross := 0;
    v_fee := 0;
    select coalesce(sum(c.amount), 0) into v_cost
      from "better_supabase"."owner_costs" c
      where c.tenant_id = run_owner_statements.tenant
        and c.owner_type = v_owner.owner_type
        and c.owner_id = v_owner.owner_id
        and c.statement_id is null
        and c.occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_net := v_gross - v_fee - v_cost;
    insert into "better_supabase"."owner_statements" (tenant_id, owner_type, owner_id, period_start, period_end, gross_amount, fee_amount, cost_amount, net_amount, currency)
    values (run_owner_statements.tenant, v_owner.owner_type, v_owner.owner_id, run_owner_statements.period_start, run_owner_statements.period_end, v_gross, v_fee, v_cost, v_net, v_owner.currency)
    returning * into v_stmt;
    update "better_supabase"."owner_costs" set statement_id = v_stmt.id
      where tenant_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and statement_id is null
        and occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_created := v_created + 1;
    null;
  end loop;
  return jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "better_supabase"."run_owner_statements"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."run_owner_statements"(uuid, date, date) to authenticated, service_role;

-- Approves a draft owner statement (R9).
create or replace function "better_supabase"."approve_owner_statement"(statement uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "better_supabase"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "better_supabase"."owner_statements" where id = approve_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to approve owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'draft' then
    update "better_supabase"."owner_statements" set status = 'approved', approved_at = now(), updated_at = now()
      where id = v_stmt.id returning * into v_stmt;
    null;
  end if;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "better_supabase"."approve_owner_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."approve_owner_statement"(uuid) to authenticated, service_role;

-- Marks an approved owner statement paid, idempotently by idempotency_key (R9).
-- @bsb-human-only
create or replace function "better_supabase"."pay_owner_statement"(statement uuid, idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "better_supabase"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "better_supabase"."owner_statements" where id = pay_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to pay owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'paid' then
    return to_jsonb(v_stmt);
  end if;
  update "better_supabase"."owner_statements"
    set status = 'paid',
        paid_at = now(),
        payment_key = coalesce(pay_owner_statement.idempotency_key, payment_key),
        updated_at = now()
    where id = v_stmt.id
    returning * into v_stmt;
  null;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "better_supabase"."pay_owner_statement"(uuid, text) from public, anon;
grant execute on function "better_supabase"."pay_owner_statement"(uuid, text) to authenticated, service_role;

create trigger bsb_updated_at before update on "better_supabase"."owner_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."owner_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What owner-statements declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_owner_statements"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"owner-statements","level":4,"operations":{"read":"owner_statements.read","manage":"owner_statements.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_owner_statements"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_owner_statements"() to service_role;

-- blocks.owner-statements.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."set_owner_agreement"(tenant uuid, asset_id uuid, owner_type text, owner_id text, fee_bps integer, period text default 'monthly', currency text default 'EUR')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_owner_agreement"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) from public, anon;
grant execute on function "api"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) to authenticated, service_role;

create or replace function "api"."add_owner_cost"(tenant uuid, asset_id uuid, owner_type text, owner_id text, amount bigint, description text, occurred_on date default null, currency text default 'EUR')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."add_owner_cost"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) from public, anon;
grant execute on function "api"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) to authenticated, service_role;

create or replace function "api"."run_owner_statements"(tenant uuid, period_start date, period_end date)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."run_owner_statements"($1, $2, $3) $$;
revoke execute on function "api"."run_owner_statements"(uuid, date, date) from public, anon;
grant execute on function "api"."run_owner_statements"(uuid, date, date) to authenticated, service_role;

create or replace function "api"."approve_owner_statement"(statement uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."approve_owner_statement"($1) $$;
revoke execute on function "api"."approve_owner_statement"(uuid) from public, anon;
grant execute on function "api"."approve_owner_statement"(uuid) to authenticated, service_role;

create or replace function "api"."pay_owner_statement"(statement uuid, idempotency_key text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."pay_owner_statement"($1, $2) $$;
revoke execute on function "api"."pay_owner_statement"(uuid, text) from public, anon;
grant execute on function "api"."pay_owner_statement"(uuid, text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block-data owner-statements
-- @bsb-hash sha256:1be0bc3de898180d7c778f959e149f2cf1c169f4eaca95c4663466da8de6cf5c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('owner-statements', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block owner-statements@1 managed
-- @bsb-hash sha256:1c2ad49028b5b4b4329766db49f6af1eb21b81e4d5f0a88cba3a2ca3201e01eb
-- Periodic owner payout statements over leases and rentals: owner agreements with management fee in basis points, owner costs, idempotent statement runs per owner and period, approval and payout.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Periodic owner payout statements over leases and rentals (R9).
-- better_supabase.owner_agreements is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."owner_agreements" add column if not exists id uuid default gen_random_uuid();
alter table "better_supabase"."owner_agreements" add column if not exists tenant_id uuid;
alter table "better_supabase"."owner_agreements" add column if not exists asset_id uuid;
alter table "better_supabase"."owner_agreements" add column if not exists owner_type text;
alter table "better_supabase"."owner_agreements" add column if not exists owner_id text;
alter table "better_supabase"."owner_agreements" add column if not exists fee_bps integer not null default 0 constraint bsb_owner_agreements_fee_bps_check check (fee_bps >= 0 and fee_bps <= 10000);
alter table "better_supabase"."owner_agreements" add column if not exists period text not null default 'monthly' constraint bsb_owner_agreements_period_check check (period in ('monthly', 'quarterly', 'annual'));
alter table "better_supabase"."owner_agreements" add column if not exists currency text not null default 'EUR';
alter table "better_supabase"."owner_agreements" add column if not exists active boolean not null default true;
alter table "better_supabase"."owner_agreements" add column if not exists created_at timestamptz not null default now();
alter table "better_supabase"."owner_agreements" add column if not exists updated_at timestamptz not null default now();
create index if not exists "owner_agreements_id_idx" on "better_supabase"."owner_agreements" (id);
grant select, delete on "better_supabase"."owner_agreements" to service_role;

-- better_supabase.owner_costs is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."owner_costs" add column if not exists id uuid default gen_random_uuid();
alter table "better_supabase"."owner_costs" add column if not exists tenant_id uuid;
alter table "better_supabase"."owner_costs" add column if not exists asset_id uuid;
alter table "better_supabase"."owner_costs" add column if not exists owner_type text;
alter table "better_supabase"."owner_costs" add column if not exists owner_id text;
alter table "better_supabase"."owner_costs" add column if not exists amount bigint;
alter table "better_supabase"."owner_costs" add column if not exists description text;
alter table "better_supabase"."owner_costs" add column if not exists occurred_on date not null default current_date;
alter table "better_supabase"."owner_costs" add column if not exists currency text not null default 'EUR';
alter table "better_supabase"."owner_costs" add column if not exists statement_id uuid;
alter table "better_supabase"."owner_costs" add column if not exists created_at timestamptz not null default now();
create index if not exists "owner_costs_id_idx" on "better_supabase"."owner_costs" (id);
grant select, delete on "better_supabase"."owner_costs" to service_role;
create index if not exists bsb_owner_costs_tenant_idx on "better_supabase"."owner_costs" (tenant_id);

-- better_supabase.owner_statements is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."owner_statements" add column if not exists id uuid default gen_random_uuid();
alter table "better_supabase"."owner_statements" add column if not exists tenant_id uuid;
alter table "better_supabase"."owner_statements" add column if not exists owner_type text;
alter table "better_supabase"."owner_statements" add column if not exists owner_id text;
alter table "better_supabase"."owner_statements" add column if not exists period_start date;
alter table "better_supabase"."owner_statements" add column if not exists period_end date;
alter table "better_supabase"."owner_statements" add column if not exists gross_amount bigint not null default 0;
alter table "better_supabase"."owner_statements" add column if not exists fee_amount bigint not null default 0;
alter table "better_supabase"."owner_statements" add column if not exists cost_amount bigint not null default 0;
alter table "better_supabase"."owner_statements" add column if not exists net_amount bigint not null default 0;
alter table "better_supabase"."owner_statements" add column if not exists currency text not null default 'EUR';
alter table "better_supabase"."owner_statements" add column if not exists status text not null default 'draft' constraint bsb_owner_statements_status_check check (status in ('draft', 'approved', 'paid'));
alter table "better_supabase"."owner_statements" add column if not exists approved_at timestamptz;
alter table "better_supabase"."owner_statements" add column if not exists paid_at timestamptz;
alter table "better_supabase"."owner_statements" add column if not exists payment_key text;
alter table "better_supabase"."owner_statements" add column if not exists created_at timestamptz not null default now();
alter table "better_supabase"."owner_statements" add column if not exists updated_at timestamptz not null default now();
create index if not exists "owner_statements_id_idx" on "better_supabase"."owner_statements" (id);
grant select, delete on "better_supabase"."owner_statements" to service_role;

-- better_supabase.owner_statement_lines is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."owner_statement_lines" add column if not exists id uuid default gen_random_uuid();
alter table "better_supabase"."owner_statement_lines" add column if not exists tenant_id uuid;
alter table "better_supabase"."owner_statement_lines" add column if not exists statement_id uuid references "better_supabase"."owner_statements"(id) on delete cascade;
alter table "better_supabase"."owner_statement_lines" add column if not exists asset_id uuid;
alter table "better_supabase"."owner_statement_lines" add column if not exists kind text constraint bsb_owner_statement_lines_kind_check check (kind in ('rent', 'fee', 'cost'));
alter table "better_supabase"."owner_statement_lines" add column if not exists description text;
alter table "better_supabase"."owner_statement_lines" add column if not exists amount bigint;
alter table "better_supabase"."owner_statement_lines" add column if not exists source_type text;
alter table "better_supabase"."owner_statement_lines" add column if not exists source_id text;
alter table "better_supabase"."owner_statement_lines" add column if not exists created_at timestamptz not null default now();
create index if not exists "owner_statement_lines_id_idx" on "better_supabase"."owner_statement_lines" (id);
grant select, delete on "better_supabase"."owner_statement_lines" to service_role;
create index if not exists bsb_owner_statement_lines_tenant_idx on "better_supabase"."owner_statement_lines" (tenant_id);
create index if not exists bsb_owner_statement_lines_statement_idx on "better_supabase"."owner_statement_lines" (statement_id);

-- Creates or updates the owner management agreement for an asset (R9).
create or replace function "better_supabase"."set_owner_agreement"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  fee_bps integer,
  period text default 'monthly',
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."owner_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_owner_agreement.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to manage owner agreements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "better_supabase"."owner_agreements" (tenant_id, asset_id, owner_type, owner_id, fee_bps, period, currency, active)
  values (set_owner_agreement.tenant, set_owner_agreement.asset_id, set_owner_agreement.owner_type, set_owner_agreement.owner_id, set_owner_agreement.fee_bps, set_owner_agreement.period, set_owner_agreement.currency, true)
  on conflict (tenant_id, asset_id) do update
    set owner_type = excluded.owner_type,
        owner_id = excluded.owner_id,
        fee_bps = excluded.fee_bps,
        period = excluded.period,
        currency = excluded.currency,
        active = true,
        updated_at = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) from public, anon;
grant execute on function "better_supabase"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) to authenticated, service_role;

-- Records an owner-charged cost to be deducted on the next statement run (R9).
create or replace function "better_supabase"."add_owner_cost"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  amount bigint,
  description text,
  occurred_on date default null,
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."owner_costs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', add_owner_cost.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to record owner costs' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "better_supabase"."owner_costs" (tenant_id, asset_id, owner_type, owner_id, amount, description, occurred_on, currency)
  values (add_owner_cost.tenant, add_owner_cost.asset_id, add_owner_cost.owner_type, add_owner_cost.owner_id, add_owner_cost.amount, add_owner_cost.description, coalesce(add_owner_cost.occurred_on, current_date), add_owner_cost.currency)
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) from public, anon;
grant execute on function "better_supabase"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) to authenticated, service_role;

-- Generates one statement per owner for [period_start, period_end]; a second run adds nothing (R9).
create or replace function "better_supabase"."run_owner_statements"(
  tenant uuid,
  period_start date,
  period_end date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner record;
  v_stmt "better_supabase"."owner_statements"%rowtype;
  v_gross bigint;
  v_fee bigint;
  v_cost bigint;
  v_net bigint;
  v_created integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_owner_statements.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to run owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  for v_owner in
    select distinct owner_type, owner_id, currency
    from "better_supabase"."owner_agreements"
    where tenant_id = run_owner_statements.tenant and active
  loop
    if exists (
      select 1 from "better_supabase"."owner_statements"
      where tenant_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and period_start = run_owner_statements.period_start
        and period_end = run_owner_statements.period_end
    ) then
      continue;
    end if;
    v_gross := 0;
    v_fee := 0;
    select coalesce(sum(c.amount), 0) into v_cost
      from "better_supabase"."owner_costs" c
      where c.tenant_id = run_owner_statements.tenant
        and c.owner_type = v_owner.owner_type
        and c.owner_id = v_owner.owner_id
        and c.statement_id is null
        and c.occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_net := v_gross - v_fee - v_cost;
    insert into "better_supabase"."owner_statements" (tenant_id, owner_type, owner_id, period_start, period_end, gross_amount, fee_amount, cost_amount, net_amount, currency)
    values (run_owner_statements.tenant, v_owner.owner_type, v_owner.owner_id, run_owner_statements.period_start, run_owner_statements.period_end, v_gross, v_fee, v_cost, v_net, v_owner.currency)
    returning * into v_stmt;
    update "better_supabase"."owner_costs" set statement_id = v_stmt.id
      where tenant_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and statement_id is null
        and occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_created := v_created + 1;
    null;
  end loop;
  return jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "better_supabase"."run_owner_statements"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."run_owner_statements"(uuid, date, date) to authenticated, service_role;

-- Approves a draft owner statement (R9).
create or replace function "better_supabase"."approve_owner_statement"(statement uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "better_supabase"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "better_supabase"."owner_statements" where id = approve_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to approve owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'draft' then
    update "better_supabase"."owner_statements" set status = 'approved', approved_at = now(), updated_at = now()
      where id = v_stmt.id returning * into v_stmt;
    null;
  end if;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "better_supabase"."approve_owner_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."approve_owner_statement"(uuid) to authenticated, service_role;

-- Marks an approved owner statement paid, idempotently by idempotency_key (R9).
-- @bsb-human-only
create or replace function "better_supabase"."pay_owner_statement"(statement uuid, idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "better_supabase"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "better_supabase"."owner_statements" where id = pay_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.tenant_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to pay owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'paid' then
    return to_jsonb(v_stmt);
  end if;
  update "better_supabase"."owner_statements"
    set status = 'paid',
        paid_at = now(),
        payment_key = coalesce(pay_owner_statement.idempotency_key, payment_key),
        updated_at = now()
    where id = v_stmt.id
    returning * into v_stmt;
  null;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "better_supabase"."pay_owner_statement"(uuid, text) from public, anon;
grant execute on function "better_supabase"."pay_owner_statement"(uuid, text) to authenticated, service_role;

create trigger bsb_updated_at before update on "better_supabase"."owner_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."owner_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What owner-statements declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_owner_statements"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"owner-statements","level":4,"operations":{"read":"owner_statements.read","manage":"owner_statements.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_owner_statements"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_owner_statements"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block-data owner-statements
-- @bsb-hash sha256:1be0bc3de898180d7c778f959e149f2cf1c169f4eaca95c4663466da8de6cf5c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('owner-statements', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block owner-statements@1 managed
-- @bsb-hash sha256:0b8b40d2dd92c3019d24be442cbabd760b37450e72e0a6e4a20f33d4dd993af3
-- Periodic owner payout statements over leases and rentals: owner agreements with management fee in basis points, owner costs, idempotent statement runs per owner and period, approval and payout.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Periodic owner payout statements over leases and rentals (R9).
create table "better_supabase"."owner_agreements" (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  fee_bps integer not null default 0 constraint bsb_owner_agreements_fee_bps_check check (fee_bps >= 0 and fee_bps <= 10000),
  period text not null default 'monthly' constraint bsb_owner_agreements_period_check check (period in ('monthly', 'quarterly', 'annual')),
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (org_id, asset_id)
);
grant select, delete on "better_supabase"."owner_agreements" to service_role;

create table "better_supabase"."owner_costs" (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  amount bigint not null,
  description text not null,
  occurred_on date not null default current_date,
  currency text not null default 'EUR',
  statement_id uuid,
  created_at timestamptz not null default now()
);
grant select, delete on "better_supabase"."owner_costs" to service_role;
create index bsb_owner_costs_tenant_idx on "better_supabase"."owner_costs" (org_id);

create table "better_supabase"."owner_statements" (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  period_start date not null,
  period_end date not null,
  gross_amount bigint not null default 0,
  fee_amount bigint not null default 0,
  cost_amount bigint not null default 0,
  net_amount bigint not null default 0,
  currency text not null default 'EUR',
  status text not null default 'draft' constraint bsb_owner_statements_status_check check (status in ('draft', 'approved', 'paid')),
  approved_at timestamptz,
  paid_at timestamptz,
  payment_key text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (org_id, owner_type, owner_id, period_start, period_end)
);
grant select, delete on "better_supabase"."owner_statements" to service_role;

create table "better_supabase"."owner_statement_lines" (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null,
  statement_id uuid not null references "better_supabase"."owner_statements"(id) on delete cascade,
  asset_id uuid,
  kind text not null constraint bsb_owner_statement_lines_kind_check check (kind in ('rent', 'fee', 'cost')),
  description text not null,
  amount bigint not null,
  source_type text,
  source_id text,
  created_at timestamptz not null default now()
);
grant select, delete on "better_supabase"."owner_statement_lines" to service_role;
create index bsb_owner_statement_lines_tenant_idx on "better_supabase"."owner_statement_lines" (org_id);
create index bsb_owner_statement_lines_statement_idx on "better_supabase"."owner_statement_lines" (statement_id);

-- Creates or updates the owner management agreement for an asset (R9).
create or replace function "better_supabase"."set_owner_agreement"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  fee_bps integer,
  period text default 'monthly',
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."owner_agreements"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_owner_agreement.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to manage owner agreements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "better_supabase"."owner_agreements" (org_id, asset_id, owner_type, owner_id, fee_bps, period, currency, active)
  values (set_owner_agreement.tenant, set_owner_agreement.asset_id, set_owner_agreement.owner_type, set_owner_agreement.owner_id, set_owner_agreement.fee_bps, set_owner_agreement.period, set_owner_agreement.currency, true)
  on conflict (org_id, asset_id) do update
    set owner_type = excluded.owner_type,
        owner_id = excluded.owner_id,
        fee_bps = excluded.fee_bps,
        period = excluded.period,
        currency = excluded.currency,
        active = true,
        updated_at = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) from public, anon;
grant execute on function "better_supabase"."set_owner_agreement"(uuid, uuid, text, text, integer, text, text) to authenticated, service_role;

-- Records an owner-charged cost to be deducted on the next statement run (R9).
create or replace function "better_supabase"."add_owner_cost"(
  tenant uuid,
  asset_id uuid,
  owner_type text,
  owner_id text,
  amount bigint,
  description text,
  occurred_on date default null,
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."owner_costs"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', add_owner_cost.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to record owner costs' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  insert into "better_supabase"."owner_costs" (org_id, asset_id, owner_type, owner_id, amount, description, occurred_on, currency)
  values (add_owner_cost.tenant, add_owner_cost.asset_id, add_owner_cost.owner_type, add_owner_cost.owner_id, add_owner_cost.amount, add_owner_cost.description, coalesce(add_owner_cost.occurred_on, current_date), add_owner_cost.currency)
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) from public, anon;
grant execute on function "better_supabase"."add_owner_cost"(uuid, uuid, text, text, bigint, text, date, text) to authenticated, service_role;

-- Generates one statement per owner for [period_start, period_end]; a second run adds nothing (R9).
create or replace function "better_supabase"."run_owner_statements"(
  tenant uuid,
  period_start date,
  period_end date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner record;
  v_stmt "better_supabase"."owner_statements"%rowtype;
  v_gross bigint;
  v_fee bigint;
  v_cost bigint;
  v_net bigint;
  v_created integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_owner_statements.tenant, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to run owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  for v_owner in
    select distinct owner_type, owner_id, currency
    from "better_supabase"."owner_agreements"
    where org_id = run_owner_statements.tenant and active
  loop
    if exists (
      select 1 from "better_supabase"."owner_statements"
      where org_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and period_start = run_owner_statements.period_start
        and period_end = run_owner_statements.period_end
    ) then
      continue;
    end if;
    v_gross := 0;
    v_fee := 0;
    select coalesce(sum(c.amount), 0) into v_cost
      from "better_supabase"."owner_costs" c
      where c.org_id = run_owner_statements.tenant
        and c.owner_type = v_owner.owner_type
        and c.owner_id = v_owner.owner_id
        and c.statement_id is null
        and c.occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_net := v_gross - v_fee - v_cost;
    insert into "better_supabase"."owner_statements" (org_id, owner_type, owner_id, period_start, period_end, gross_amount, fee_amount, cost_amount, net_amount, currency)
    values (run_owner_statements.tenant, v_owner.owner_type, v_owner.owner_id, run_owner_statements.period_start, run_owner_statements.period_end, v_gross, v_fee, v_cost, v_net, v_owner.currency)
    returning * into v_stmt;
    update "better_supabase"."owner_costs" set statement_id = v_stmt.id
      where org_id = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and statement_id is null
        and occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_created := v_created + 1;
    null;
  end loop;
  return jsonb_build_object('created', v_created);
end;
$$;
revoke execute on function "better_supabase"."run_owner_statements"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."run_owner_statements"(uuid, date, date) to authenticated, service_role;

-- Approves a draft owner statement (R9).
create or replace function "better_supabase"."approve_owner_statement"(statement uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "better_supabase"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "better_supabase"."owner_statements" where id = approve_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.org_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.org_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to approve owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'draft' then
    update "better_supabase"."owner_statements" set status = 'approved', approved_at = now(), updated_at = now()
      where id = v_stmt.id returning * into v_stmt;
    null;
  end if;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "better_supabase"."approve_owner_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."approve_owner_statement"(uuid) to authenticated, service_role;

-- Marks an approved owner statement paid, idempotently by idempotency_key (R9).
-- @bsb-human-only
create or replace function "better_supabase"."pay_owner_statement"(statement uuid, idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt "better_supabase"."owner_statements"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_stmt from "better_supabase"."owner_statements" where id = pay_owner_statement.statement for update;
  if not found then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.org_id, 'owner_statements.read'), false)) then
    raise exception 'owner statement not found' using errcode = 'P0002', hint = 'OWNER_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_stmt.org_id, 'owner_statements.manage'), false)) then
    raise exception 'not allowed to pay owner statements' using errcode = '42501', hint = 'STATEMENT_FORBIDDEN';
  end if;
  if v_stmt.status = 'paid' then
    return to_jsonb(v_stmt);
  end if;
  update "better_supabase"."owner_statements"
    set status = 'paid',
        paid_at = now(),
        payment_key = coalesce(pay_owner_statement.idempotency_key, payment_key),
        updated_at = now()
    where id = v_stmt.id
    returning * into v_stmt;
  null;
  return to_jsonb(v_stmt);
end;
$$;
revoke execute on function "better_supabase"."pay_owner_statement"(uuid, text) from public, anon;
grant execute on function "better_supabase"."pay_owner_statement"(uuid, text) to authenticated, service_role;

create trigger bsb_updated_at before update on "better_supabase"."owner_agreements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."owner_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What owner-statements declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_owner_statements"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"owner-statements","level":4,"operations":{"read":"owner_statements.read","manage":"owner_statements.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_owner_statements"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_owner_statements"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_212_owner_statements.sql
-- better-supabase module: owner-statements
-- @bsb-block-data owner-statements
-- @bsb-hash sha256:1be0bc3de898180d7c778f959e149f2cf1c169f4eaca95c4663466da8de6cf5c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('owner-statements', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
