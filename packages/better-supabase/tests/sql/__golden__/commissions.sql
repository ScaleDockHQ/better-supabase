-- ==== alone: schema supabase/schemas/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block commissions@1 managed
-- @bsb-hash sha256:e97ca94da05d3982621452852c5ba6017363c3ffaea5830799ba6fb71aacd0b6
-- Commission plans (flat or marginal tiers) assigned to sellers, commissions accrued on the ledger from paid records, statements per period with a payout, and the lines payroll adds.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Commission plans (flat rate or marginal tiers), their assignments to sellers,
-- the commissions accrued from paid records and the statements that collect
-- a seller's commissions per period. Amounts are bigint minor units.
create table "better_supabase"."commission_plans" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_commission_plans_name_check check (length("name") >= 1 and length("name") <= 200),
  "kind" text not null constraint bsb_commission_plans_kind_check check ("kind" in ('flat', 'tiered')),
  -- A flat plan's rate in basis points (100 is 1%).
  "rate_bps" integer constraint bsb_commission_plans_rate_bps_check check ("rate_bps" >= 0 and "rate_bps" <= 10000),
  -- A tiered plan's marginal tiers: [{ "upTo": 100000, "bps": 500 }, { "upTo": null, "bps": 800 }].
  "tiers" jsonb constraint bsb_commission_plans_tiers_check check ("tiers" is null or jsonb_typeof("tiers") = 'array'),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_commission_plans_check check (("kind" = 'flat' and "rate_bps" is not null and "tiers" is null)
    or ("kind" = 'tiered' and "rate_bps" is null and "tiers" is not null))
);
create index "commission_plans_tenant_idx" on "better_supabase"."commission_plans" ("tenant_id", "created_at" desc, "id" desc);
alter table "better_supabase"."commission_plans" enable row level security;
revoke all on "better_supabase"."commission_plans" from public, anon, authenticated;
grant select on "better_supabase"."commission_plans" to authenticated;
grant all on "better_supabase"."commission_plans" to service_role;
create policy bsb_commission_plans_read on "better_supabase"."commission_plans"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

create table "better_supabase"."commission_assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  -- A plan for one record, such as a customer, over the seller's own plan.
  "subject_type" text,
  "subject_id" text,
  "starts_on" date not null default current_date,
  "ends_on" date,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_assignments_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_commission_assignments_check1 check ("ends_on" is null or "ends_on" >= "starts_on"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_assignments_plan_idx" on "better_supabase"."commission_assignments" ("tenant_id", "plan_id");
create index "commission_assignments_plan_lookup_idx" on "better_supabase"."commission_assignments" ("plan_id");
create index "commission_assignments_seller_idx" on "better_supabase"."commission_assignments" ("tenant_id", "seller_id", "starts_on" desc);
alter table "better_supabase"."commission_assignments" enable row level security;
revoke all on "better_supabase"."commission_assignments" from public, anon, authenticated;
grant select on "better_supabase"."commission_assignments" to authenticated;
grant all on "better_supabase"."commission_assignments" to service_role;
create policy bsb_commission_assignments_read on "better_supabase"."commission_assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

create table "better_supabase"."commission_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "seller_id" uuid not null,
  "currency" text not null constraint bsb_commission_statements_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "starts_on" date not null,
  "ends_on" date not null,
  "status" text not null default 'open' constraint bsb_commission_statements_status_check check ("status" in ('open', 'finalized', 'paid')),
  "total" bigint not null default 0,
  -- The ledger transaction that paid the statement out.
  "ledger_transaction_id" uuid,
  "finalized_at" timestamptz,
  "paid_at" timestamptz,
  "paid_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_statements_check check ("ends_on" >= "starts_on"),
  unique ("tenant_id", "id"),
  unique ("tenant_id", "seller_id", "currency", "starts_on")
);
create index "commission_statements_range_idx" on "better_supabase"."commission_statements" ("tenant_id", "ends_on", "status");
alter table "better_supabase"."commission_statements" enable row level security;
revoke all on "better_supabase"."commission_statements" from public, anon, authenticated;
grant select on "better_supabase"."commission_statements" to authenticated;
grant all on "better_supabase"."commission_statements" to service_role;
create policy bsb_commission_statements_read on "better_supabase"."commission_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

create table "better_supabase"."commissions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  -- The record the commission was earned on, such as invoices and its id.
  "source_type" text not null constraint bsb_commissions_source_type_check check (length("source_type") >= 1 and length("source_type") <= 100),
  "source_id" text not null constraint bsb_commissions_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200),
  -- What the percentage was taken of, and what it came to, in minor units.
  "basis" bigint not null constraint bsb_commissions_basis_check check ("basis" > 0),
  "amount" bigint not null constraint bsb_commissions_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_commissions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "occurred_on" date not null,
  "status" text not null default 'accrued' constraint bsb_commissions_status_check check ("status" in ('accrued', 'reversed')),
  "statement_id" uuid,
  "ledger_transaction_id" uuid,
  "reversed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "source_type", "source_id", "seller_id"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_plans" ("tenant_id", "id") on delete no action,
  foreign key ("tenant_id", "statement_id") references "better_supabase"."commission_statements" ("tenant_id", "id") on delete no action
);
create index "commissions_seller_idx" on "better_supabase"."commissions" ("tenant_id", "seller_id", "currency", "occurred_on");
create index "commissions_statement_idx" on "better_supabase"."commissions" ("tenant_id", "statement_id");
create index "commissions_statement_lookup_idx" on "better_supabase"."commissions" ("statement_id", "status") where "statement_id" is not null;
create index "commissions_plan_idx" on "better_supabase"."commissions" ("tenant_id", "plan_id");
alter table "better_supabase"."commissions" enable row level security;
revoke all on "better_supabase"."commissions" from public, anon, authenticated;
grant select on "better_supabase"."commissions" to authenticated;
grant all on "better_supabase"."commissions" to service_role;
create policy bsb_commissions_read on "better_supabase"."commissions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- Versioned plans: every change of a plan keeps the version it replaced.
-- clawback_days is how long after the sale a cancellation takes the
-- commission back. payable_on is when a commission can go on a statement:
-- the sale's date plus the seller's payout plan hold. plan_version is the
-- plan version that priced a commission.
alter table "better_supabase"."commission_plans" add column "clawback_days" integer constraint bsb_commission_plans_clawback_days_check check ("clawback_days" is null or "clawback_days" >= 1 and "clawback_days" <= 3650);
alter table "better_supabase"."commission_plans" add column "version" integer not null default 1;
alter table "better_supabase"."commissions" add column "payable_on" date;
alter table "better_supabase"."commissions" add column "plan_version" integer;

create table "better_supabase"."commission_plan_versions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "version" integer not null constraint bsb_commission_plan_versions_version_check check ("version" > 0),
  "name" text not null,
  "kind" text not null,
  "rate_bps" integer,
  "tiers" jsonb,
  "clawback_days" integer,
  "created_at" timestamptz not null default now(),
  unique ("plan_id", "version"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_plan_versions_tenant_idx" on "better_supabase"."commission_plan_versions" ("tenant_id", "plan_id");
alter table "better_supabase"."commission_plan_versions" enable row level security;
revoke all on "better_supabase"."commission_plan_versions" from public, anon, authenticated;
grant select on "better_supabase"."commission_plan_versions" to authenticated;
grant all on "better_supabase"."commission_plan_versions" to service_role;
create policy bsb_commission_plan_versions_read on "better_supabase"."commission_plan_versions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

-- Payout plans say when an earned commission can be paid out: hold_days after
-- the sale. They are assigned to sellers apart from the plans that earn.
create table "better_supabase"."commission_payout_plans" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_commission_payout_plans_name_check check (length("name") >= 1 and length("name") <= 200),
  "hold_days" integer not null constraint bsb_commission_payout_plans_hold_days_check check ("hold_days" >= 0 and "hold_days" <= 3650),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "commission_payout_plans_tenant_idx" on "better_supabase"."commission_payout_plans" ("tenant_id", "created_at" desc);
alter table "better_supabase"."commission_payout_plans" enable row level security;
revoke all on "better_supabase"."commission_payout_plans" from public, anon, authenticated;
grant select on "better_supabase"."commission_payout_plans" to authenticated;
grant all on "better_supabase"."commission_payout_plans" to service_role;
create policy bsb_commission_payout_plans_read on "better_supabase"."commission_payout_plans"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

create table "better_supabase"."commission_payout_assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  "starts_on" date not null default current_date,
  "ends_on" date,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_payout_assignments_check check ("ends_on" is null or "ends_on" >= "starts_on"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_payout_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_payout_assignments_seller_idx" on "better_supabase"."commission_payout_assignments" ("tenant_id", "seller_id", "starts_on" desc);
create index "commission_payout_assignments_plan_idx" on "better_supabase"."commission_payout_assignments" ("tenant_id", "plan_id");
alter table "better_supabase"."commission_payout_assignments" enable row level security;
revoke all on "better_supabase"."commission_payout_assignments" from public, anon, authenticated;
grant select on "better_supabase"."commission_payout_assignments" to authenticated;
grant all on "better_supabase"."commission_payout_assignments" to service_role;
create policy bsb_commission_payout_assignments_read on "better_supabase"."commission_payout_assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission taken back after the sale was cancelled inside the plan's
-- clawback term. reversed: the commission was still open and is reversed.
-- netted: it was already on a finalized or paid statement, so the amount comes
-- off the seller's next statement. applied: that statement took it.
create table "better_supabase"."commission_clawbacks" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "commission_id" uuid not null unique references "better_supabase"."commissions" ("id") on delete no action,
  "seller_id" uuid not null,
  "amount" bigint not null constraint bsb_commission_clawbacks_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_commission_clawbacks_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "cancelled_on" date not null,
  "reason" text constraint bsb_commission_clawbacks_reason_check check ("reason" is null or length("reason") <= 500),
  "status" text not null constraint bsb_commission_clawbacks_status_check check ("status" in ('reversed', 'netted', 'applied')),
  "statement_id" uuid,
  "ledger_transaction_id" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "statement_id") references "better_supabase"."commission_statements" ("tenant_id", "id") on delete no action
);
create index "commission_clawbacks_seller_idx" on "better_supabase"."commission_clawbacks" ("tenant_id", "seller_id", "currency", "status");
create index "commission_clawbacks_statement_idx" on "better_supabase"."commission_clawbacks" ("tenant_id", "statement_id");
alter table "better_supabase"."commission_clawbacks" enable row level security;
revoke all on "better_supabase"."commission_clawbacks" from public, anon, authenticated;
grant select on "better_supabase"."commission_clawbacks" to authenticated;
grant all on "better_supabase"."commission_clawbacks" to service_role;
create policy bsb_commission_clawbacks_read on "better_supabase"."commission_clawbacks"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission as a bigint of minor units. A flat plan takes rate_bps of the
-- basis. A tiered plan takes each tier's bps of the part of the seller's
-- cumulative basis inside the tier, so prior is what the seller sold earlier
-- in the same month. The tiers are marginal and the last one has no upTo.
create or replace function "better_supabase"."commission_amount"(kind text, rate_bps integer, tiers jsonb, prior bigint, basis bigint)
returns bigint
language plpgsql
immutable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tier jsonb;
  v_lower numeric := 0;
  v_upper numeric;
  v_before numeric := 0;
  v_after numeric := 0;
begin
  if commission_amount.kind = 'flat' then
    return round(commission_amount.basis * commission_amount.rate_bps / 10000.0)::bigint;
  end if;
  for v_tier in
    select t.value from jsonb_array_elements(commission_amount.tiers) with ordinality as t(value, n) order by t.n
  loop
    v_upper := (v_tier ->> 'upTo')::numeric;
    v_before := v_before + greatest(0, least(coalesce(v_upper, commission_amount.prior), commission_amount.prior) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    v_after := v_after + greatest(0, least(coalesce(v_upper, commission_amount.prior + commission_amount.basis), commission_amount.prior + commission_amount.basis) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    exit when v_upper is null;
    v_lower := v_upper;
  end loop;
  return round(v_after)::bigint - round(v_before)::bigint;
end;
$$;
revoke execute on function "better_supabase"."commission_amount"(text, integer, jsonb, bigint, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_amount"(text, integer, jsonb, bigint, bigint) to service_role;

-- Whether tiers is a list of { upTo, bps } with rising upTo values and one
-- last tier without upTo.
create or replace function "better_supabase"."commission_tiers_valid"(tiers jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_tier jsonb;
  v_last numeric := 0;
  v_count integer;
  v_n integer := 0;
begin
  if jsonb_typeof(commission_tiers_valid.tiers) is distinct from 'array' then
    return false;
  end if;
  v_count := jsonb_array_length(commission_tiers_valid.tiers);
  if v_count = 0 or v_count > 50 then
    return false;
  end if;
  for v_tier in select t.value from jsonb_array_elements(commission_tiers_valid.tiers) with ordinality as t(value, n) order by t.n loop
    v_n := v_n + 1;
    if jsonb_typeof(v_tier) is distinct from 'object'
      or coalesce(v_tier ->> 'bps', '') !~ '^[0-9]{1,5}$' or (v_tier ->> 'bps')::integer > 10000 then
      return false;
    end if;
    if v_tier ->> 'upTo' is null then
      return v_n = v_count;
    end if;
    if v_tier ->> 'upTo' !~ '^[0-9]{1,18}$' or (v_tier ->> 'upTo')::numeric <= v_last then
      return false;
    end if;
    v_last := (v_tier ->> 'upTo')::numeric;
  end loop;
  return false;
end;
$$;
revoke execute on function "better_supabase"."commission_tiers_valid"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_tiers_valid"(jsonb) to service_role;

-- Creates a plan, or changes the one with plan_id. A flat plan sets rate_bps, a
-- tiered plan sets tiers. archived hides a plan from new assignments. Needs
-- commissions.manage.
create or replace function "better_supabase"."upsert_commission_plan"(tenant uuid, name text, kind text, rate_bps integer default null, tiers jsonb default null, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."commission_plans";
  v_created boolean := upsert_commission_plan.plan_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_plan.name), '') is null or length(trim(upsert_commission_plan.name)) > 200 then
    raise exception 'a plan needs a name of at most 200 characters' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_plan.kind = 'flat' then
    if upsert_commission_plan.rate_bps is null or upsert_commission_plan.rate_bps not between 0 and 10000 or upsert_commission_plan.tiers is not null then
      raise exception 'a flat plan takes rate_bps from 0 to 10000 and no tiers' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  elsif upsert_commission_plan.kind = 'tiered' then
    if upsert_commission_plan.rate_bps is not null or not "better_supabase"."commission_tiers_valid"(upsert_commission_plan.tiers) then
      raise exception 'a tiered plan takes rising { upTo, bps } tiers with a last tier that has no upTo' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  else
    raise exception 'a plan is flat or tiered' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_created then
    insert into "better_supabase"."commission_plans" ("tenant_id", "name", "kind", "rate_bps", "tiers", "archived_at")
    values (upsert_commission_plan.tenant, trim(upsert_commission_plan.name), upsert_commission_plan.kind, upsert_commission_plan.rate_bps, upsert_commission_plan.tiers,
      case when upsert_commission_plan.archived then now() end)
    returning * into v_plan;
    perform "better_supabase"."commission_plan_version"(v_plan."id", false);
    null;
  else
    update "better_supabase"."commission_plans" x set "name" = trim(upsert_commission_plan.name), "kind" = upsert_commission_plan.kind,
      "rate_bps" = upsert_commission_plan.rate_bps, "tiers" = upsert_commission_plan.tiers,
      "archived_at" = case when upsert_commission_plan.archived then coalesce(x."archived_at", now()) end,
      "updated_at" = now()
    where x."id" = upsert_commission_plan.plan_id and x."tenant_id" = upsert_commission_plan.tenant
    returning * into v_plan;
    if not found then
      raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
    perform "better_supabase"."commission_plan_version"(v_plan."id", true);
    select * into v_plan from "better_supabase"."commission_plans" x where x."id" = v_plan."id";
    null;
  end if;
  return jsonb_build_object('id', v_plan."id", 'organizationId', v_plan."tenant_id", 'name', v_plan."name", 'kind', v_plan."kind", 'rateBps', v_plan."rate_bps", 'tiers', v_plan."tiers", 'archivedAt', v_plan."archived_at", 'createdAt', v_plan."created_at", 'updatedAt', v_plan."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a plan from starts_on until ends_on. With a subject the
-- plan applies to sales on that record only, and wins over the seller's own
-- plan. Needs commissions.manage.
create or replace function "better_supabase"."assign_commission_plan"(tenant uuid, plan_id uuid, seller_id uuid, subject_type text default null, subject_id text default null, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_plan.seller_id is null or (assign_commission_plan.subject_type is null) <> (assign_commission_plan.subject_id is null)
    or (assign_commission_plan.ends_on is not null and assign_commission_plan.ends_on < coalesce(assign_commission_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller, a subject with both parts and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."commission_plans" x
    where x."id" = assign_commission_plan.plan_id and x."tenant_id" = assign_commission_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."commission_assignments" ("tenant_id", "plan_id", "seller_id", "subject_type", "subject_id", "starts_on", "ends_on")
  values (assign_commission_plan.tenant, assign_commission_plan.plan_id, assign_commission_plan.seller_id, assign_commission_plan.subject_type,
    assign_commission_plan.subject_id, coalesce(assign_commission_plan.starts_on, current_date), assign_commission_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) from public, anon;
grant execute on function "better_supabase"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) to authenticated, service_role;

-- Ends an assignment today. Needs commissions.manage.
create or replace function "better_supabase"."end_commission_assignment"(assignment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."commission_assignments" x where x."id" = end_commission_assignment.assignment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such assignment' using errcode = 'P0002', hint = 'COMMISSION_ASSIGNMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  update "better_supabase"."commission_assignments" x set "ends_on" = greatest(current_date, x."starts_on")
  where x."id" = v_row."id" and (x."ends_on" is null or x."ends_on" > current_date)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."end_commission_assignment"(uuid) from public, anon;
grant execute on function "better_supabase"."end_commission_assignment"(uuid) to authenticated, service_role;

-- The plan that applies to a seller on a date: the one assigned for the
-- subject, else the seller's own. Null when the seller has none.
create or replace function "better_supabase"."commission_plan_for"(tenant uuid, seller_id uuid, subject_type text, subject_id text, on_date date)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."plan_id" from "better_supabase"."commission_assignments" x
  join "better_supabase"."commission_plans" y on y."id" = x."plan_id" and y."archived_at" is null
  where x."tenant_id" = commission_plan_for.tenant and x."seller_id" = commission_plan_for.seller_id
    and x."starts_on" <= commission_plan_for.on_date and (x."ends_on" is null or x."ends_on" >= commission_plan_for.on_date)
    and (x."subject_type" is null or (x."subject_type" = commission_plan_for.subject_type and x."subject_id" = commission_plan_for.subject_id))
  order by (x."subject_type" is not null) desc, x."starts_on" desc, x."created_at" desc
  limit 1
$$;
revoke execute on function "better_supabase"."commission_plan_for"(uuid, uuid, text, text, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_plan_for"(uuid, uuid, text, text, date) to service_role;

-- Accrues a commission without checking the caller: the invoice trigger and
-- accrue_commission call it. It returns the earlier commission of the same
-- seller on the same record, or null when the seller has no plan or the
-- commission rounds to nothing. The ledger moves the amount from the
-- commission expense account to the seller's payable account.
create or replace function "better_supabase"."commission_accrue"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_plan "better_supabase"."commission_plans";
  v_on date := coalesce(commission_accrue.occurred_on, current_date);
  v_currency text := upper(commission_accrue.currency);
  v_prior bigint;
  v_amount bigint;
  v_tx uuid;
  v_kind text;
  v_rate integer;
  v_tiers jsonb;
  v_version integer;
begin
  if commission_accrue.seller_id is null or nullif(trim(commission_accrue.source_type), '') is null
    or nullif(trim(commission_accrue.source_id), '') is null or coalesce(commission_accrue.basis, 0) <= 0
    or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a commission needs a seller, a source, a positive basis and a currency code' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(commission_accrue.tenant::text || commission_accrue.seller_id::text, 0));
  select * into v_entry from "better_supabase"."commissions" x
  where x."tenant_id" = commission_accrue.tenant and x."source_type" = commission_accrue.source_type
    and x."source_id" = commission_accrue.source_id and x."seller_id" = commission_accrue.seller_id;
  if found then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  select y.* into v_plan from "better_supabase"."commission_plans" y
  where y."id" = "better_supabase"."commission_plan_for"(commission_accrue.tenant, commission_accrue.seller_id, commission_accrue.subject_type, commission_accrue.subject_id, v_on);
  if not found then
    return null;
  end if;
  select coalesce(sum(x."basis"), 0) into v_prior from "better_supabase"."commissions" x
  where x."tenant_id" = commission_accrue.tenant and x."seller_id" = commission_accrue.seller_id
    and x."plan_id" = v_plan."id" and x."currency" = v_currency and x."status" = 'accrued'
    and date_trunc('month', x."occurred_on"::timestamp) = date_trunc('month', v_on::timestamp);
  -- The plan version in force on the sale's date prices it; a sale dated
  -- before the first version takes the first.
  select y."version", y."kind", y."rate_bps", y."tiers"
    into v_version, v_kind, v_rate, v_tiers
    from "better_supabase"."commission_plan_versions" y
    where y."plan_id" = v_plan."id" and y."created_at"::date <= v_on
    order by y."version" desc limit 1;
  if v_version is null then
    select y."version", y."kind", y."rate_bps", y."tiers"
      into v_version, v_kind, v_rate, v_tiers
      from "better_supabase"."commission_plan_versions" y
      where y."plan_id" = v_plan."id"
      order by y."version" limit 1;
  end if;
  if v_version is null then
    v_version := v_plan."version";
    v_kind := v_plan."kind";
    v_rate := v_plan."rate_bps";
    v_tiers := v_plan."tiers";
  end if;
  v_amount := "better_supabase"."commission_amount"(v_kind, v_rate, v_tiers, v_prior, commission_accrue.basis);
  if v_amount <= 0 then
    return null;
  end if;
  v_tx := "better_supabase"."ledger_post"(commission_accrue.tenant, 'commission.accrual',
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'expense', 'commissions:expense:' || v_currency::text, 'Commissions', v_currency::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', (-v_amount)::text),
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'payable', 'commissions:payable:' || commission_accrue.seller_id::text || ':' || v_currency::text, 'Commissions payable', v_currency::text, 0::smallint, null, null, commission_accrue.seller_id, true, 'commissions.read', 'commissions', null), 'amount', v_amount::text)),
    'commissions', commission_accrue.source_type || '/' || commission_accrue.source_id, null,
    'commission:' || commission_accrue.source_type || ':' || commission_accrue.source_id || ':' || commission_accrue.seller_id::text,
    v_on::timestamptz,
    jsonb_build_object('sellerId', commission_accrue.seller_id, 'planId', v_plan."id"));
  insert into "better_supabase"."commissions" ("tenant_id", "plan_id", "seller_id", "source_type", "source_id", "basis", "amount", "currency", "occurred_on", "ledger_transaction_id", "plan_version", "payable_on")
  values (commission_accrue.tenant, v_plan."id", commission_accrue.seller_id, commission_accrue.source_type, commission_accrue.source_id,
    commission_accrue.basis, v_amount, v_currency, v_on, v_tx, v_version, v_on + "better_supabase"."commission_payout_hold"(commission_accrue.tenant, commission_accrue.seller_id, v_on))
  returning * into v_entry;
  null;
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "better_supabase"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) to service_role;

-- Accrues a commission for a seller on a record the app sold, such as an order
-- or a payment the invoice trigger does not see. basis is the amount in minor
-- units the plan takes its percentage of. Calling it again for the same seller
-- and record returns the first commission. Needs commissions.write.
create or replace function "better_supabase"."accrue_commission"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (accrue_commission.tenant is not null and coalesce(better_supabase.can('tenant', accrue_commission.tenant, 'commissions.write'), false))) then
    raise exception 'not allowed to accrue commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "better_supabase"."commission_accrue"(accrue_commission.tenant, accrue_commission.seller_id, accrue_commission.source_type, accrue_commission.source_id,
    accrue_commission.basis, accrue_commission.currency, accrue_commission.occurred_on, accrue_commission.subject_type, accrue_commission.subject_id);
end;
$$;
revoke execute on function "better_supabase"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon;
grant execute on function "better_supabase"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) to authenticated, service_role;

-- Reverses an accrued commission, for example after a refund. The ledger gets
-- the opposite transaction. A commission on a finalized or paid statement
-- can't be reversed. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."reverse_commission"(commission_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_entry from "better_supabase"."commissions" x where x."id" = reverse_commission.commission_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_entry."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission' using errcode = 'P0002', hint = 'COMMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_entry."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to reverse commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_entry."status" = 'reversed' then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  if v_entry."statement_id" is not null then
    select y."status" into v_status from "better_supabase"."commission_statements" y where y."id" = v_entry."statement_id";
    if v_status <> 'open' then
      raise exception 'the commission is on a statement that is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
    end if;
  end if;
  perform "better_supabase"."ledger_post"(v_entry."tenant_id", 'commission.reversal',
    (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
      from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
    'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(reverse_commission.reason), ''),
    'commission-reversal:' || v_entry."id"::text, null,
    jsonb_build_object('reversal', true, 'reason', nullif(trim(reverse_commission.reason), '')),
    v_entry."ledger_transaction_id");
  update "better_supabase"."commissions" x set "status" = 'reversed', "reversed_at" = now()
  where x."id" = v_entry."id" returning * into v_entry;
  if v_entry."statement_id" is not null then
    update "better_supabase"."commission_statements" y set "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = y."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = y."id" and z."status" = 'applied'), 0))
    where y."id" = v_entry."statement_id";
  end if;
  null;
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_commission"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reverse_commission"(uuid, text) to authenticated, service_role;

-- Collects a seller's accrued commissions payable from starts_on to ends_on
-- (the sale's date, or with a payout plan its date plus the hold) that are on
-- no statement into the open statement of that range, takes the seller's
-- pending clawbacks off it, and updates its total. Without checking the caller: build_commission_statement
-- and the period close call it.
create or replace function "better_supabase"."commission_statement_build"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x
  where x."tenant_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."starts_on" = commission_statement_build.starts_on
  for update;
  if found and v_statement."status" <> 'open' then
    raise exception 'the statement of this range is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
  end if;
  if not found then
    insert into "better_supabase"."commission_statements" ("tenant_id", "seller_id", "currency", "starts_on", "ends_on")
    values (commission_statement_build.tenant, commission_statement_build.seller_id, commission_statement_build.currency,
      commission_statement_build.starts_on, commission_statement_build.ends_on)
    returning * into v_statement;
  end if;
  update "better_supabase"."commissions" x set "statement_id" = v_statement."id"
  where x."tenant_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."status" = 'accrued' and x."statement_id" is null
    and coalesce(x."payable_on", x."occurred_on") between commission_statement_build.starts_on and commission_statement_build.ends_on;
  update "better_supabase"."commission_clawbacks" z set "statement_id" = v_statement."id", "status" = 'applied'
  where z."tenant_id" = commission_statement_build.tenant and z."seller_id" = commission_statement_build.seller_id and z."currency" = commission_statement_build.currency and z."status" = 'netted' and z."statement_id" is null;
  update "better_supabase"."commission_statements" x set "ends_on" = commission_statement_build.ends_on, "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id";
  return v_statement."id";
end;
$$;
revoke execute on function "better_supabase"."commission_statement_build"(uuid, uuid, text, date, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_statement_build"(uuid, uuid, text, date, date) to service_role;

-- Builds the statement of one seller and currency for a date range. Calling
-- it again adds commissions accrued since, until the statement is finalized.
-- Needs commissions.manage.
create or replace function "better_supabase"."build_commission_statement"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_statement "better_supabase"."commission_statements";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (build_commission_statement.tenant is not null and coalesce(better_supabase.can('tenant', build_commission_statement.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to build commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if build_commission_statement.seller_id is null or upper(build_commission_statement.currency) !~ '^[A-Z]{3}$'
    or build_commission_statement.starts_on is null or build_commission_statement.ends_on is null
    or build_commission_statement.ends_on < build_commission_statement.starts_on then
    raise exception 'a statement needs a seller, a currency code and a range that ends on or after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  v_id := "better_supabase"."commission_statement_build"(build_commission_statement.tenant, build_commission_statement.seller_id,
    upper(build_commission_statement.currency), build_commission_statement.starts_on, build_commission_statement.ends_on);
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = v_id;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."build_commission_statement"(uuid, uuid, text, date, date) from public, anon;
grant execute on function "better_supabase"."build_commission_statement"(uuid, uuid, text, date, date) to authenticated, service_role;

-- Locks a statement: its commissions can't be reversed afterwards. Without
-- checking the caller; finalize_commission_statement and the period close
-- call it.
create or replace function "better_supabase"."commission_statement_finalize"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = commission_statement_finalize.statement_id for update;
  if not found then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if v_statement."status" <> 'open' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  update "better_supabase"."commission_statements" x set "status" = 'finalized', "finalized_at" = now(), "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id" returning * into v_statement;
  null;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."commission_statement_finalize"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_statement_finalize"(uuid) to service_role;

-- Finalizes an open statement. Finalizing a finalized or paid statement
-- returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."finalize_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."commission_statements" x where x."id" = finalize_commission_statement.statement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to finalize commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "better_supabase"."commission_statement_finalize"(finalize_commission_statement.statement_id);
end;
$$;
revoke execute on function "better_supabase"."finalize_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."finalize_commission_statement"(uuid) to authenticated, service_role;

-- Pays a finalized statement out: the ledger moves the total from the
-- seller's payable account to the commissions paid account. Paying a paid
-- statement returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."pay_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = pay_commission_statement.statement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to pay commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_statement."status" = 'paid' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  if v_statement."status" <> 'finalized' then
    raise exception 'finalize the statement before paying it' using errcode = '55000', hint = 'COMMISSION_STATEMENT_OPEN';
  end if;
  if v_statement."total" > 0 then
    v_tx := "better_supabase"."ledger_post"(v_statement."tenant_id", 'commission.payout',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."tenant_id", 'payable', 'commissions:payable:' || v_statement."seller_id"::text || ':' || v_statement."currency"::text, 'Commissions payable', v_statement."currency"::text, 0::smallint, null, null, v_statement."seller_id", true, 'commissions.read', 'commissions', null), 'amount', (-v_statement."total")::text),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."tenant_id", 'paid', 'commissions:paid:' || v_statement."currency"::text, 'Commissions paid', v_statement."currency"::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', v_statement."total"::text)),
      'commission-statements', v_statement."id"::text, null,
      'commission-statement:' || v_statement."id"::text, null,
      jsonb_build_object('sellerId', v_statement."seller_id"));
  end if;
  update "better_supabase"."commission_statements" x set "status" = 'paid', "paid_at" = now(), "paid_by" = auth.uid(), "ledger_transaction_id" = v_tx
  where x."id" = v_statement."id" returning * into v_statement;
  null;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."pay_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."pay_commission_statement"(uuid) to authenticated, service_role;

-- A statement with its commissions. Needs commissions.read, or the seller's
-- own statement.
create or replace function "better_supabase"."get_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = get_commission_statement.statement_id;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.read'), false))) or v_statement."seller_id" = (select auth.uid())) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at") || jsonb_build_object('entries', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'planId', y."plan_id", 'sellerId', y."seller_id", 'sourceType', y."source_type", 'sourceId', y."source_id", 'basis', y."basis"::text, 'amount', y."amount"::text, 'currency', y."currency", 'occurredOn', y."occurred_on", 'status', y."status", 'statementId', y."statement_id", 'ledgerTransactionId', y."ledger_transaction_id", 'reversedAt', y."reversed_at", 'createdAt', y."created_at") order by y."occurred_on", y."created_at")
    from "better_supabase"."commissions" y where y."statement_id" = v_statement."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."get_commission_statement"(uuid) to authenticated, service_role;

-- An organization's statements, newest first. filters is { seller (a value or a
-- list), status (a value or a list), sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749). Needs commissions.read;
-- without it a member sees their own.
create or replace function "better_supabase"."list_commission_statements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_statements.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_statements.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('endsOn', 'createdAt', 'total') then
    raise exception 'sort is one of endsOn, createdAt, total' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" >= (v_after ->> 0)::numeric and ((x."total" > (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" <= (v_after ->> 0)::numeric and ((x."total" < (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commission_statements"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commission_statements"(uuid, jsonb) to authenticated, service_role;

-- An organization's accrued commissions, newest first. filters is { seller (a
-- value or a list), status (a value or a list), sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749). Needs
-- commissions.read; without it a member sees their own.
create or replace function "better_supabase"."list_commissions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commissions.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commissions.tenant is not null and coalesce(better_supabase.can('tenant', list_commissions.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('occurredOn', 'createdAt', 'amount') then
    raise exception 'sort is one of occurredOn, createdAt, amount' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" >= (v_after ->> 0)::numeric and ((x."amount" > (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" <= (v_after ->> 0)::numeric and ((x."amount" < (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commissions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commissions"(uuid, jsonb) to authenticated, service_role;

-- An organization's plans and the assignments of each, newest first. filters
-- is { archived, sort, direction, facet, count, limit, after, paged,
-- total, totalCap } (ADR 0749). Needs commissions.read.
create or replace function "better_supabase"."list_commission_plans"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_plans.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_plans.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_plans.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name') then
    raise exception 'sort is one of createdAt, name' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name" <= (v_after ->> 0)::text and ((x."name" < (v_after ->> 0)::text) or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commission_plans"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commission_plans"(uuid, jsonb) to authenticated, service_role;

-- What payroll adds for commissions: one line per seller and currency with
-- the total of the finalized and paid statements that end from from_date to
-- to_date. A payroll run reads it as the service role, or as a member with
-- commissions.read; payroll-export does not collect it by itself. amount is
-- in minor units, as text.
create or replace function "better_supabase"."commission_payroll_lines"(tenant uuid, from_date date, to_date date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (commission_payroll_lines.tenant is not null and coalesce(better_supabase.can('tenant', commission_payroll_lines.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('userId', y.seller, 'currency', y.currency, 'amount', y.amount::text, 'statementIds', y.ids) order by y.seller, y.currency)
    from (
      select x."seller_id" as seller, x."currency" as currency, sum(x."total") as amount, jsonb_agg(x."id" order by x."ends_on") as ids
      from "better_supabase"."commission_statements" x
      where x."tenant_id" = commission_payroll_lines.tenant and x."status" in ('finalized', 'paid')
        and x."ends_on" between commission_payroll_lines.from_date and commission_payroll_lines.to_date and x."total" > 0
      group by x."seller_id", x."currency"
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."commission_payroll_lines"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."commission_payroll_lines"(uuid, date, date) to authenticated, service_role;

-- The period engine's close step for a commission period (ADR 0197): builds
-- and finalizes every seller's statement for the range, so a closed period
-- has no accrued commission outside a locked statement.
create or replace function "better_supabase"."commission_close_range"(tenant uuid, starts_on date, ends_on date)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row record;
  v_id uuid;
begin
  for v_row in
    select distinct x."seller_id" as seller, x."currency" as currency from "better_supabase"."commissions" x
    where x."tenant_id" = commission_close_range.tenant and x."status" = 'accrued' and x."statement_id" is null
      and x."occurred_on" between commission_close_range.starts_on and commission_close_range.ends_on
  loop
    perform "better_supabase"."commission_statement_build"(commission_close_range.tenant, v_row.seller, v_row.currency, commission_close_range.starts_on, commission_close_range.ends_on);
  end loop;
  for v_id in
    select x."id" from "better_supabase"."commission_statements" x
    where x."tenant_id" = commission_close_range.tenant and x."status" = 'open'
      and x."starts_on" >= commission_close_range.starts_on and x."ends_on" <= commission_close_range.ends_on
  loop
    perform "better_supabase"."commission_statement_finalize"(v_id);
  end loop;
end;
$$;
revoke execute on function "better_supabase"."commission_close_range"(uuid, date, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_close_range"(uuid, date, date) to service_role;

-- Keeps a plan's current terms as a version. bump moves the plan to its next
-- version first. Only functions of this schema call it.
create or replace function "better_supabase"."commission_plan_version"(plan_id uuid, bump boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if commission_plan_version.bump then
    update "better_supabase"."commission_plans" x set "version" = x."version" + 1 where x."id" = commission_plan_version.plan_id;
  end if;
  insert into "better_supabase"."commission_plan_versions" ("tenant_id", "plan_id", "version", "name", "kind", "rate_bps", "tiers", "clawback_days")
  select x."tenant_id", x."id", x."version", x."name", x."kind", x."rate_bps", x."tiers", x."clawback_days"
  from "better_supabase"."commission_plans" x where x."id" = commission_plan_version.plan_id
    and not exists (select 1 from "better_supabase"."commission_plan_versions" y where y."plan_id" = x."id" and y."version" = x."version");
end;
$$;
revoke execute on function "better_supabase"."commission_plan_version"(uuid, boolean) from public, anon, authenticated;

-- Sets how many days after a sale a cancellation takes the commission back,
-- or null for no clawback. It is a new version of the plan: commissions
-- already accrued keep the version that priced them. Needs commissions.manage.
create or replace function "better_supabase"."set_commission_plan_clawback"(plan_id uuid, clawback_days integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."commission_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_plan from "better_supabase"."commission_plans" x where x."id" = set_commission_plan_clawback.plan_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if set_commission_plan_clawback.clawback_days is not null and set_commission_plan_clawback.clawback_days not between 1 and 3650 then
    raise exception 'clawback_days is from 1 to 3650, or null for none' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  update "better_supabase"."commission_plans" x set "clawback_days" = set_commission_plan_clawback.clawback_days, "updated_at" = now()
    where x."id" = v_plan."id";
  perform "better_supabase"."commission_plan_version"(v_plan."id", true);
  select * into v_plan from "better_supabase"."commission_plans" x where x."id" = v_plan."id";
  return jsonb_build_object('id', v_plan."id", 'version', v_plan."version", 'clawbackDays', v_plan."clawback_days");
end;
$$;
revoke execute on function "better_supabase"."set_commission_plan_clawback"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."set_commission_plan_clawback"(uuid, integer) to authenticated, service_role;

-- The versions of a plan, newest first.
create or replace function "better_supabase"."list_commission_plan_versions"(plan_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."commission_plans" x where x."id" = list_commission_plan_versions.plan_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('version', y."version", 'name', y."name", 'kind', y."kind", 'rateBps', y."rate_bps", 'tiers', y."tiers", 'clawbackDays', y."clawback_days", 'createdAt', y."created_at") order by y."version" desc)
    from "better_supabase"."commission_plan_versions" y where y."plan_id" = list_commission_plan_versions.plan_id), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_commission_plan_versions"(uuid) from public, anon;
grant execute on function "better_supabase"."list_commission_plan_versions"(uuid) to authenticated, service_role;

-- Creates a payout plan, or changes the one with plan_id: hold_days is how
-- many days after a sale its commission can go on a statement. Needs
-- commissions.manage.
create or replace function "better_supabase"."upsert_commission_payout_plan"(tenant uuid, name text, hold_days integer, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_payout_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_payout_plan.name), '') is null or length(trim(upsert_commission_payout_plan.name)) > 200
    or upsert_commission_payout_plan.hold_days is null or upsert_commission_payout_plan.hold_days not between 0 and 3650 then
    raise exception 'a payout plan needs a name and hold_days from 0 to 3650' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_payout_plan.plan_id is null then
    insert into "better_supabase"."commission_payout_plans" ("tenant_id", "name", "hold_days", "archived_at")
    values (upsert_commission_payout_plan.tenant, trim(upsert_commission_payout_plan.name), upsert_commission_payout_plan.hold_days, case when upsert_commission_payout_plan.archived then now() end)
    returning * into v_row;
  else
    update "better_supabase"."commission_payout_plans" x set "name" = trim(upsert_commission_payout_plan.name), "hold_days" = upsert_commission_payout_plan.hold_days,
      "archived_at" = case when upsert_commission_payout_plan.archived then coalesce(x."archived_at", now()) end, "updated_at" = now()
    where x."id" = upsert_commission_payout_plan.plan_id and x."tenant_id" = upsert_commission_payout_plan.tenant
    returning * into v_row;
    if not found then
      raise exception 'no such payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'holdDays', v_row."hold_days", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a payout plan from starts_on until ends_on. Needs
-- commissions.manage.
create or replace function "better_supabase"."assign_commission_payout_plan"(tenant uuid, plan_id uuid, seller_id uuid, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_payout_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_payout_plan.seller_id is null
    or (assign_commission_payout_plan.ends_on is not null and assign_commission_payout_plan.ends_on < coalesce(assign_commission_payout_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."commission_payout_plans" x
    where x."id" = assign_commission_payout_plan.plan_id and x."tenant_id" = assign_commission_payout_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."commission_payout_assignments" ("tenant_id", "plan_id", "seller_id", "starts_on", "ends_on")
  values (assign_commission_payout_plan.tenant, assign_commission_payout_plan.plan_id, assign_commission_payout_plan.seller_id,
    coalesce(assign_commission_payout_plan.starts_on, current_date), assign_commission_payout_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on");
end;
$$;
revoke execute on function "better_supabase"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) from public, anon;
grant execute on function "better_supabase"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) to authenticated, service_role;

-- The hold in days a seller's payout plan gives a sale on a date; 0 without one.
create or replace function "better_supabase"."commission_payout_hold"(tenant uuid, seller_id uuid, on_date date)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select y."hold_days" from "better_supabase"."commission_payout_assignments" x
    join "better_supabase"."commission_payout_plans" y on y."id" = x."plan_id" and y."archived_at" is null
    where x."tenant_id" = commission_payout_hold.tenant and x."seller_id" = commission_payout_hold.seller_id
      and x."starts_on" <= commission_payout_hold.on_date and (x."ends_on" is null or x."ends_on" >= commission_payout_hold.on_date)
    order by x."starts_on" desc, x."created_at" desc
    limit 1
  ), 0)
$$;
revoke execute on function "better_supabase"."commission_payout_hold"(uuid, uuid, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_payout_hold"(uuid, uuid, date) to service_role;

-- Takes back the commissions earned on a record that was cancelled inside the
-- clawback term of the plan version that priced them: cancelled_on (default
-- today) is at most clawback_days after the sale. A commission that is not on
-- a finalized or paid statement is reversed. One that is on one is reversed on
-- the ledger and its amount comes off the seller's next statement. Calling it
-- again changes nothing. Returns the clawbacks. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."clawback_commissions"(tenant uuid, source_type text, source_id text, cancelled_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_claw "better_supabase"."commission_clawbacks";
  v_on date := coalesce(clawback_commissions.cancelled_on, current_date);
  v_days integer;
  v_status text;
  v_tx uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (clawback_commissions.tenant is not null and coalesce(better_supabase.can('tenant', clawback_commissions.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to claw back commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  for v_entry in
    select * from "better_supabase"."commissions" x
    where x."tenant_id" = clawback_commissions.tenant and x."source_type" = clawback_commissions.source_type
      and x."source_id" = clawback_commissions.source_id and x."status" = 'accrued'
    order by x."created_at", x."id"
    for update
  loop
    select coalesce(y."clawback_days", null) into v_days from "better_supabase"."commission_plan_versions" y
      where y."plan_id" = v_entry."plan_id" and y."version" = coalesce(v_entry."plan_version", 1);
    if not found then
      select x."clawback_days" into v_days from "better_supabase"."commission_plans" x where x."id" = v_entry."plan_id";
    end if;
    continue when v_days is null or v_on > v_entry."occurred_on" + v_days;
    v_status := null;
    if v_entry."statement_id" is not null then
      select y."status" into v_status from "better_supabase"."commission_statements" y where y."id" = v_entry."statement_id";
    end if;
    if v_status is null or v_status = 'open' then
      perform "better_supabase"."reverse_commission"(v_entry."id", coalesce(clawback_commissions.reason, 'Clawback after a cancellation'));
      insert into "better_supabase"."commission_clawbacks" ("tenant_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status")
      values (v_entry."tenant_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'reversed')
      returning * into v_claw;
    else
      v_tx := "better_supabase"."ledger_post"(v_entry."tenant_id", 'commission.clawback',
        (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
          from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
        'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(clawback_commissions.reason), ''),
        'commission-clawback:' || v_entry."id"::text, null,
        jsonb_build_object('clawback', true, 'reason', nullif(trim(clawback_commissions.reason), '')),
        v_entry."ledger_transaction_id");
      insert into "better_supabase"."commission_clawbacks" ("tenant_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status", "ledger_transaction_id")
      values (v_entry."tenant_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'netted', v_tx)
      returning * into v_claw;
    end if;
    null;
    v_out := v_out || jsonb_build_object('id', v_claw."id", 'organizationId', v_claw."tenant_id", 'commissionId', v_claw."commission_id", 'sellerId', v_claw."seller_id", 'amount', v_claw."amount"::text, 'currency', v_claw."currency", 'cancelledOn', v_claw."cancelled_on", 'reason', v_claw."reason", 'status', v_claw."status", 'statementId', v_claw."statement_id", 'createdAt', v_claw."created_at");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."clawback_commissions"(uuid, text, text, date, text) from public, anon;
grant execute on function "better_supabase"."clawback_commissions"(uuid, text, text, date, text) to authenticated, service_role;

-- The clawbacks of an organization, newest first; a seller sees their own.
create or replace function "better_supabase"."list_commission_clawbacks"(tenant uuid, seller_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_clawbacks.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_clawbacks.tenant, 'commissions.read'), false)));
begin
  if not v_all and (list_commission_clawbacks.seller_id is distinct from auth.uid()) then
    raise exception 'not allowed to read commission clawbacks' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', z."id", 'organizationId', z."tenant_id", 'commissionId', z."commission_id", 'sellerId', z."seller_id", 'amount', z."amount"::text, 'currency', z."currency", 'cancelledOn', z."cancelled_on", 'reason', z."reason", 'status', z."status", 'statementId', z."statement_id", 'createdAt', z."created_at") order by z."created_at" desc, z."id") from "better_supabase"."commission_clawbacks" z
    where z."tenant_id" = list_commission_clawbacks.tenant
      and (list_commission_clawbacks.seller_id is null or z."seller_id" = list_commission_clawbacks.seller_id)
      and (v_all or z."seller_id" = auth.uid())), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_commission_clawbacks"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_commission_clawbacks"(uuid, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."commission_plans" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_plans" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_plans" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_plans" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_plan_versions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_plan_versions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_plan_versions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_plan_versions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_payout_plans" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_payout_plans" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_payout_plans" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_payout_plans" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_payout_assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_payout_assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_payout_assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_payout_assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_clawbacks" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_clawbacks" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_clawbacks" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_clawbacks" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commissions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commissions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commissions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commissions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."commission_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."commission_payout_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block-data commissions
-- @bsb-hash sha256:817e70daac986addaf1de50e6c6a05c808ddf586ef2f8008e6c6dc9ddf58053e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('commissions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block commissions@1 managed
-- @bsb-hash sha256:7c7cc5ade1b24361d8977e19f3db7a0f976e7bb16c02278be2034805d37b342d
-- Commission plans (flat or marginal tiers) assigned to sellers, commissions accrued on the ledger from paid records, statements per period with a payout, and the lines payroll adds.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Commission plans (flat rate or marginal tiers), their assignments to sellers,
-- the commissions accrued from paid records and the statements that collect
-- a seller's commissions per period. Amounts are bigint minor units.
create table "better_supabase"."commission_plans" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_commission_plans_name_check check (length("name") >= 1 and length("name") <= 200),
  "kind" text not null constraint bsb_commission_plans_kind_check check ("kind" in ('flat', 'tiered')),
  -- A flat plan's rate in basis points (100 is 1%).
  "rate_bps" integer constraint bsb_commission_plans_rate_bps_check check ("rate_bps" >= 0 and "rate_bps" <= 10000),
  -- A tiered plan's marginal tiers: [{ "upTo": 100000, "bps": 500 }, { "upTo": null, "bps": 800 }].
  "tiers" jsonb constraint bsb_commission_plans_tiers_check check ("tiers" is null or jsonb_typeof("tiers") = 'array'),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_commission_plans_check check (("kind" = 'flat' and "rate_bps" is not null and "tiers" is null)
    or ("kind" = 'tiered' and "rate_bps" is null and "tiers" is not null))
);
create index "commission_plans_tenant_idx" on "better_supabase"."commission_plans" ("tenant_id", "created_at" desc, "id" desc);
alter table "better_supabase"."commission_plans" enable row level security;
revoke all on "better_supabase"."commission_plans" from public, anon, authenticated;
grant select on "better_supabase"."commission_plans" to authenticated;
grant all on "better_supabase"."commission_plans" to service_role;
create policy bsb_commission_plans_read on "better_supabase"."commission_plans"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

create table "better_supabase"."commission_assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  -- A plan for one record, such as a customer, over the seller's own plan.
  "subject_type" text,
  "subject_id" text,
  "starts_on" date not null default current_date,
  "ends_on" date,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_assignments_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_commission_assignments_check1 check ("ends_on" is null or "ends_on" >= "starts_on"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_assignments_plan_idx" on "better_supabase"."commission_assignments" ("tenant_id", "plan_id");
create index "commission_assignments_plan_lookup_idx" on "better_supabase"."commission_assignments" ("plan_id");
create index "commission_assignments_seller_idx" on "better_supabase"."commission_assignments" ("tenant_id", "seller_id", "starts_on" desc);
alter table "better_supabase"."commission_assignments" enable row level security;
revoke all on "better_supabase"."commission_assignments" from public, anon, authenticated;
grant select on "better_supabase"."commission_assignments" to authenticated;
grant all on "better_supabase"."commission_assignments" to service_role;
create policy bsb_commission_assignments_read on "better_supabase"."commission_assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

create table "better_supabase"."commission_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "seller_id" uuid not null,
  "currency" text not null constraint bsb_commission_statements_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "starts_on" date not null,
  "ends_on" date not null,
  "status" text not null default 'open' constraint bsb_commission_statements_status_check check ("status" in ('open', 'finalized', 'paid')),
  "total" bigint not null default 0,
  -- The ledger transaction that paid the statement out.
  "ledger_transaction_id" uuid,
  "finalized_at" timestamptz,
  "paid_at" timestamptz,
  "paid_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_statements_check check ("ends_on" >= "starts_on"),
  unique ("tenant_id", "id"),
  unique ("tenant_id", "seller_id", "currency", "starts_on")
);
create index "commission_statements_range_idx" on "better_supabase"."commission_statements" ("tenant_id", "ends_on", "status");
alter table "better_supabase"."commission_statements" enable row level security;
revoke all on "better_supabase"."commission_statements" from public, anon, authenticated;
grant select on "better_supabase"."commission_statements" to authenticated;
grant all on "better_supabase"."commission_statements" to service_role;
create policy bsb_commission_statements_read on "better_supabase"."commission_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

create table "better_supabase"."commissions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  -- The record the commission was earned on, such as invoices and its id.
  "source_type" text not null constraint bsb_commissions_source_type_check check (length("source_type") >= 1 and length("source_type") <= 100),
  "source_id" text not null constraint bsb_commissions_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200),
  -- What the percentage was taken of, and what it came to, in minor units.
  "basis" bigint not null constraint bsb_commissions_basis_check check ("basis" > 0),
  "amount" bigint not null constraint bsb_commissions_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_commissions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "occurred_on" date not null,
  "status" text not null default 'accrued' constraint bsb_commissions_status_check check ("status" in ('accrued', 'reversed')),
  "statement_id" uuid,
  "ledger_transaction_id" uuid,
  "reversed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "source_type", "source_id", "seller_id"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_plans" ("tenant_id", "id") on delete no action,
  foreign key ("tenant_id", "statement_id") references "better_supabase"."commission_statements" ("tenant_id", "id") on delete no action
);
create index "commissions_seller_idx" on "better_supabase"."commissions" ("tenant_id", "seller_id", "currency", "occurred_on");
create index "commissions_statement_idx" on "better_supabase"."commissions" ("tenant_id", "statement_id");
create index "commissions_statement_lookup_idx" on "better_supabase"."commissions" ("statement_id", "status") where "statement_id" is not null;
create index "commissions_plan_idx" on "better_supabase"."commissions" ("tenant_id", "plan_id");
alter table "better_supabase"."commissions" enable row level security;
revoke all on "better_supabase"."commissions" from public, anon, authenticated;
grant select on "better_supabase"."commissions" to authenticated;
grant all on "better_supabase"."commissions" to service_role;
create policy bsb_commissions_read on "better_supabase"."commissions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- Versioned plans: every change of a plan keeps the version it replaced.
-- clawback_days is how long after the sale a cancellation takes the
-- commission back. payable_on is when a commission can go on a statement:
-- the sale's date plus the seller's payout plan hold. plan_version is the
-- plan version that priced a commission.
alter table "better_supabase"."commission_plans" add column "clawback_days" integer constraint bsb_commission_plans_clawback_days_check check ("clawback_days" is null or "clawback_days" >= 1 and "clawback_days" <= 3650);
alter table "better_supabase"."commission_plans" add column "version" integer not null default 1;
alter table "better_supabase"."commissions" add column "payable_on" date;
alter table "better_supabase"."commissions" add column "plan_version" integer;

create table "better_supabase"."commission_plan_versions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "version" integer not null constraint bsb_commission_plan_versions_version_check check ("version" > 0),
  "name" text not null,
  "kind" text not null,
  "rate_bps" integer,
  "tiers" jsonb,
  "clawback_days" integer,
  "created_at" timestamptz not null default now(),
  unique ("plan_id", "version"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_plan_versions_tenant_idx" on "better_supabase"."commission_plan_versions" ("tenant_id", "plan_id");
alter table "better_supabase"."commission_plan_versions" enable row level security;
revoke all on "better_supabase"."commission_plan_versions" from public, anon, authenticated;
grant select on "better_supabase"."commission_plan_versions" to authenticated;
grant all on "better_supabase"."commission_plan_versions" to service_role;
create policy bsb_commission_plan_versions_read on "better_supabase"."commission_plan_versions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

-- Payout plans say when an earned commission can be paid out: hold_days after
-- the sale. They are assigned to sellers apart from the plans that earn.
create table "better_supabase"."commission_payout_plans" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_commission_payout_plans_name_check check (length("name") >= 1 and length("name") <= 200),
  "hold_days" integer not null constraint bsb_commission_payout_plans_hold_days_check check ("hold_days" >= 0 and "hold_days" <= 3650),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "commission_payout_plans_tenant_idx" on "better_supabase"."commission_payout_plans" ("tenant_id", "created_at" desc);
alter table "better_supabase"."commission_payout_plans" enable row level security;
revoke all on "better_supabase"."commission_payout_plans" from public, anon, authenticated;
grant select on "better_supabase"."commission_payout_plans" to authenticated;
grant all on "better_supabase"."commission_payout_plans" to service_role;
create policy bsb_commission_payout_plans_read on "better_supabase"."commission_payout_plans"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

create table "better_supabase"."commission_payout_assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  "starts_on" date not null default current_date,
  "ends_on" date,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_payout_assignments_check check ("ends_on" is null or "ends_on" >= "starts_on"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_payout_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_payout_assignments_seller_idx" on "better_supabase"."commission_payout_assignments" ("tenant_id", "seller_id", "starts_on" desc);
create index "commission_payout_assignments_plan_idx" on "better_supabase"."commission_payout_assignments" ("tenant_id", "plan_id");
alter table "better_supabase"."commission_payout_assignments" enable row level security;
revoke all on "better_supabase"."commission_payout_assignments" from public, anon, authenticated;
grant select on "better_supabase"."commission_payout_assignments" to authenticated;
grant all on "better_supabase"."commission_payout_assignments" to service_role;
create policy bsb_commission_payout_assignments_read on "better_supabase"."commission_payout_assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission taken back after the sale was cancelled inside the plan's
-- clawback term. reversed: the commission was still open and is reversed.
-- netted: it was already on a finalized or paid statement, so the amount comes
-- off the seller's next statement. applied: that statement took it.
create table "better_supabase"."commission_clawbacks" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "commission_id" uuid not null unique references "better_supabase"."commissions" ("id") on delete no action,
  "seller_id" uuid not null,
  "amount" bigint not null constraint bsb_commission_clawbacks_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_commission_clawbacks_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "cancelled_on" date not null,
  "reason" text constraint bsb_commission_clawbacks_reason_check check ("reason" is null or length("reason") <= 500),
  "status" text not null constraint bsb_commission_clawbacks_status_check check ("status" in ('reversed', 'netted', 'applied')),
  "statement_id" uuid,
  "ledger_transaction_id" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "statement_id") references "better_supabase"."commission_statements" ("tenant_id", "id") on delete no action
);
create index "commission_clawbacks_seller_idx" on "better_supabase"."commission_clawbacks" ("tenant_id", "seller_id", "currency", "status");
create index "commission_clawbacks_statement_idx" on "better_supabase"."commission_clawbacks" ("tenant_id", "statement_id");
alter table "better_supabase"."commission_clawbacks" enable row level security;
revoke all on "better_supabase"."commission_clawbacks" from public, anon, authenticated;
grant select on "better_supabase"."commission_clawbacks" to authenticated;
grant all on "better_supabase"."commission_clawbacks" to service_role;
create policy bsb_commission_clawbacks_read on "better_supabase"."commission_clawbacks"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission as a bigint of minor units. A flat plan takes rate_bps of the
-- basis. A tiered plan takes each tier's bps of the part of the seller's
-- cumulative basis inside the tier, so prior is what the seller sold earlier
-- in the same month. The tiers are marginal and the last one has no upTo.
create or replace function "better_supabase"."commission_amount"(kind text, rate_bps integer, tiers jsonb, prior bigint, basis bigint)
returns bigint
language plpgsql
immutable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tier jsonb;
  v_lower numeric := 0;
  v_upper numeric;
  v_before numeric := 0;
  v_after numeric := 0;
begin
  if commission_amount.kind = 'flat' then
    return round(commission_amount.basis * commission_amount.rate_bps / 10000.0)::bigint;
  end if;
  for v_tier in
    select t.value from jsonb_array_elements(commission_amount.tiers) with ordinality as t(value, n) order by t.n
  loop
    v_upper := (v_tier ->> 'upTo')::numeric;
    v_before := v_before + greatest(0, least(coalesce(v_upper, commission_amount.prior), commission_amount.prior) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    v_after := v_after + greatest(0, least(coalesce(v_upper, commission_amount.prior + commission_amount.basis), commission_amount.prior + commission_amount.basis) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    exit when v_upper is null;
    v_lower := v_upper;
  end loop;
  return round(v_after)::bigint - round(v_before)::bigint;
end;
$$;
revoke execute on function "better_supabase"."commission_amount"(text, integer, jsonb, bigint, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_amount"(text, integer, jsonb, bigint, bigint) to service_role;

-- Whether tiers is a list of { upTo, bps } with rising upTo values and one
-- last tier without upTo.
create or replace function "better_supabase"."commission_tiers_valid"(tiers jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_tier jsonb;
  v_last numeric := 0;
  v_count integer;
  v_n integer := 0;
begin
  if jsonb_typeof(commission_tiers_valid.tiers) is distinct from 'array' then
    return false;
  end if;
  v_count := jsonb_array_length(commission_tiers_valid.tiers);
  if v_count = 0 or v_count > 50 then
    return false;
  end if;
  for v_tier in select t.value from jsonb_array_elements(commission_tiers_valid.tiers) with ordinality as t(value, n) order by t.n loop
    v_n := v_n + 1;
    if jsonb_typeof(v_tier) is distinct from 'object'
      or coalesce(v_tier ->> 'bps', '') !~ '^[0-9]{1,5}$' or (v_tier ->> 'bps')::integer > 10000 then
      return false;
    end if;
    if v_tier ->> 'upTo' is null then
      return v_n = v_count;
    end if;
    if v_tier ->> 'upTo' !~ '^[0-9]{1,18}$' or (v_tier ->> 'upTo')::numeric <= v_last then
      return false;
    end if;
    v_last := (v_tier ->> 'upTo')::numeric;
  end loop;
  return false;
end;
$$;
revoke execute on function "better_supabase"."commission_tiers_valid"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_tiers_valid"(jsonb) to service_role;

-- Creates a plan, or changes the one with plan_id. A flat plan sets rate_bps, a
-- tiered plan sets tiers. archived hides a plan from new assignments. Needs
-- commissions.manage.
create or replace function "better_supabase"."upsert_commission_plan"(tenant uuid, name text, kind text, rate_bps integer default null, tiers jsonb default null, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."commission_plans";
  v_created boolean := upsert_commission_plan.plan_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_plan.name), '') is null or length(trim(upsert_commission_plan.name)) > 200 then
    raise exception 'a plan needs a name of at most 200 characters' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_plan.kind = 'flat' then
    if upsert_commission_plan.rate_bps is null or upsert_commission_plan.rate_bps not between 0 and 10000 or upsert_commission_plan.tiers is not null then
      raise exception 'a flat plan takes rate_bps from 0 to 10000 and no tiers' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  elsif upsert_commission_plan.kind = 'tiered' then
    if upsert_commission_plan.rate_bps is not null or not "better_supabase"."commission_tiers_valid"(upsert_commission_plan.tiers) then
      raise exception 'a tiered plan takes rising { upTo, bps } tiers with a last tier that has no upTo' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  else
    raise exception 'a plan is flat or tiered' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_created then
    insert into "better_supabase"."commission_plans" ("tenant_id", "name", "kind", "rate_bps", "tiers", "archived_at")
    values (upsert_commission_plan.tenant, trim(upsert_commission_plan.name), upsert_commission_plan.kind, upsert_commission_plan.rate_bps, upsert_commission_plan.tiers,
      case when upsert_commission_plan.archived then now() end)
    returning * into v_plan;
    perform "better_supabase"."commission_plan_version"(v_plan."id", false);
    perform "better_supabase".emit_event('commission_plan.created', jsonb_build_object('organizationId', v_plan."tenant_id", 'id', v_plan."id", 'name', v_plan."name", 'kind', v_plan."kind"), 'commission-plans/' || v_plan."id"::text, (v_plan."tenant_id")::text, null, 'better-supabase/commissions');
  perform better_supabase.audit_event(
    event_type => 'commission_plan.created',
    category => 'billing',
    target_type => 'commission_plan',
    record_id => v_plan."id"::text,
    target_label => v_plan."name",
    summary => 'created a commission plan',
    tenant => (v_plan."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_plan."tenant_id", 'id', v_plan."id", 'name', v_plan."name", 'kind', v_plan."kind")
  );
  else
    update "better_supabase"."commission_plans" x set "name" = trim(upsert_commission_plan.name), "kind" = upsert_commission_plan.kind,
      "rate_bps" = upsert_commission_plan.rate_bps, "tiers" = upsert_commission_plan.tiers,
      "archived_at" = case when upsert_commission_plan.archived then coalesce(x."archived_at", now()) end,
      "updated_at" = now()
    where x."id" = upsert_commission_plan.plan_id and x."tenant_id" = upsert_commission_plan.tenant
    returning * into v_plan;
    if not found then
      raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
    perform "better_supabase"."commission_plan_version"(v_plan."id", true);
    select * into v_plan from "better_supabase"."commission_plans" x where x."id" = v_plan."id";
    perform "better_supabase".emit_event('commission_plan.updated', jsonb_build_object('organizationId', v_plan."tenant_id", 'id', v_plan."id", 'name', v_plan."name", 'kind', v_plan."kind"), 'commission-plans/' || v_plan."id"::text, (v_plan."tenant_id")::text, null, 'better-supabase/commissions');
  perform better_supabase.audit_event(
    event_type => 'commission_plan.updated',
    category => 'billing',
    target_type => 'commission_plan',
    record_id => v_plan."id"::text,
    target_label => v_plan."name",
    summary => 'updated a commission plan',
    tenant => (v_plan."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_plan."tenant_id", 'id', v_plan."id", 'name', v_plan."name", 'kind', v_plan."kind")
  );
  end if;
  return jsonb_build_object('id', v_plan."id", 'organizationId', v_plan."tenant_id", 'name', v_plan."name", 'kind', v_plan."kind", 'rateBps', v_plan."rate_bps", 'tiers', v_plan."tiers", 'archivedAt', v_plan."archived_at", 'createdAt', v_plan."created_at", 'updatedAt', v_plan."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a plan from starts_on until ends_on. With a subject the
-- plan applies to sales on that record only, and wins over the seller's own
-- plan. Needs commissions.manage.
create or replace function "better_supabase"."assign_commission_plan"(tenant uuid, plan_id uuid, seller_id uuid, subject_type text default null, subject_id text default null, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_plan.seller_id is null or (assign_commission_plan.subject_type is null) <> (assign_commission_plan.subject_id is null)
    or (assign_commission_plan.ends_on is not null and assign_commission_plan.ends_on < coalesce(assign_commission_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller, a subject with both parts and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."commission_plans" x
    where x."id" = assign_commission_plan.plan_id and x."tenant_id" = assign_commission_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."commission_assignments" ("tenant_id", "plan_id", "seller_id", "subject_type", "subject_id", "starts_on", "ends_on")
  values (assign_commission_plan.tenant, assign_commission_plan.plan_id, assign_commission_plan.seller_id, assign_commission_plan.subject_type,
    assign_commission_plan.subject_id, coalesce(assign_commission_plan.starts_on, current_date), assign_commission_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) from public, anon;
grant execute on function "better_supabase"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) to authenticated, service_role;

-- Ends an assignment today. Needs commissions.manage.
create or replace function "better_supabase"."end_commission_assignment"(assignment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."commission_assignments" x where x."id" = end_commission_assignment.assignment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such assignment' using errcode = 'P0002', hint = 'COMMISSION_ASSIGNMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  update "better_supabase"."commission_assignments" x set "ends_on" = greatest(current_date, x."starts_on")
  where x."id" = v_row."id" and (x."ends_on" is null or x."ends_on" > current_date)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."end_commission_assignment"(uuid) from public, anon;
grant execute on function "better_supabase"."end_commission_assignment"(uuid) to authenticated, service_role;

-- The plan that applies to a seller on a date: the one assigned for the
-- subject, else the seller's own. Null when the seller has none.
create or replace function "better_supabase"."commission_plan_for"(tenant uuid, seller_id uuid, subject_type text, subject_id text, on_date date)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."plan_id" from "better_supabase"."commission_assignments" x
  join "better_supabase"."commission_plans" y on y."id" = x."plan_id" and y."archived_at" is null
  where x."tenant_id" = commission_plan_for.tenant and x."seller_id" = commission_plan_for.seller_id
    and x."starts_on" <= commission_plan_for.on_date and (x."ends_on" is null or x."ends_on" >= commission_plan_for.on_date)
    and (x."subject_type" is null or (x."subject_type" = commission_plan_for.subject_type and x."subject_id" = commission_plan_for.subject_id))
  order by (x."subject_type" is not null) desc, x."starts_on" desc, x."created_at" desc
  limit 1
$$;
revoke execute on function "better_supabase"."commission_plan_for"(uuid, uuid, text, text, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_plan_for"(uuid, uuid, text, text, date) to service_role;

-- Accrues a commission without checking the caller: the invoice trigger and
-- accrue_commission call it. It returns the earlier commission of the same
-- seller on the same record, or null when the seller has no plan or the
-- commission rounds to nothing. The ledger moves the amount from the
-- commission expense account to the seller's payable account.
create or replace function "better_supabase"."commission_accrue"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_plan "better_supabase"."commission_plans";
  v_on date := coalesce(commission_accrue.occurred_on, current_date);
  v_currency text := upper(commission_accrue.currency);
  v_prior bigint;
  v_amount bigint;
  v_tx uuid;
  v_kind text;
  v_rate integer;
  v_tiers jsonb;
  v_version integer;
begin
  if commission_accrue.seller_id is null or nullif(trim(commission_accrue.source_type), '') is null
    or nullif(trim(commission_accrue.source_id), '') is null or coalesce(commission_accrue.basis, 0) <= 0
    or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a commission needs a seller, a source, a positive basis and a currency code' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(commission_accrue.tenant::text || commission_accrue.seller_id::text, 0));
  select * into v_entry from "better_supabase"."commissions" x
  where x."tenant_id" = commission_accrue.tenant and x."source_type" = commission_accrue.source_type
    and x."source_id" = commission_accrue.source_id and x."seller_id" = commission_accrue.seller_id;
  if found then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  select y.* into v_plan from "better_supabase"."commission_plans" y
  where y."id" = "better_supabase"."commission_plan_for"(commission_accrue.tenant, commission_accrue.seller_id, commission_accrue.subject_type, commission_accrue.subject_id, v_on);
  if not found then
    return null;
  end if;
  select coalesce(sum(x."basis"), 0) into v_prior from "better_supabase"."commissions" x
  where x."tenant_id" = commission_accrue.tenant and x."seller_id" = commission_accrue.seller_id
    and x."plan_id" = v_plan."id" and x."currency" = v_currency and x."status" = 'accrued'
    and date_trunc('month', x."occurred_on"::timestamp) = date_trunc('month', v_on::timestamp);
  -- The plan version in force on the sale's date prices it; a sale dated
  -- before the first version takes the first.
  select y."version", y."kind", y."rate_bps", y."tiers"
    into v_version, v_kind, v_rate, v_tiers
    from "better_supabase"."commission_plan_versions" y
    where y."plan_id" = v_plan."id" and y."created_at"::date <= v_on
    order by y."version" desc limit 1;
  if v_version is null then
    select y."version", y."kind", y."rate_bps", y."tiers"
      into v_version, v_kind, v_rate, v_tiers
      from "better_supabase"."commission_plan_versions" y
      where y."plan_id" = v_plan."id"
      order by y."version" limit 1;
  end if;
  if v_version is null then
    v_version := v_plan."version";
    v_kind := v_plan."kind";
    v_rate := v_plan."rate_bps";
    v_tiers := v_plan."tiers";
  end if;
  v_amount := "better_supabase"."commission_amount"(v_kind, v_rate, v_tiers, v_prior, commission_accrue.basis);
  if v_amount <= 0 then
    return null;
  end if;
  v_tx := "better_supabase"."ledger_post"(commission_accrue.tenant, 'commission.accrual',
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'expense', 'commissions:expense:' || v_currency::text, 'Commissions', v_currency::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', (-v_amount)::text),
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'payable', 'commissions:payable:' || commission_accrue.seller_id::text || ':' || v_currency::text, 'Commissions payable', v_currency::text, 0::smallint, null, null, commission_accrue.seller_id, true, 'commissions.read', 'commissions', null), 'amount', v_amount::text)),
    'commissions', commission_accrue.source_type || '/' || commission_accrue.source_id, null,
    'commission:' || commission_accrue.source_type || ':' || commission_accrue.source_id || ':' || commission_accrue.seller_id::text,
    v_on::timestamptz,
    jsonb_build_object('sellerId', commission_accrue.seller_id, 'planId', v_plan."id"));
  insert into "better_supabase"."commissions" ("tenant_id", "plan_id", "seller_id", "source_type", "source_id", "basis", "amount", "currency", "occurred_on", "ledger_transaction_id", "plan_version", "payable_on")
  values (commission_accrue.tenant, v_plan."id", commission_accrue.seller_id, commission_accrue.source_type, commission_accrue.source_id,
    commission_accrue.basis, v_amount, v_currency, v_on, v_tx, v_version, v_on + "better_supabase"."commission_payout_hold"(commission_accrue.tenant, commission_accrue.seller_id, v_on))
  returning * into v_entry;
  perform "better_supabase".emit_event('commission.accrued', jsonb_build_object('organizationId', v_entry."tenant_id", 'id', v_entry."id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'amount', v_entry."amount"::text, 'currency', v_entry."currency"), 'commissions/' || v_entry."id"::text, (v_entry."tenant_id")::text, null, 'better-supabase/commissions');
  perform better_supabase.audit_event(
    event_type => 'commission.accrued',
    category => 'billing',
    target_type => 'commission',
    record_id => v_entry."id"::text,
    summary => 'accrued a commission',
    tenant => (v_entry."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_entry."tenant_id", 'id', v_entry."id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'amount', v_entry."amount"::text, 'currency', v_entry."currency")
  );
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "better_supabase"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) to service_role;

-- Accrues a commission for a seller on a record the app sold, such as an order
-- or a payment the invoice trigger does not see. basis is the amount in minor
-- units the plan takes its percentage of. Calling it again for the same seller
-- and record returns the first commission. Needs commissions.write.
create or replace function "better_supabase"."accrue_commission"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (accrue_commission.tenant is not null and coalesce(better_supabase.can('tenant', accrue_commission.tenant, 'commissions.write'), false))) then
    raise exception 'not allowed to accrue commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "better_supabase"."commission_accrue"(accrue_commission.tenant, accrue_commission.seller_id, accrue_commission.source_type, accrue_commission.source_id,
    accrue_commission.basis, accrue_commission.currency, accrue_commission.occurred_on, accrue_commission.subject_type, accrue_commission.subject_id);
end;
$$;
revoke execute on function "better_supabase"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon;
grant execute on function "better_supabase"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) to authenticated, service_role;

-- Reverses an accrued commission, for example after a refund. The ledger gets
-- the opposite transaction. A commission on a finalized or paid statement
-- can't be reversed. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."reverse_commission"(commission_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_entry from "better_supabase"."commissions" x where x."id" = reverse_commission.commission_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_entry."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission' using errcode = 'P0002', hint = 'COMMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_entry."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to reverse commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_entry."status" = 'reversed' then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  if v_entry."statement_id" is not null then
    select y."status" into v_status from "better_supabase"."commission_statements" y where y."id" = v_entry."statement_id";
    if v_status <> 'open' then
      raise exception 'the commission is on a statement that is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
    end if;
  end if;
  perform "better_supabase"."ledger_post"(v_entry."tenant_id", 'commission.reversal',
    (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
      from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
    'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(reverse_commission.reason), ''),
    'commission-reversal:' || v_entry."id"::text, null,
    jsonb_build_object('reversal', true, 'reason', nullif(trim(reverse_commission.reason), '')),
    v_entry."ledger_transaction_id");
  update "better_supabase"."commissions" x set "status" = 'reversed', "reversed_at" = now()
  where x."id" = v_entry."id" returning * into v_entry;
  if v_entry."statement_id" is not null then
    update "better_supabase"."commission_statements" y set "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = y."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = y."id" and z."status" = 'applied'), 0))
    where y."id" = v_entry."statement_id";
  end if;
  perform "better_supabase".emit_event('commission.reversed', jsonb_build_object('organizationId', v_entry."tenant_id", 'id', v_entry."id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'amount', v_entry."amount"::text, 'currency', v_entry."currency"), 'commissions/' || v_entry."id"::text, (v_entry."tenant_id")::text, null, 'better-supabase/commissions');
  perform better_supabase.audit_event(
    event_type => 'commission.reversed',
    category => 'billing',
    target_type => 'commission',
    record_id => v_entry."id"::text,
    summary => 'reversed a commission',
    tenant => (v_entry."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_entry."tenant_id", 'id', v_entry."id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'amount', v_entry."amount"::text, 'currency', v_entry."currency")
  );
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_commission"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reverse_commission"(uuid, text) to authenticated, service_role;

-- Collects a seller's accrued commissions payable from starts_on to ends_on
-- (the sale's date, or with a payout plan its date plus the hold) that are on
-- no statement into the open statement of that range, takes the seller's
-- pending clawbacks off it, and updates its total. Without checking the caller: build_commission_statement
-- and the period close call it.
create or replace function "better_supabase"."commission_statement_build"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x
  where x."tenant_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."starts_on" = commission_statement_build.starts_on
  for update;
  if found and v_statement."status" <> 'open' then
    raise exception 'the statement of this range is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
  end if;
  if not found then
    insert into "better_supabase"."commission_statements" ("tenant_id", "seller_id", "currency", "starts_on", "ends_on")
    values (commission_statement_build.tenant, commission_statement_build.seller_id, commission_statement_build.currency,
      commission_statement_build.starts_on, commission_statement_build.ends_on)
    returning * into v_statement;
  end if;
  update "better_supabase"."commissions" x set "statement_id" = v_statement."id"
  where x."tenant_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."status" = 'accrued' and x."statement_id" is null
    and coalesce(x."payable_on", x."occurred_on") between commission_statement_build.starts_on and commission_statement_build.ends_on;
  update "better_supabase"."commission_clawbacks" z set "statement_id" = v_statement."id", "status" = 'applied'
  where z."tenant_id" = commission_statement_build.tenant and z."seller_id" = commission_statement_build.seller_id and z."currency" = commission_statement_build.currency and z."status" = 'netted' and z."statement_id" is null;
  update "better_supabase"."commission_statements" x set "ends_on" = commission_statement_build.ends_on, "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id";
  return v_statement."id";
end;
$$;
revoke execute on function "better_supabase"."commission_statement_build"(uuid, uuid, text, date, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_statement_build"(uuid, uuid, text, date, date) to service_role;

-- Builds the statement of one seller and currency for a date range. Calling
-- it again adds commissions accrued since, until the statement is finalized.
-- Needs commissions.manage.
create or replace function "better_supabase"."build_commission_statement"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_statement "better_supabase"."commission_statements";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (build_commission_statement.tenant is not null and coalesce(better_supabase.can('tenant', build_commission_statement.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to build commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if build_commission_statement.seller_id is null or upper(build_commission_statement.currency) !~ '^[A-Z]{3}$'
    or build_commission_statement.starts_on is null or build_commission_statement.ends_on is null
    or build_commission_statement.ends_on < build_commission_statement.starts_on then
    raise exception 'a statement needs a seller, a currency code and a range that ends on or after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  v_id := "better_supabase"."commission_statement_build"(build_commission_statement.tenant, build_commission_statement.seller_id,
    upper(build_commission_statement.currency), build_commission_statement.starts_on, build_commission_statement.ends_on);
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = v_id;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."build_commission_statement"(uuid, uuid, text, date, date) from public, anon;
grant execute on function "better_supabase"."build_commission_statement"(uuid, uuid, text, date, date) to authenticated, service_role;

-- Locks a statement: its commissions can't be reversed afterwards. Without
-- checking the caller; finalize_commission_statement and the period close
-- call it.
create or replace function "better_supabase"."commission_statement_finalize"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = commission_statement_finalize.statement_id for update;
  if not found then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if v_statement."status" <> 'open' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  update "better_supabase"."commission_statements" x set "status" = 'finalized', "finalized_at" = now(), "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id" returning * into v_statement;
  perform "better_supabase".emit_event('commission_statement.finalized', jsonb_build_object('organizationId', v_statement."tenant_id", 'id', v_statement."id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'total', v_statement."total"::text, 'status', v_statement."status"), 'commission-statements/' || v_statement."id"::text, (v_statement."tenant_id")::text, null, 'better-supabase/commissions');
  perform better_supabase.audit_event(
    event_type => 'commission_statement.finalized',
    category => 'billing',
    target_type => 'commission_statement',
    record_id => v_statement."id"::text,
    summary => 'finalized a commission statement',
    tenant => (v_statement."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_statement."tenant_id", 'id', v_statement."id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'total', v_statement."total"::text, 'status', v_statement."status")
  );
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."commission_statement_finalize"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_statement_finalize"(uuid) to service_role;

-- Finalizes an open statement. Finalizing a finalized or paid statement
-- returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."finalize_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."commission_statements" x where x."id" = finalize_commission_statement.statement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to finalize commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "better_supabase"."commission_statement_finalize"(finalize_commission_statement.statement_id);
end;
$$;
revoke execute on function "better_supabase"."finalize_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."finalize_commission_statement"(uuid) to authenticated, service_role;

-- Pays a finalized statement out: the ledger moves the total from the
-- seller's payable account to the commissions paid account. Paying a paid
-- statement returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."pay_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = pay_commission_statement.statement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to pay commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_statement."status" = 'paid' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  if v_statement."status" <> 'finalized' then
    raise exception 'finalize the statement before paying it' using errcode = '55000', hint = 'COMMISSION_STATEMENT_OPEN';
  end if;
  if v_statement."total" > 0 then
    v_tx := "better_supabase"."ledger_post"(v_statement."tenant_id", 'commission.payout',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."tenant_id", 'payable', 'commissions:payable:' || v_statement."seller_id"::text || ':' || v_statement."currency"::text, 'Commissions payable', v_statement."currency"::text, 0::smallint, null, null, v_statement."seller_id", true, 'commissions.read', 'commissions', null), 'amount', (-v_statement."total")::text),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."tenant_id", 'paid', 'commissions:paid:' || v_statement."currency"::text, 'Commissions paid', v_statement."currency"::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', v_statement."total"::text)),
      'commission-statements', v_statement."id"::text, null,
      'commission-statement:' || v_statement."id"::text, null,
      jsonb_build_object('sellerId', v_statement."seller_id"));
  end if;
  update "better_supabase"."commission_statements" x set "status" = 'paid', "paid_at" = now(), "paid_by" = auth.uid(), "ledger_transaction_id" = v_tx
  where x."id" = v_statement."id" returning * into v_statement;
  perform "better_supabase".emit_event('commission_statement.paid', jsonb_build_object('organizationId', v_statement."tenant_id", 'id', v_statement."id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'total', v_statement."total"::text, 'status', v_statement."status"), 'commission-statements/' || v_statement."id"::text, (v_statement."tenant_id")::text, null, 'better-supabase/commissions');
  perform better_supabase.audit_event(
    event_type => 'commission_statement.paid',
    category => 'billing',
    target_type => 'commission_statement',
    record_id => v_statement."id"::text,
    summary => 'paid a commission statement',
    tenant => (v_statement."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_statement."tenant_id", 'id', v_statement."id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'total', v_statement."total"::text, 'status', v_statement."status")
  );
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."pay_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."pay_commission_statement"(uuid) to authenticated, service_role;

-- A statement with its commissions. Needs commissions.read, or the seller's
-- own statement.
create or replace function "better_supabase"."get_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = get_commission_statement.statement_id;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.read'), false))) or v_statement."seller_id" = (select auth.uid())) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at") || jsonb_build_object('entries', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'planId', y."plan_id", 'sellerId', y."seller_id", 'sourceType', y."source_type", 'sourceId', y."source_id", 'basis', y."basis"::text, 'amount', y."amount"::text, 'currency', y."currency", 'occurredOn', y."occurred_on", 'status', y."status", 'statementId', y."statement_id", 'ledgerTransactionId', y."ledger_transaction_id", 'reversedAt', y."reversed_at", 'createdAt', y."created_at") order by y."occurred_on", y."created_at")
    from "better_supabase"."commissions" y where y."statement_id" = v_statement."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."get_commission_statement"(uuid) to authenticated, service_role;

-- An organization's statements, newest first. filters is { seller (a value or a
-- list), status (a value or a list), sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749). Needs commissions.read;
-- without it a member sees their own.
create or replace function "better_supabase"."list_commission_statements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_statements.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_statements.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('endsOn', 'createdAt', 'total') then
    raise exception 'sort is one of endsOn, createdAt, total' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" >= (v_after ->> 0)::numeric and ((x."total" > (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" <= (v_after ->> 0)::numeric and ((x."total" < (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commission_statements"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commission_statements"(uuid, jsonb) to authenticated, service_role;

-- An organization's accrued commissions, newest first. filters is { seller (a
-- value or a list), status (a value or a list), sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749). Needs
-- commissions.read; without it a member sees their own.
create or replace function "better_supabase"."list_commissions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commissions.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commissions.tenant is not null and coalesce(better_supabase.can('tenant', list_commissions.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('occurredOn', 'createdAt', 'amount') then
    raise exception 'sort is one of occurredOn, createdAt, amount' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" >= (v_after ->> 0)::numeric and ((x."amount" > (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" <= (v_after ->> 0)::numeric and ((x."amount" < (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commissions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commissions"(uuid, jsonb) to authenticated, service_role;

-- An organization's plans and the assignments of each, newest first. filters
-- is { archived, sort, direction, facet, count, limit, after, paged,
-- total, totalCap } (ADR 0749). Needs commissions.read.
create or replace function "better_supabase"."list_commission_plans"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_plans.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_plans.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_plans.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name') then
    raise exception 'sort is one of createdAt, name' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name" <= (v_after ->> 0)::text and ((x."name" < (v_after ->> 0)::text) or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commission_plans"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commission_plans"(uuid, jsonb) to authenticated, service_role;

-- What payroll adds for commissions: one line per seller and currency with
-- the total of the finalized and paid statements that end from from_date to
-- to_date. A payroll run reads it as the service role, or as a member with
-- commissions.read; payroll-export does not collect it by itself. amount is
-- in minor units, as text.
create or replace function "better_supabase"."commission_payroll_lines"(tenant uuid, from_date date, to_date date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (commission_payroll_lines.tenant is not null and coalesce(better_supabase.can('tenant', commission_payroll_lines.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('userId', y.seller, 'currency', y.currency, 'amount', y.amount::text, 'statementIds', y.ids) order by y.seller, y.currency)
    from (
      select x."seller_id" as seller, x."currency" as currency, sum(x."total") as amount, jsonb_agg(x."id" order by x."ends_on") as ids
      from "better_supabase"."commission_statements" x
      where x."tenant_id" = commission_payroll_lines.tenant and x."status" in ('finalized', 'paid')
        and x."ends_on" between commission_payroll_lines.from_date and commission_payroll_lines.to_date and x."total" > 0
      group by x."seller_id", x."currency"
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."commission_payroll_lines"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."commission_payroll_lines"(uuid, date, date) to authenticated, service_role;

-- The period engine's close step for a commission period (ADR 0197): builds
-- and finalizes every seller's statement for the range, so a closed period
-- has no accrued commission outside a locked statement.
create or replace function "better_supabase"."commission_close_range"(tenant uuid, starts_on date, ends_on date)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row record;
  v_id uuid;
begin
  for v_row in
    select distinct x."seller_id" as seller, x."currency" as currency from "better_supabase"."commissions" x
    where x."tenant_id" = commission_close_range.tenant and x."status" = 'accrued' and x."statement_id" is null
      and x."occurred_on" between commission_close_range.starts_on and commission_close_range.ends_on
  loop
    perform "better_supabase"."commission_statement_build"(commission_close_range.tenant, v_row.seller, v_row.currency, commission_close_range.starts_on, commission_close_range.ends_on);
  end loop;
  for v_id in
    select x."id" from "better_supabase"."commission_statements" x
    where x."tenant_id" = commission_close_range.tenant and x."status" = 'open'
      and x."starts_on" >= commission_close_range.starts_on and x."ends_on" <= commission_close_range.ends_on
  loop
    perform "better_supabase"."commission_statement_finalize"(v_id);
  end loop;
end;
$$;
revoke execute on function "better_supabase"."commission_close_range"(uuid, date, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_close_range"(uuid, date, date) to service_role;

-- Keeps a plan's current terms as a version. bump moves the plan to its next
-- version first. Only functions of this schema call it.
create or replace function "better_supabase"."commission_plan_version"(plan_id uuid, bump boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if commission_plan_version.bump then
    update "better_supabase"."commission_plans" x set "version" = x."version" + 1 where x."id" = commission_plan_version.plan_id;
  end if;
  insert into "better_supabase"."commission_plan_versions" ("tenant_id", "plan_id", "version", "name", "kind", "rate_bps", "tiers", "clawback_days")
  select x."tenant_id", x."id", x."version", x."name", x."kind", x."rate_bps", x."tiers", x."clawback_days"
  from "better_supabase"."commission_plans" x where x."id" = commission_plan_version.plan_id
    and not exists (select 1 from "better_supabase"."commission_plan_versions" y where y."plan_id" = x."id" and y."version" = x."version");
end;
$$;
revoke execute on function "better_supabase"."commission_plan_version"(uuid, boolean) from public, anon, authenticated;

-- Sets how many days after a sale a cancellation takes the commission back,
-- or null for no clawback. It is a new version of the plan: commissions
-- already accrued keep the version that priced them. Needs commissions.manage.
create or replace function "better_supabase"."set_commission_plan_clawback"(plan_id uuid, clawback_days integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."commission_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_plan from "better_supabase"."commission_plans" x where x."id" = set_commission_plan_clawback.plan_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if set_commission_plan_clawback.clawback_days is not null and set_commission_plan_clawback.clawback_days not between 1 and 3650 then
    raise exception 'clawback_days is from 1 to 3650, or null for none' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  update "better_supabase"."commission_plans" x set "clawback_days" = set_commission_plan_clawback.clawback_days, "updated_at" = now()
    where x."id" = v_plan."id";
  perform "better_supabase"."commission_plan_version"(v_plan."id", true);
  select * into v_plan from "better_supabase"."commission_plans" x where x."id" = v_plan."id";
  return jsonb_build_object('id', v_plan."id", 'version', v_plan."version", 'clawbackDays', v_plan."clawback_days");
end;
$$;
revoke execute on function "better_supabase"."set_commission_plan_clawback"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."set_commission_plan_clawback"(uuid, integer) to authenticated, service_role;

-- The versions of a plan, newest first.
create or replace function "better_supabase"."list_commission_plan_versions"(plan_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."commission_plans" x where x."id" = list_commission_plan_versions.plan_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('version', y."version", 'name', y."name", 'kind', y."kind", 'rateBps', y."rate_bps", 'tiers', y."tiers", 'clawbackDays', y."clawback_days", 'createdAt', y."created_at") order by y."version" desc)
    from "better_supabase"."commission_plan_versions" y where y."plan_id" = list_commission_plan_versions.plan_id), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_commission_plan_versions"(uuid) from public, anon;
grant execute on function "better_supabase"."list_commission_plan_versions"(uuid) to authenticated, service_role;

-- Creates a payout plan, or changes the one with plan_id: hold_days is how
-- many days after a sale its commission can go on a statement. Needs
-- commissions.manage.
create or replace function "better_supabase"."upsert_commission_payout_plan"(tenant uuid, name text, hold_days integer, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_payout_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_payout_plan.name), '') is null or length(trim(upsert_commission_payout_plan.name)) > 200
    or upsert_commission_payout_plan.hold_days is null or upsert_commission_payout_plan.hold_days not between 0 and 3650 then
    raise exception 'a payout plan needs a name and hold_days from 0 to 3650' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_payout_plan.plan_id is null then
    insert into "better_supabase"."commission_payout_plans" ("tenant_id", "name", "hold_days", "archived_at")
    values (upsert_commission_payout_plan.tenant, trim(upsert_commission_payout_plan.name), upsert_commission_payout_plan.hold_days, case when upsert_commission_payout_plan.archived then now() end)
    returning * into v_row;
  else
    update "better_supabase"."commission_payout_plans" x set "name" = trim(upsert_commission_payout_plan.name), "hold_days" = upsert_commission_payout_plan.hold_days,
      "archived_at" = case when upsert_commission_payout_plan.archived then coalesce(x."archived_at", now()) end, "updated_at" = now()
    where x."id" = upsert_commission_payout_plan.plan_id and x."tenant_id" = upsert_commission_payout_plan.tenant
    returning * into v_row;
    if not found then
      raise exception 'no such payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'holdDays', v_row."hold_days", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a payout plan from starts_on until ends_on. Needs
-- commissions.manage.
create or replace function "better_supabase"."assign_commission_payout_plan"(tenant uuid, plan_id uuid, seller_id uuid, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_payout_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_payout_plan.seller_id is null
    or (assign_commission_payout_plan.ends_on is not null and assign_commission_payout_plan.ends_on < coalesce(assign_commission_payout_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."commission_payout_plans" x
    where x."id" = assign_commission_payout_plan.plan_id and x."tenant_id" = assign_commission_payout_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."commission_payout_assignments" ("tenant_id", "plan_id", "seller_id", "starts_on", "ends_on")
  values (assign_commission_payout_plan.tenant, assign_commission_payout_plan.plan_id, assign_commission_payout_plan.seller_id,
    coalesce(assign_commission_payout_plan.starts_on, current_date), assign_commission_payout_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on");
end;
$$;
revoke execute on function "better_supabase"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) from public, anon;
grant execute on function "better_supabase"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) to authenticated, service_role;

-- The hold in days a seller's payout plan gives a sale on a date; 0 without one.
create or replace function "better_supabase"."commission_payout_hold"(tenant uuid, seller_id uuid, on_date date)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select y."hold_days" from "better_supabase"."commission_payout_assignments" x
    join "better_supabase"."commission_payout_plans" y on y."id" = x."plan_id" and y."archived_at" is null
    where x."tenant_id" = commission_payout_hold.tenant and x."seller_id" = commission_payout_hold.seller_id
      and x."starts_on" <= commission_payout_hold.on_date and (x."ends_on" is null or x."ends_on" >= commission_payout_hold.on_date)
    order by x."starts_on" desc, x."created_at" desc
    limit 1
  ), 0)
$$;
revoke execute on function "better_supabase"."commission_payout_hold"(uuid, uuid, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_payout_hold"(uuid, uuid, date) to service_role;

-- Takes back the commissions earned on a record that was cancelled inside the
-- clawback term of the plan version that priced them: cancelled_on (default
-- today) is at most clawback_days after the sale. A commission that is not on
-- a finalized or paid statement is reversed. One that is on one is reversed on
-- the ledger and its amount comes off the seller's next statement. Calling it
-- again changes nothing. Returns the clawbacks. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."clawback_commissions"(tenant uuid, source_type text, source_id text, cancelled_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_claw "better_supabase"."commission_clawbacks";
  v_on date := coalesce(clawback_commissions.cancelled_on, current_date);
  v_days integer;
  v_status text;
  v_tx uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (clawback_commissions.tenant is not null and coalesce(better_supabase.can('tenant', clawback_commissions.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to claw back commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  for v_entry in
    select * from "better_supabase"."commissions" x
    where x."tenant_id" = clawback_commissions.tenant and x."source_type" = clawback_commissions.source_type
      and x."source_id" = clawback_commissions.source_id and x."status" = 'accrued'
    order by x."created_at", x."id"
    for update
  loop
    select coalesce(y."clawback_days", null) into v_days from "better_supabase"."commission_plan_versions" y
      where y."plan_id" = v_entry."plan_id" and y."version" = coalesce(v_entry."plan_version", 1);
    if not found then
      select x."clawback_days" into v_days from "better_supabase"."commission_plans" x where x."id" = v_entry."plan_id";
    end if;
    continue when v_days is null or v_on > v_entry."occurred_on" + v_days;
    v_status := null;
    if v_entry."statement_id" is not null then
      select y."status" into v_status from "better_supabase"."commission_statements" y where y."id" = v_entry."statement_id";
    end if;
    if v_status is null or v_status = 'open' then
      perform "better_supabase"."reverse_commission"(v_entry."id", coalesce(clawback_commissions.reason, 'Clawback after a cancellation'));
      insert into "better_supabase"."commission_clawbacks" ("tenant_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status")
      values (v_entry."tenant_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'reversed')
      returning * into v_claw;
    else
      v_tx := "better_supabase"."ledger_post"(v_entry."tenant_id", 'commission.clawback',
        (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
          from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
        'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(clawback_commissions.reason), ''),
        'commission-clawback:' || v_entry."id"::text, null,
        jsonb_build_object('clawback', true, 'reason', nullif(trim(clawback_commissions.reason), '')),
        v_entry."ledger_transaction_id");
      insert into "better_supabase"."commission_clawbacks" ("tenant_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status", "ledger_transaction_id")
      values (v_entry."tenant_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'netted', v_tx)
      returning * into v_claw;
    end if;
    perform "better_supabase".emit_event('commission.recovered', jsonb_build_object('organizationId', v_claw."tenant_id", 'id', v_claw."id", 'commissionId', v_claw."commission_id", 'sellerId', v_claw."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'amount', v_claw."amount"::text, 'currency', v_claw."currency", 'status', v_claw."status"), 'commissions/' || v_entry."id"::text, (v_claw."tenant_id")::text, null, 'better-supabase/commissions');
  perform better_supabase.audit_event(
    event_type => 'commission.recovered',
    category => 'billing',
    target_type => 'commission',
    record_id => v_entry."id"::text,
    summary => 'clawed back a commission',
    tenant => (v_claw."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_claw."tenant_id", 'id', v_claw."id", 'commissionId', v_claw."commission_id", 'sellerId', v_claw."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'amount', v_claw."amount"::text, 'currency', v_claw."currency", 'status', v_claw."status")
  );
    v_out := v_out || jsonb_build_object('id', v_claw."id", 'organizationId', v_claw."tenant_id", 'commissionId', v_claw."commission_id", 'sellerId', v_claw."seller_id", 'amount', v_claw."amount"::text, 'currency', v_claw."currency", 'cancelledOn', v_claw."cancelled_on", 'reason', v_claw."reason", 'status', v_claw."status", 'statementId', v_claw."statement_id", 'createdAt', v_claw."created_at");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."clawback_commissions"(uuid, text, text, date, text) from public, anon;
grant execute on function "better_supabase"."clawback_commissions"(uuid, text, text, date, text) to authenticated, service_role;

-- The clawbacks of an organization, newest first; a seller sees their own.
create or replace function "better_supabase"."list_commission_clawbacks"(tenant uuid, seller_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_clawbacks.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_clawbacks.tenant, 'commissions.read'), false)));
begin
  if not v_all and (list_commission_clawbacks.seller_id is distinct from auth.uid()) then
    raise exception 'not allowed to read commission clawbacks' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', z."id", 'organizationId', z."tenant_id", 'commissionId', z."commission_id", 'sellerId', z."seller_id", 'amount', z."amount"::text, 'currency', z."currency", 'cancelledOn', z."cancelled_on", 'reason', z."reason", 'status', z."status", 'statementId', z."statement_id", 'createdAt', z."created_at") order by z."created_at" desc, z."id") from "better_supabase"."commission_clawbacks" z
    where z."tenant_id" = list_commission_clawbacks.tenant
      and (list_commission_clawbacks.seller_id is null or z."seller_id" = list_commission_clawbacks.seller_id)
      and (v_all or z."seller_id" = auth.uid())), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_commission_clawbacks"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_commission_clawbacks"(uuid, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."commission_plans" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_plans" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_plans" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_plans" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_plan_versions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_plan_versions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_plan_versions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_plan_versions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_payout_plans" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_payout_plans" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_payout_plans" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_payout_plans" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_payout_assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_payout_assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_payout_assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_payout_assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_clawbacks" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_clawbacks" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_clawbacks" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_clawbacks" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commissions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commissions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commissions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commissions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."commission_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."commission_payout_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.commission_plans deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"commission_plan","event_prefix":"commission_plan","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.commission_assignments deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"commission_assignment","event_prefix":"commission_assignment"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.commissions deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"commission","event_prefix":"commission"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.commission_statements deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"commission_statement","event_prefix":"commission_statement"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block-data commissions
-- @bsb-hash sha256:817e70daac986addaf1de50e6c6a05c808ddf586ef2f8008e6c6dc9ddf58053e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('commissions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block commissions@1 managed
-- @bsb-hash sha256:2b0d6dee157f349b0cb872dcce0af024d9fe28e9cd5c3d7a3d1500f21b840213
-- Commission plans (flat or marginal tiers) assigned to sellers, commissions accrued on the ledger from paid records, statements per period with a payout, and the lines payroll adds.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;-- Commission plans (flat rate or marginal tiers), their assignments to sellers,
-- the commissions accrued from paid records and the statements that collect
-- a seller's commissions per period. Amounts are bigint minor units.
create table "app_private"."commission_plans" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_commission_plans_name_check check (length("name") >= 1 and length("name") <= 200),
  "kind" text not null constraint bsb_commission_plans_kind_check check ("kind" in ('flat', 'tiered')),
  -- A flat plan's rate in basis points (100 is 1%).
  "rate_bps" integer constraint bsb_commission_plans_rate_bps_check check ("rate_bps" >= 0 and "rate_bps" <= 10000),
  -- A tiered plan's marginal tiers: [{ "upTo": 100000, "bps": 500 }, { "upTo": null, "bps": 800 }].
  "tiers" jsonb constraint bsb_commission_plans_tiers_check check ("tiers" is null or jsonb_typeof("tiers") = 'array'),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_commission_plans_check check (("kind" = 'flat' and "rate_bps" is not null and "tiers" is null)
    or ("kind" = 'tiered' and "rate_bps" is null and "tiers" is not null))
);
create index "commission_plans_tenant_idx" on "app_private"."commission_plans" ("tenant_id", "created_at" desc, "id" desc);
alter table "app_private"."commission_plans" enable row level security;
revoke all on "app_private"."commission_plans" from public, anon, authenticated;
grant select on "app_private"."commission_plans" to authenticated;
grant all on "app_private"."commission_plans" to service_role;
create policy bsb_commission_plans_read on "app_private"."commission_plans"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

create table "app_private"."commission_assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  -- A plan for one record, such as a customer, over the seller's own plan.
  "subject_type" text,
  "subject_id" text,
  "starts_on" date not null default current_date,
  "ends_on" date,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_assignments_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_commission_assignments_check1 check ("ends_on" is null or "ends_on" >= "starts_on"),
  foreign key ("tenant_id", "plan_id") references "app_private"."commission_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_assignments_plan_idx" on "app_private"."commission_assignments" ("tenant_id", "plan_id");
create index "commission_assignments_plan_lookup_idx" on "app_private"."commission_assignments" ("plan_id");
create index "commission_assignments_seller_idx" on "app_private"."commission_assignments" ("tenant_id", "seller_id", "starts_on" desc);
alter table "app_private"."commission_assignments" enable row level security;
revoke all on "app_private"."commission_assignments" from public, anon, authenticated;
grant select on "app_private"."commission_assignments" to authenticated;
grant all on "app_private"."commission_assignments" to service_role;
create policy bsb_commission_assignments_read on "app_private"."commission_assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

create table "app_private"."commission_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "seller_id" uuid not null,
  "currency" text not null constraint bsb_commission_statements_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "starts_on" date not null,
  "ends_on" date not null,
  "status" text not null default 'open' constraint bsb_commission_statements_status_check check ("status" in ('open', 'finalized', 'paid')),
  "total" bigint not null default 0,
  -- The ledger transaction that paid the statement out.
  "ledger_transaction_id" uuid,
  "finalized_at" timestamptz,
  "paid_at" timestamptz,
  "paid_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_statements_check check ("ends_on" >= "starts_on"),
  unique ("tenant_id", "id"),
  unique ("tenant_id", "seller_id", "currency", "starts_on")
);
create index "commission_statements_range_idx" on "app_private"."commission_statements" ("tenant_id", "ends_on", "status");
alter table "app_private"."commission_statements" enable row level security;
revoke all on "app_private"."commission_statements" from public, anon, authenticated;
grant select on "app_private"."commission_statements" to authenticated;
grant all on "app_private"."commission_statements" to service_role;
create policy bsb_commission_statements_read on "app_private"."commission_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

create table "app_private"."commissions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  -- The record the commission was earned on, such as invoices and its id.
  "source_type" text not null constraint bsb_commissions_source_type_check check (length("source_type") >= 1 and length("source_type") <= 100),
  "source_id" text not null constraint bsb_commissions_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200),
  -- What the percentage was taken of, and what it came to, in minor units.
  "basis" bigint not null constraint bsb_commissions_basis_check check ("basis" > 0),
  "amount" bigint not null constraint bsb_commissions_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_commissions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "occurred_on" date not null,
  "status" text not null default 'accrued' constraint bsb_commissions_status_check check ("status" in ('accrued', 'reversed')),
  "statement_id" uuid,
  "ledger_transaction_id" uuid,
  "reversed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "source_type", "source_id", "seller_id"),
  foreign key ("tenant_id", "plan_id") references "app_private"."commission_plans" ("tenant_id", "id") on delete no action,
  foreign key ("tenant_id", "statement_id") references "app_private"."commission_statements" ("tenant_id", "id") on delete no action
);
create index "commissions_seller_idx" on "app_private"."commissions" ("tenant_id", "seller_id", "currency", "occurred_on");
create index "commissions_statement_idx" on "app_private"."commissions" ("tenant_id", "statement_id");
create index "commissions_statement_lookup_idx" on "app_private"."commissions" ("statement_id", "status") where "statement_id" is not null;
create index "commissions_plan_idx" on "app_private"."commissions" ("tenant_id", "plan_id");
alter table "app_private"."commissions" enable row level security;
revoke all on "app_private"."commissions" from public, anon, authenticated;
grant select on "app_private"."commissions" to authenticated;
grant all on "app_private"."commissions" to service_role;
create policy bsb_commissions_read on "app_private"."commissions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- Versioned plans: every change of a plan keeps the version it replaced.
-- clawback_days is how long after the sale a cancellation takes the
-- commission back. payable_on is when a commission can go on a statement:
-- the sale's date plus the seller's payout plan hold. plan_version is the
-- plan version that priced a commission.
alter table "app_private"."commission_plans" add column "clawback_days" integer constraint bsb_commission_plans_clawback_days_check check ("clawback_days" is null or "clawback_days" >= 1 and "clawback_days" <= 3650);
alter table "app_private"."commission_plans" add column "version" integer not null default 1;
alter table "app_private"."commissions" add column "payable_on" date;
alter table "app_private"."commissions" add column "plan_version" integer;

create table "app_private"."commission_plan_versions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "version" integer not null constraint bsb_commission_plan_versions_version_check check ("version" > 0),
  "name" text not null,
  "kind" text not null,
  "rate_bps" integer,
  "tiers" jsonb,
  "clawback_days" integer,
  "created_at" timestamptz not null default now(),
  unique ("plan_id", "version"),
  foreign key ("tenant_id", "plan_id") references "app_private"."commission_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_plan_versions_tenant_idx" on "app_private"."commission_plan_versions" ("tenant_id", "plan_id");
alter table "app_private"."commission_plan_versions" enable row level security;
revoke all on "app_private"."commission_plan_versions" from public, anon, authenticated;
grant select on "app_private"."commission_plan_versions" to authenticated;
grant all on "app_private"."commission_plan_versions" to service_role;
create policy bsb_commission_plan_versions_read on "app_private"."commission_plan_versions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

-- Payout plans say when an earned commission can be paid out: hold_days after
-- the sale. They are assigned to sellers apart from the plans that earn.
create table "app_private"."commission_payout_plans" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_commission_payout_plans_name_check check (length("name") >= 1 and length("name") <= 200),
  "hold_days" integer not null constraint bsb_commission_payout_plans_hold_days_check check ("hold_days" >= 0 and "hold_days" <= 3650),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "commission_payout_plans_tenant_idx" on "app_private"."commission_payout_plans" ("tenant_id", "created_at" desc);
alter table "app_private"."commission_payout_plans" enable row level security;
revoke all on "app_private"."commission_payout_plans" from public, anon, authenticated;
grant select on "app_private"."commission_payout_plans" to authenticated;
grant all on "app_private"."commission_payout_plans" to service_role;
create policy bsb_commission_payout_plans_read on "app_private"."commission_payout_plans"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

create table "app_private"."commission_payout_assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  "starts_on" date not null default current_date,
  "ends_on" date,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_payout_assignments_check check ("ends_on" is null or "ends_on" >= "starts_on"),
  foreign key ("tenant_id", "plan_id") references "app_private"."commission_payout_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_payout_assignments_seller_idx" on "app_private"."commission_payout_assignments" ("tenant_id", "seller_id", "starts_on" desc);
create index "commission_payout_assignments_plan_idx" on "app_private"."commission_payout_assignments" ("tenant_id", "plan_id");
alter table "app_private"."commission_payout_assignments" enable row level security;
revoke all on "app_private"."commission_payout_assignments" from public, anon, authenticated;
grant select on "app_private"."commission_payout_assignments" to authenticated;
grant all on "app_private"."commission_payout_assignments" to service_role;
create policy bsb_commission_payout_assignments_read on "app_private"."commission_payout_assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission taken back after the sale was cancelled inside the plan's
-- clawback term. reversed: the commission was still open and is reversed.
-- netted: it was already on a finalized or paid statement, so the amount comes
-- off the seller's next statement. applied: that statement took it.
create table "app_private"."commission_clawbacks" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "commission_id" uuid not null unique references "app_private"."commissions" ("id") on delete no action,
  "seller_id" uuid not null,
  "amount" bigint not null constraint bsb_commission_clawbacks_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_commission_clawbacks_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "cancelled_on" date not null,
  "reason" text constraint bsb_commission_clawbacks_reason_check check ("reason" is null or length("reason") <= 500),
  "status" text not null constraint bsb_commission_clawbacks_status_check check ("status" in ('reversed', 'netted', 'applied')),
  "statement_id" uuid,
  "ledger_transaction_id" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "statement_id") references "app_private"."commission_statements" ("tenant_id", "id") on delete no action
);
create index "commission_clawbacks_seller_idx" on "app_private"."commission_clawbacks" ("tenant_id", "seller_id", "currency", "status");
create index "commission_clawbacks_statement_idx" on "app_private"."commission_clawbacks" ("tenant_id", "statement_id");
alter table "app_private"."commission_clawbacks" enable row level security;
revoke all on "app_private"."commission_clawbacks" from public, anon, authenticated;
grant select on "app_private"."commission_clawbacks" to authenticated;
grant all on "app_private"."commission_clawbacks" to service_role;
create policy bsb_commission_clawbacks_read on "app_private"."commission_clawbacks"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission as a bigint of minor units. A flat plan takes rate_bps of the
-- basis. A tiered plan takes each tier's bps of the part of the seller's
-- cumulative basis inside the tier, so prior is what the seller sold earlier
-- in the same month. The tiers are marginal and the last one has no upTo.
create or replace function "app_private"."commission_amount"(kind text, rate_bps integer, tiers jsonb, prior bigint, basis bigint)
returns bigint
language plpgsql
immutable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tier jsonb;
  v_lower numeric := 0;
  v_upper numeric;
  v_before numeric := 0;
  v_after numeric := 0;
begin
  if commission_amount.kind = 'flat' then
    return round(commission_amount.basis * commission_amount.rate_bps / 10000.0)::bigint;
  end if;
  for v_tier in
    select t.value from jsonb_array_elements(commission_amount.tiers) with ordinality as t(value, n) order by t.n
  loop
    v_upper := (v_tier ->> 'upTo')::numeric;
    v_before := v_before + greatest(0, least(coalesce(v_upper, commission_amount.prior), commission_amount.prior) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    v_after := v_after + greatest(0, least(coalesce(v_upper, commission_amount.prior + commission_amount.basis), commission_amount.prior + commission_amount.basis) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    exit when v_upper is null;
    v_lower := v_upper;
  end loop;
  return round(v_after)::bigint - round(v_before)::bigint;
end;
$$;
revoke execute on function "app_private"."commission_amount"(text, integer, jsonb, bigint, bigint) from public, anon, authenticated;
grant execute on function "app_private"."commission_amount"(text, integer, jsonb, bigint, bigint) to service_role;

-- Whether tiers is a list of { upTo, bps } with rising upTo values and one
-- last tier without upTo.
create or replace function "app_private"."commission_tiers_valid"(tiers jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_tier jsonb;
  v_last numeric := 0;
  v_count integer;
  v_n integer := 0;
begin
  if jsonb_typeof(commission_tiers_valid.tiers) is distinct from 'array' then
    return false;
  end if;
  v_count := jsonb_array_length(commission_tiers_valid.tiers);
  if v_count = 0 or v_count > 50 then
    return false;
  end if;
  for v_tier in select t.value from jsonb_array_elements(commission_tiers_valid.tiers) with ordinality as t(value, n) order by t.n loop
    v_n := v_n + 1;
    if jsonb_typeof(v_tier) is distinct from 'object'
      or coalesce(v_tier ->> 'bps', '') !~ '^[0-9]{1,5}$' or (v_tier ->> 'bps')::integer > 10000 then
      return false;
    end if;
    if v_tier ->> 'upTo' is null then
      return v_n = v_count;
    end if;
    if v_tier ->> 'upTo' !~ '^[0-9]{1,18}$' or (v_tier ->> 'upTo')::numeric <= v_last then
      return false;
    end if;
    v_last := (v_tier ->> 'upTo')::numeric;
  end loop;
  return false;
end;
$$;
revoke execute on function "app_private"."commission_tiers_valid"(jsonb) from public, anon, authenticated;
grant execute on function "app_private"."commission_tiers_valid"(jsonb) to service_role;

-- Creates a plan, or changes the one with plan_id. A flat plan sets rate_bps, a
-- tiered plan sets tiers. archived hides a plan from new assignments. Needs
-- commissions.manage.
create or replace function "app_private"."upsert_commission_plan"(tenant uuid, name text, kind text, rate_bps integer default null, tiers jsonb default null, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "app_private"."commission_plans";
  v_created boolean := upsert_commission_plan.plan_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_plan.name), '') is null or length(trim(upsert_commission_plan.name)) > 200 then
    raise exception 'a plan needs a name of at most 200 characters' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_plan.kind = 'flat' then
    if upsert_commission_plan.rate_bps is null or upsert_commission_plan.rate_bps not between 0 and 10000 or upsert_commission_plan.tiers is not null then
      raise exception 'a flat plan takes rate_bps from 0 to 10000 and no tiers' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  elsif upsert_commission_plan.kind = 'tiered' then
    if upsert_commission_plan.rate_bps is not null or not "app_private"."commission_tiers_valid"(upsert_commission_plan.tiers) then
      raise exception 'a tiered plan takes rising { upTo, bps } tiers with a last tier that has no upTo' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  else
    raise exception 'a plan is flat or tiered' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_created then
    insert into "app_private"."commission_plans" ("tenant_id", "name", "kind", "rate_bps", "tiers", "archived_at")
    values (upsert_commission_plan.tenant, trim(upsert_commission_plan.name), upsert_commission_plan.kind, upsert_commission_plan.rate_bps, upsert_commission_plan.tiers,
      case when upsert_commission_plan.archived then now() end)
    returning * into v_plan;
    perform "app_private"."commission_plan_version"(v_plan."id", false);
    null;
  else
    update "app_private"."commission_plans" x set "name" = trim(upsert_commission_plan.name), "kind" = upsert_commission_plan.kind,
      "rate_bps" = upsert_commission_plan.rate_bps, "tiers" = upsert_commission_plan.tiers,
      "archived_at" = case when upsert_commission_plan.archived then coalesce(x."archived_at", now()) end,
      "updated_at" = now()
    where x."id" = upsert_commission_plan.plan_id and x."tenant_id" = upsert_commission_plan.tenant
    returning * into v_plan;
    if not found then
      raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
    perform "app_private"."commission_plan_version"(v_plan."id", true);
    select * into v_plan from "app_private"."commission_plans" x where x."id" = v_plan."id";
    null;
  end if;
  return jsonb_build_object('id', v_plan."id", 'organizationId', v_plan."tenant_id", 'name', v_plan."name", 'kind', v_plan."kind", 'rateBps', v_plan."rate_bps", 'tiers', v_plan."tiers", 'archivedAt', v_plan."archived_at", 'createdAt', v_plan."created_at", 'updatedAt', v_plan."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) from public, anon;
grant execute on function "app_private"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a plan from starts_on until ends_on. With a subject the
-- plan applies to sales on that record only, and wins over the seller's own
-- plan. Needs commissions.manage.
create or replace function "app_private"."assign_commission_plan"(tenant uuid, plan_id uuid, seller_id uuid, subject_type text default null, subject_id text default null, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_plan.seller_id is null or (assign_commission_plan.subject_type is null) <> (assign_commission_plan.subject_id is null)
    or (assign_commission_plan.ends_on is not null and assign_commission_plan.ends_on < coalesce(assign_commission_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller, a subject with both parts and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "app_private"."commission_plans" x
    where x."id" = assign_commission_plan.plan_id and x."tenant_id" = assign_commission_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "app_private"."commission_assignments" ("tenant_id", "plan_id", "seller_id", "subject_type", "subject_id", "starts_on", "ends_on")
  values (assign_commission_plan.tenant, assign_commission_plan.plan_id, assign_commission_plan.seller_id, assign_commission_plan.subject_type,
    assign_commission_plan.subject_id, coalesce(assign_commission_plan.starts_on, current_date), assign_commission_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) from public, anon;
grant execute on function "app_private"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) to authenticated, service_role;

-- Ends an assignment today. Needs commissions.manage.
create or replace function "app_private"."end_commission_assignment"(assignment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."commission_assignments" x where x."id" = end_commission_assignment.assignment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such assignment' using errcode = 'P0002', hint = 'COMMISSION_ASSIGNMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  update "app_private"."commission_assignments" x set "ends_on" = greatest(current_date, x."starts_on")
  where x."id" = v_row."id" and (x."ends_on" is null or x."ends_on" > current_date)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."end_commission_assignment"(uuid) from public, anon;
grant execute on function "app_private"."end_commission_assignment"(uuid) to authenticated, service_role;

-- The plan that applies to a seller on a date: the one assigned for the
-- subject, else the seller's own. Null when the seller has none.
create or replace function "app_private"."commission_plan_for"(tenant uuid, seller_id uuid, subject_type text, subject_id text, on_date date)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."plan_id" from "app_private"."commission_assignments" x
  join "app_private"."commission_plans" y on y."id" = x."plan_id" and y."archived_at" is null
  where x."tenant_id" = commission_plan_for.tenant and x."seller_id" = commission_plan_for.seller_id
    and x."starts_on" <= commission_plan_for.on_date and (x."ends_on" is null or x."ends_on" >= commission_plan_for.on_date)
    and (x."subject_type" is null or (x."subject_type" = commission_plan_for.subject_type and x."subject_id" = commission_plan_for.subject_id))
  order by (x."subject_type" is not null) desc, x."starts_on" desc, x."created_at" desc
  limit 1
$$;
revoke execute on function "app_private"."commission_plan_for"(uuid, uuid, text, text, date) from public, anon, authenticated;
grant execute on function "app_private"."commission_plan_for"(uuid, uuid, text, text, date) to service_role;

-- Accrues a commission without checking the caller: the invoice trigger and
-- accrue_commission call it. It returns the earlier commission of the same
-- seller on the same record, or null when the seller has no plan or the
-- commission rounds to nothing. The ledger moves the amount from the
-- commission expense account to the seller's payable account.
create or replace function "app_private"."commission_accrue"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "app_private"."commissions";
  v_plan "app_private"."commission_plans";
  v_on date := coalesce(commission_accrue.occurred_on, current_date);
  v_currency text := upper(commission_accrue.currency);
  v_prior bigint;
  v_amount bigint;
  v_tx uuid;
  v_kind text;
  v_rate integer;
  v_tiers jsonb;
  v_version integer;
begin
  if commission_accrue.seller_id is null or nullif(trim(commission_accrue.source_type), '') is null
    or nullif(trim(commission_accrue.source_id), '') is null or coalesce(commission_accrue.basis, 0) <= 0
    or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a commission needs a seller, a source, a positive basis and a currency code' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(commission_accrue.tenant::text || commission_accrue.seller_id::text, 0));
  select * into v_entry from "app_private"."commissions" x
  where x."tenant_id" = commission_accrue.tenant and x."source_type" = commission_accrue.source_type
    and x."source_id" = commission_accrue.source_id and x."seller_id" = commission_accrue.seller_id;
  if found then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  select y.* into v_plan from "app_private"."commission_plans" y
  where y."id" = "app_private"."commission_plan_for"(commission_accrue.tenant, commission_accrue.seller_id, commission_accrue.subject_type, commission_accrue.subject_id, v_on);
  if not found then
    return null;
  end if;
  select coalesce(sum(x."basis"), 0) into v_prior from "app_private"."commissions" x
  where x."tenant_id" = commission_accrue.tenant and x."seller_id" = commission_accrue.seller_id
    and x."plan_id" = v_plan."id" and x."currency" = v_currency and x."status" = 'accrued'
    and date_trunc('month', x."occurred_on"::timestamp) = date_trunc('month', v_on::timestamp);
  -- The plan version in force on the sale's date prices it; a sale dated
  -- before the first version takes the first.
  select y."version", y."kind", y."rate_bps", y."tiers"
    into v_version, v_kind, v_rate, v_tiers
    from "app_private"."commission_plan_versions" y
    where y."plan_id" = v_plan."id" and y."created_at"::date <= v_on
    order by y."version" desc limit 1;
  if v_version is null then
    select y."version", y."kind", y."rate_bps", y."tiers"
      into v_version, v_kind, v_rate, v_tiers
      from "app_private"."commission_plan_versions" y
      where y."plan_id" = v_plan."id"
      order by y."version" limit 1;
  end if;
  if v_version is null then
    v_version := v_plan."version";
    v_kind := v_plan."kind";
    v_rate := v_plan."rate_bps";
    v_tiers := v_plan."tiers";
  end if;
  v_amount := "app_private"."commission_amount"(v_kind, v_rate, v_tiers, v_prior, commission_accrue.basis);
  if v_amount <= 0 then
    return null;
  end if;
  v_tx := "better_supabase"."ledger_post"(commission_accrue.tenant, 'commission.accrual',
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'expense', 'commissions:expense:' || v_currency::text, 'Commissions', v_currency::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', (-v_amount)::text),
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'payable', 'commissions:payable:' || commission_accrue.seller_id::text || ':' || v_currency::text, 'Commissions payable', v_currency::text, 0::smallint, null, null, commission_accrue.seller_id, true, 'commissions.read', 'commissions', null), 'amount', v_amount::text)),
    'commissions', commission_accrue.source_type || '/' || commission_accrue.source_id, null,
    'commission:' || commission_accrue.source_type || ':' || commission_accrue.source_id || ':' || commission_accrue.seller_id::text,
    v_on::timestamptz,
    jsonb_build_object('sellerId', commission_accrue.seller_id, 'planId', v_plan."id"));
  insert into "app_private"."commissions" ("tenant_id", "plan_id", "seller_id", "source_type", "source_id", "basis", "amount", "currency", "occurred_on", "ledger_transaction_id", "plan_version", "payable_on")
  values (commission_accrue.tenant, v_plan."id", commission_accrue.seller_id, commission_accrue.source_type, commission_accrue.source_id,
    commission_accrue.basis, v_amount, v_currency, v_on, v_tx, v_version, v_on + "app_private"."commission_payout_hold"(commission_accrue.tenant, commission_accrue.seller_id, v_on))
  returning * into v_entry;
  null;
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "app_private"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon, authenticated;
grant execute on function "app_private"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) to service_role;

-- Accrues a commission for a seller on a record the app sold, such as an order
-- or a payment the invoice trigger does not see. basis is the amount in minor
-- units the plan takes its percentage of. Calling it again for the same seller
-- and record returns the first commission. Needs commissions.write.
create or replace function "app_private"."accrue_commission"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (accrue_commission.tenant is not null and coalesce(better_supabase.can('tenant', accrue_commission.tenant, 'commissions.write'), false))) then
    raise exception 'not allowed to accrue commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "app_private"."commission_accrue"(accrue_commission.tenant, accrue_commission.seller_id, accrue_commission.source_type, accrue_commission.source_id,
    accrue_commission.basis, accrue_commission.currency, accrue_commission.occurred_on, accrue_commission.subject_type, accrue_commission.subject_id);
end;
$$;
revoke execute on function "app_private"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon;
grant execute on function "app_private"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) to authenticated, service_role;

-- Reverses an accrued commission, for example after a refund. The ledger gets
-- the opposite transaction. A commission on a finalized or paid statement
-- can't be reversed. Needs commissions.manage.
-- @bsb-human-only
create or replace function "app_private"."reverse_commission"(commission_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "app_private"."commissions";
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_entry from "app_private"."commissions" x where x."id" = reverse_commission.commission_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_entry."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission' using errcode = 'P0002', hint = 'COMMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_entry."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to reverse commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_entry."status" = 'reversed' then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  if v_entry."statement_id" is not null then
    select y."status" into v_status from "app_private"."commission_statements" y where y."id" = v_entry."statement_id";
    if v_status <> 'open' then
      raise exception 'the commission is on a statement that is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
    end if;
  end if;
  perform "better_supabase"."ledger_post"(v_entry."tenant_id", 'commission.reversal',
    (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
      from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
    'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(reverse_commission.reason), ''),
    'commission-reversal:' || v_entry."id"::text, null,
    jsonb_build_object('reversal', true, 'reason', nullif(trim(reverse_commission.reason), '')),
    v_entry."ledger_transaction_id");
  update "app_private"."commissions" x set "status" = 'reversed', "reversed_at" = now()
  where x."id" = v_entry."id" returning * into v_entry;
  if v_entry."statement_id" is not null then
    update "app_private"."commission_statements" y set "total" = (coalesce((select sum(e."amount") from "app_private"."commissions" e where e."statement_id" = y."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "app_private"."commission_clawbacks" z where z."statement_id" = y."id" and z."status" = 'applied'), 0))
    where y."id" = v_entry."statement_id";
  end if;
  null;
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "app_private"."reverse_commission"(uuid, text) from public, anon;
grant execute on function "app_private"."reverse_commission"(uuid, text) to authenticated, service_role;

-- Collects a seller's accrued commissions payable from starts_on to ends_on
-- (the sale's date, or with a payout plan its date plus the hold) that are on
-- no statement into the open statement of that range, takes the seller's
-- pending clawbacks off it, and updates its total. Without checking the caller: build_commission_statement
-- and the period close call it.
create or replace function "app_private"."commission_statement_build"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "app_private"."commission_statements";
begin
  select * into v_statement from "app_private"."commission_statements" x
  where x."tenant_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."starts_on" = commission_statement_build.starts_on
  for update;
  if found and v_statement."status" <> 'open' then
    raise exception 'the statement of this range is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
  end if;
  if not found then
    insert into "app_private"."commission_statements" ("tenant_id", "seller_id", "currency", "starts_on", "ends_on")
    values (commission_statement_build.tenant, commission_statement_build.seller_id, commission_statement_build.currency,
      commission_statement_build.starts_on, commission_statement_build.ends_on)
    returning * into v_statement;
  end if;
  update "app_private"."commissions" x set "statement_id" = v_statement."id"
  where x."tenant_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."status" = 'accrued' and x."statement_id" is null
    and coalesce(x."payable_on", x."occurred_on") between commission_statement_build.starts_on and commission_statement_build.ends_on;
  update "app_private"."commission_clawbacks" z set "statement_id" = v_statement."id", "status" = 'applied'
  where z."tenant_id" = commission_statement_build.tenant and z."seller_id" = commission_statement_build.seller_id and z."currency" = commission_statement_build.currency and z."status" = 'netted' and z."statement_id" is null;
  update "app_private"."commission_statements" x set "ends_on" = commission_statement_build.ends_on, "total" = (coalesce((select sum(e."amount") from "app_private"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "app_private"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id";
  return v_statement."id";
end;
$$;
revoke execute on function "app_private"."commission_statement_build"(uuid, uuid, text, date, date) from public, anon, authenticated;
grant execute on function "app_private"."commission_statement_build"(uuid, uuid, text, date, date) to service_role;

-- Builds the statement of one seller and currency for a date range. Calling
-- it again adds commissions accrued since, until the statement is finalized.
-- Needs commissions.manage.
create or replace function "app_private"."build_commission_statement"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_statement "app_private"."commission_statements";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (build_commission_statement.tenant is not null and coalesce(better_supabase.can('tenant', build_commission_statement.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to build commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if build_commission_statement.seller_id is null or upper(build_commission_statement.currency) !~ '^[A-Z]{3}$'
    or build_commission_statement.starts_on is null or build_commission_statement.ends_on is null
    or build_commission_statement.ends_on < build_commission_statement.starts_on then
    raise exception 'a statement needs a seller, a currency code and a range that ends on or after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  v_id := "app_private"."commission_statement_build"(build_commission_statement.tenant, build_commission_statement.seller_id,
    upper(build_commission_statement.currency), build_commission_statement.starts_on, build_commission_statement.ends_on);
  select * into v_statement from "app_private"."commission_statements" x where x."id" = v_id;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "app_private"."build_commission_statement"(uuid, uuid, text, date, date) from public, anon;
grant execute on function "app_private"."build_commission_statement"(uuid, uuid, text, date, date) to authenticated, service_role;

-- Locks a statement: its commissions can't be reversed afterwards. Without
-- checking the caller; finalize_commission_statement and the period close
-- call it.
create or replace function "app_private"."commission_statement_finalize"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "app_private"."commission_statements";
begin
  select * into v_statement from "app_private"."commission_statements" x where x."id" = commission_statement_finalize.statement_id for update;
  if not found then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if v_statement."status" <> 'open' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  update "app_private"."commission_statements" x set "status" = 'finalized', "finalized_at" = now(), "total" = (coalesce((select sum(e."amount") from "app_private"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "app_private"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id" returning * into v_statement;
  null;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "app_private"."commission_statement_finalize"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."commission_statement_finalize"(uuid) to service_role;

-- Finalizes an open statement. Finalizing a finalized or paid statement
-- returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "app_private"."finalize_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."tenant_id" into v_tenant from "app_private"."commission_statements" x where x."id" = finalize_commission_statement.statement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to finalize commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "app_private"."commission_statement_finalize"(finalize_commission_statement.statement_id);
end;
$$;
revoke execute on function "app_private"."finalize_commission_statement"(uuid) from public, anon;
grant execute on function "app_private"."finalize_commission_statement"(uuid) to authenticated, service_role;

-- Pays a finalized statement out: the ledger moves the total from the
-- seller's payable account to the commissions paid account. Paying a paid
-- statement returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "app_private"."pay_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "app_private"."commission_statements";
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_statement from "app_private"."commission_statements" x where x."id" = pay_commission_statement.statement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to pay commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_statement."status" = 'paid' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  if v_statement."status" <> 'finalized' then
    raise exception 'finalize the statement before paying it' using errcode = '55000', hint = 'COMMISSION_STATEMENT_OPEN';
  end if;
  if v_statement."total" > 0 then
    v_tx := "better_supabase"."ledger_post"(v_statement."tenant_id", 'commission.payout',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."tenant_id", 'payable', 'commissions:payable:' || v_statement."seller_id"::text || ':' || v_statement."currency"::text, 'Commissions payable', v_statement."currency"::text, 0::smallint, null, null, v_statement."seller_id", true, 'commissions.read', 'commissions', null), 'amount', (-v_statement."total")::text),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."tenant_id", 'paid', 'commissions:paid:' || v_statement."currency"::text, 'Commissions paid', v_statement."currency"::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', v_statement."total"::text)),
      'commission-statements', v_statement."id"::text, null,
      'commission-statement:' || v_statement."id"::text, null,
      jsonb_build_object('sellerId', v_statement."seller_id"));
  end if;
  update "app_private"."commission_statements" x set "status" = 'paid', "paid_at" = now(), "paid_by" = auth.uid(), "ledger_transaction_id" = v_tx
  where x."id" = v_statement."id" returning * into v_statement;
  null;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "app_private"."pay_commission_statement"(uuid) from public, anon;
grant execute on function "app_private"."pay_commission_statement"(uuid) to authenticated, service_role;

-- A statement with its commissions. Needs commissions.read, or the seller's
-- own statement.
create or replace function "app_private"."get_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "app_private"."commission_statements";
begin
  select * into v_statement from "app_private"."commission_statements" x where x."id" = get_commission_statement.statement_id;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.read'), false))) or v_statement."seller_id" = (select auth.uid())) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at") || jsonb_build_object('entries', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'planId', y."plan_id", 'sellerId', y."seller_id", 'sourceType', y."source_type", 'sourceId', y."source_id", 'basis', y."basis"::text, 'amount', y."amount"::text, 'currency', y."currency", 'occurredOn', y."occurred_on", 'status', y."status", 'statementId', y."statement_id", 'ledgerTransactionId', y."ledger_transaction_id", 'reversedAt', y."reversed_at", 'createdAt', y."created_at") order by y."occurred_on", y."created_at")
    from "app_private"."commissions" y where y."statement_id" = v_statement."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."get_commission_statement"(uuid) from public, anon;
grant execute on function "app_private"."get_commission_statement"(uuid) to authenticated, service_role;

-- An organization's statements, newest first. filters is { seller (a value or a
-- list), status (a value or a list), sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749). Needs commissions.read;
-- without it a member sees their own.
create or replace function "app_private"."list_commission_statements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_statements.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_statements.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('endsOn', 'createdAt', 'total') then
    raise exception 'sort is one of endsOn, createdAt, total' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" >= (v_after ->> 0)::numeric and ((x."total" > (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" <= (v_after ->> 0)::numeric and ((x."total" < (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_commission_statements"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_commission_statements"(uuid, jsonb) to authenticated, service_role;

-- An organization's accrued commissions, newest first. filters is { seller (a
-- value or a list), status (a value or a list), sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749). Needs
-- commissions.read; without it a member sees their own.
create or replace function "app_private"."list_commissions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commissions.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commissions.tenant is not null and coalesce(better_supabase.can('tenant', list_commissions.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('occurredOn', 'createdAt', 'amount') then
    raise exception 'sort is one of occurredOn, createdAt, amount' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" >= (v_after ->> 0)::numeric and ((x."amount" > (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" <= (v_after ->> 0)::numeric and ((x."amount" < (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_commissions"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_commissions"(uuid, jsonb) to authenticated, service_role;

-- An organization's plans and the assignments of each, newest first. filters
-- is { archived, sort, direction, facet, count, limit, after, paged,
-- total, totalCap } (ADR 0749). Needs commissions.read.
create or replace function "app_private"."list_commission_plans"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_plans.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_plans.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_plans.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "app_private"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name') then
    raise exception 'sort is one of createdAt, name' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "app_private"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "app_private"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "app_private"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "app_private"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "app_private"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "app_private"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name" <= (v_after ->> 0)::text and ((x."name" < (v_after ->> 0)::text) or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_commission_plans"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_commission_plans"(uuid, jsonb) to authenticated, service_role;

-- What payroll adds for commissions: one line per seller and currency with
-- the total of the finalized and paid statements that end from from_date to
-- to_date. A payroll run reads it as the service role, or as a member with
-- commissions.read; payroll-export does not collect it by itself. amount is
-- in minor units, as text.
create or replace function "app_private"."commission_payroll_lines"(tenant uuid, from_date date, to_date date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (commission_payroll_lines.tenant is not null and coalesce(better_supabase.can('tenant', commission_payroll_lines.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('userId', y.seller, 'currency', y.currency, 'amount', y.amount::text, 'statementIds', y.ids) order by y.seller, y.currency)
    from (
      select x."seller_id" as seller, x."currency" as currency, sum(x."total") as amount, jsonb_agg(x."id" order by x."ends_on") as ids
      from "app_private"."commission_statements" x
      where x."tenant_id" = commission_payroll_lines.tenant and x."status" in ('finalized', 'paid')
        and x."ends_on" between commission_payroll_lines.from_date and commission_payroll_lines.to_date and x."total" > 0
      group by x."seller_id", x."currency"
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."commission_payroll_lines"(uuid, date, date) from public, anon;
grant execute on function "app_private"."commission_payroll_lines"(uuid, date, date) to authenticated, service_role;

-- The period engine's close step for a commission period (ADR 0197): builds
-- and finalizes every seller's statement for the range, so a closed period
-- has no accrued commission outside a locked statement.
create or replace function "app_private"."commission_close_range"(tenant uuid, starts_on date, ends_on date)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row record;
  v_id uuid;
begin
  for v_row in
    select distinct x."seller_id" as seller, x."currency" as currency from "app_private"."commissions" x
    where x."tenant_id" = commission_close_range.tenant and x."status" = 'accrued' and x."statement_id" is null
      and x."occurred_on" between commission_close_range.starts_on and commission_close_range.ends_on
  loop
    perform "app_private"."commission_statement_build"(commission_close_range.tenant, v_row.seller, v_row.currency, commission_close_range.starts_on, commission_close_range.ends_on);
  end loop;
  for v_id in
    select x."id" from "app_private"."commission_statements" x
    where x."tenant_id" = commission_close_range.tenant and x."status" = 'open'
      and x."starts_on" >= commission_close_range.starts_on and x."ends_on" <= commission_close_range.ends_on
  loop
    perform "app_private"."commission_statement_finalize"(v_id);
  end loop;
end;
$$;
revoke execute on function "app_private"."commission_close_range"(uuid, date, date) from public, anon, authenticated;
grant execute on function "app_private"."commission_close_range"(uuid, date, date) to service_role;

-- Keeps a plan's current terms as a version. bump moves the plan to its next
-- version first. Only functions of this schema call it.
create or replace function "app_private"."commission_plan_version"(plan_id uuid, bump boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if commission_plan_version.bump then
    update "app_private"."commission_plans" x set "version" = x."version" + 1 where x."id" = commission_plan_version.plan_id;
  end if;
  insert into "app_private"."commission_plan_versions" ("tenant_id", "plan_id", "version", "name", "kind", "rate_bps", "tiers", "clawback_days")
  select x."tenant_id", x."id", x."version", x."name", x."kind", x."rate_bps", x."tiers", x."clawback_days"
  from "app_private"."commission_plans" x where x."id" = commission_plan_version.plan_id
    and not exists (select 1 from "app_private"."commission_plan_versions" y where y."plan_id" = x."id" and y."version" = x."version");
end;
$$;
revoke execute on function "app_private"."commission_plan_version"(uuid, boolean) from public, anon, authenticated;

-- Sets how many days after a sale a cancellation takes the commission back,
-- or null for no clawback. It is a new version of the plan: commissions
-- already accrued keep the version that priced them. Needs commissions.manage.
create or replace function "app_private"."set_commission_plan_clawback"(plan_id uuid, clawback_days integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "app_private"."commission_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_plan from "app_private"."commission_plans" x where x."id" = set_commission_plan_clawback.plan_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if set_commission_plan_clawback.clawback_days is not null and set_commission_plan_clawback.clawback_days not between 1 and 3650 then
    raise exception 'clawback_days is from 1 to 3650, or null for none' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  update "app_private"."commission_plans" x set "clawback_days" = set_commission_plan_clawback.clawback_days, "updated_at" = now()
    where x."id" = v_plan."id";
  perform "app_private"."commission_plan_version"(v_plan."id", true);
  select * into v_plan from "app_private"."commission_plans" x where x."id" = v_plan."id";
  return jsonb_build_object('id', v_plan."id", 'version', v_plan."version", 'clawbackDays', v_plan."clawback_days");
end;
$$;
revoke execute on function "app_private"."set_commission_plan_clawback"(uuid, integer) from public, anon;
grant execute on function "app_private"."set_commission_plan_clawback"(uuid, integer) to authenticated, service_role;

-- The versions of a plan, newest first.
create or replace function "app_private"."list_commission_plan_versions"(plan_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "app_private"."commission_plans" x where x."id" = list_commission_plan_versions.plan_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('version', y."version", 'name', y."name", 'kind', y."kind", 'rateBps', y."rate_bps", 'tiers', y."tiers", 'clawbackDays', y."clawback_days", 'createdAt', y."created_at") order by y."version" desc)
    from "app_private"."commission_plan_versions" y where y."plan_id" = list_commission_plan_versions.plan_id), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_commission_plan_versions"(uuid) from public, anon;
grant execute on function "app_private"."list_commission_plan_versions"(uuid) to authenticated, service_role;

-- Creates a payout plan, or changes the one with plan_id: hold_days is how
-- many days after a sale its commission can go on a statement. Needs
-- commissions.manage.
create or replace function "app_private"."upsert_commission_payout_plan"(tenant uuid, name text, hold_days integer, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."commission_payout_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_payout_plan.name), '') is null or length(trim(upsert_commission_payout_plan.name)) > 200
    or upsert_commission_payout_plan.hold_days is null or upsert_commission_payout_plan.hold_days not between 0 and 3650 then
    raise exception 'a payout plan needs a name and hold_days from 0 to 3650' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_payout_plan.plan_id is null then
    insert into "app_private"."commission_payout_plans" ("tenant_id", "name", "hold_days", "archived_at")
    values (upsert_commission_payout_plan.tenant, trim(upsert_commission_payout_plan.name), upsert_commission_payout_plan.hold_days, case when upsert_commission_payout_plan.archived then now() end)
    returning * into v_row;
  else
    update "app_private"."commission_payout_plans" x set "name" = trim(upsert_commission_payout_plan.name), "hold_days" = upsert_commission_payout_plan.hold_days,
      "archived_at" = case when upsert_commission_payout_plan.archived then coalesce(x."archived_at", now()) end, "updated_at" = now()
    where x."id" = upsert_commission_payout_plan.plan_id and x."tenant_id" = upsert_commission_payout_plan.tenant
    returning * into v_row;
    if not found then
      raise exception 'no such payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'holdDays', v_row."hold_days", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) from public, anon;
grant execute on function "app_private"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a payout plan from starts_on until ends_on. Needs
-- commissions.manage.
create or replace function "app_private"."assign_commission_payout_plan"(tenant uuid, plan_id uuid, seller_id uuid, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."commission_payout_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_payout_plan.seller_id is null
    or (assign_commission_payout_plan.ends_on is not null and assign_commission_payout_plan.ends_on < coalesce(assign_commission_payout_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "app_private"."commission_payout_plans" x
    where x."id" = assign_commission_payout_plan.plan_id and x."tenant_id" = assign_commission_payout_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "app_private"."commission_payout_assignments" ("tenant_id", "plan_id", "seller_id", "starts_on", "ends_on")
  values (assign_commission_payout_plan.tenant, assign_commission_payout_plan.plan_id, assign_commission_payout_plan.seller_id,
    coalesce(assign_commission_payout_plan.starts_on, current_date), assign_commission_payout_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on");
end;
$$;
revoke execute on function "app_private"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) from public, anon;
grant execute on function "app_private"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) to authenticated, service_role;

-- The hold in days a seller's payout plan gives a sale on a date; 0 without one.
create or replace function "app_private"."commission_payout_hold"(tenant uuid, seller_id uuid, on_date date)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select y."hold_days" from "app_private"."commission_payout_assignments" x
    join "app_private"."commission_payout_plans" y on y."id" = x."plan_id" and y."archived_at" is null
    where x."tenant_id" = commission_payout_hold.tenant and x."seller_id" = commission_payout_hold.seller_id
      and x."starts_on" <= commission_payout_hold.on_date and (x."ends_on" is null or x."ends_on" >= commission_payout_hold.on_date)
    order by x."starts_on" desc, x."created_at" desc
    limit 1
  ), 0)
$$;
revoke execute on function "app_private"."commission_payout_hold"(uuid, uuid, date) from public, anon, authenticated;
grant execute on function "app_private"."commission_payout_hold"(uuid, uuid, date) to service_role;

-- Takes back the commissions earned on a record that was cancelled inside the
-- clawback term of the plan version that priced them: cancelled_on (default
-- today) is at most clawback_days after the sale. A commission that is not on
-- a finalized or paid statement is reversed. One that is on one is reversed on
-- the ledger and its amount comes off the seller's next statement. Calling it
-- again changes nothing. Returns the clawbacks. Needs commissions.manage.
-- @bsb-human-only
create or replace function "app_private"."clawback_commissions"(tenant uuid, source_type text, source_id text, cancelled_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "app_private"."commissions";
  v_claw "app_private"."commission_clawbacks";
  v_on date := coalesce(clawback_commissions.cancelled_on, current_date);
  v_days integer;
  v_status text;
  v_tx uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (clawback_commissions.tenant is not null and coalesce(better_supabase.can('tenant', clawback_commissions.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to claw back commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  for v_entry in
    select * from "app_private"."commissions" x
    where x."tenant_id" = clawback_commissions.tenant and x."source_type" = clawback_commissions.source_type
      and x."source_id" = clawback_commissions.source_id and x."status" = 'accrued'
    order by x."created_at", x."id"
    for update
  loop
    select coalesce(y."clawback_days", null) into v_days from "app_private"."commission_plan_versions" y
      where y."plan_id" = v_entry."plan_id" and y."version" = coalesce(v_entry."plan_version", 1);
    if not found then
      select x."clawback_days" into v_days from "app_private"."commission_plans" x where x."id" = v_entry."plan_id";
    end if;
    continue when v_days is null or v_on > v_entry."occurred_on" + v_days;
    v_status := null;
    if v_entry."statement_id" is not null then
      select y."status" into v_status from "app_private"."commission_statements" y where y."id" = v_entry."statement_id";
    end if;
    if v_status is null or v_status = 'open' then
      perform "app_private"."reverse_commission"(v_entry."id", coalesce(clawback_commissions.reason, 'Clawback after a cancellation'));
      insert into "app_private"."commission_clawbacks" ("tenant_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status")
      values (v_entry."tenant_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'reversed')
      returning * into v_claw;
    else
      v_tx := "better_supabase"."ledger_post"(v_entry."tenant_id", 'commission.clawback',
        (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
          from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
        'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(clawback_commissions.reason), ''),
        'commission-clawback:' || v_entry."id"::text, null,
        jsonb_build_object('clawback', true, 'reason', nullif(trim(clawback_commissions.reason), '')),
        v_entry."ledger_transaction_id");
      insert into "app_private"."commission_clawbacks" ("tenant_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status", "ledger_transaction_id")
      values (v_entry."tenant_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'netted', v_tx)
      returning * into v_claw;
    end if;
    null;
    v_out := v_out || jsonb_build_object('id', v_claw."id", 'organizationId', v_claw."tenant_id", 'commissionId', v_claw."commission_id", 'sellerId', v_claw."seller_id", 'amount', v_claw."amount"::text, 'currency', v_claw."currency", 'cancelledOn', v_claw."cancelled_on", 'reason', v_claw."reason", 'status', v_claw."status", 'statementId', v_claw."statement_id", 'createdAt', v_claw."created_at");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "app_private"."clawback_commissions"(uuid, text, text, date, text) from public, anon;
grant execute on function "app_private"."clawback_commissions"(uuid, text, text, date, text) to authenticated, service_role;

-- The clawbacks of an organization, newest first; a seller sees their own.
create or replace function "app_private"."list_commission_clawbacks"(tenant uuid, seller_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_clawbacks.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_clawbacks.tenant, 'commissions.read'), false)));
begin
  if not v_all and (list_commission_clawbacks.seller_id is distinct from auth.uid()) then
    raise exception 'not allowed to read commission clawbacks' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', z."id", 'organizationId', z."tenant_id", 'commissionId', z."commission_id", 'sellerId', z."seller_id", 'amount', z."amount"::text, 'currency', z."currency", 'cancelledOn', z."cancelled_on", 'reason', z."reason", 'status', z."status", 'statementId', z."statement_id", 'createdAt', z."created_at") order by z."created_at" desc, z."id") from "app_private"."commission_clawbacks" z
    where z."tenant_id" = list_commission_clawbacks.tenant
      and (list_commission_clawbacks.seller_id is null or z."seller_id" = list_commission_clawbacks.seller_id)
      and (v_all or z."seller_id" = auth.uid())), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_commission_clawbacks"(uuid, uuid) from public, anon;
grant execute on function "app_private"."list_commission_clawbacks"(uuid, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."commission_plans" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."commission_plans" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."commission_plans" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."commission_plans" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."commission_plan_versions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."commission_plan_versions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."commission_plan_versions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."commission_plan_versions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."commission_payout_plans" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."commission_payout_plans" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."commission_payout_plans" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."commission_payout_plans" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."commission_payout_assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."commission_payout_assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."commission_payout_assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."commission_payout_assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."commission_clawbacks" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."commission_clawbacks" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."commission_clawbacks" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."commission_clawbacks" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."commission_assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."commission_assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."commission_assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."commission_assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."commissions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."commissions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."commissions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."commissions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."commission_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."commission_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."commission_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."commission_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."commission_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."commission_payout_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block-data commissions
-- @bsb-hash sha256:817e70daac986addaf1de50e6c6a05c808ddf586ef2f8008e6c6dc9ddf58053e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('commissions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block commissions@1 managed
-- @bsb-hash sha256:fcd1346620bdbf7f55e5aac2224da98397be01fbf2e9d4667d91d660a86bebe6
-- Commission plans (flat or marginal tiers) assigned to sellers, commissions accrued on the ledger from paid records, statements per period with a payout, and the lines payroll adds.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Commission plans (flat rate or marginal tiers), their assignments to sellers,
-- the commissions accrued from paid records and the statements that collect
-- a seller's commissions per period. Amounts are bigint minor units.
create table "better_supabase"."commission_plans" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_commission_plans_name_check check (length("name") >= 1 and length("name") <= 200),
  "kind" text not null constraint bsb_commission_plans_kind_check check ("kind" in ('flat', 'tiered')),
  -- A flat plan's rate in basis points (100 is 1%).
  "rate_bps" integer constraint bsb_commission_plans_rate_bps_check check ("rate_bps" >= 0 and "rate_bps" <= 10000),
  -- A tiered plan's marginal tiers: [{ "upTo": 100000, "bps": 500 }, { "upTo": null, "bps": 800 }].
  "tiers" jsonb constraint bsb_commission_plans_tiers_check check ("tiers" is null or jsonb_typeof("tiers") = 'array'),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_commission_plans_check check (("kind" = 'flat' and "rate_bps" is not null and "tiers" is null)
    or ("kind" = 'tiered' and "rate_bps" is null and "tiers" is not null))
);
create index "commission_plans_tenant_idx" on "better_supabase"."commission_plans" ("tenant_id", "created_at" desc, "id" desc);
alter table "better_supabase"."commission_plans" enable row level security;
revoke all on "better_supabase"."commission_plans" from public, anon, authenticated;
grant select on "better_supabase"."commission_plans" to authenticated;
grant all on "better_supabase"."commission_plans" to service_role;
create policy bsb_commission_plans_read on "better_supabase"."commission_plans"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

create table "better_supabase"."commission_assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  -- A plan for one record, such as a customer, over the seller's own plan.
  "subject_type" text,
  "subject_id" text,
  "starts_on" date not null default current_date,
  "ends_on" date,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_assignments_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_commission_assignments_check1 check ("ends_on" is null or "ends_on" >= "starts_on"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_assignments_plan_idx" on "better_supabase"."commission_assignments" ("tenant_id", "plan_id");
create index "commission_assignments_plan_lookup_idx" on "better_supabase"."commission_assignments" ("plan_id");
create index "commission_assignments_seller_idx" on "better_supabase"."commission_assignments" ("tenant_id", "seller_id", "starts_on" desc);
alter table "better_supabase"."commission_assignments" enable row level security;
revoke all on "better_supabase"."commission_assignments" from public, anon, authenticated;
grant select on "better_supabase"."commission_assignments" to authenticated;
grant all on "better_supabase"."commission_assignments" to service_role;
create policy bsb_commission_assignments_read on "better_supabase"."commission_assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

create table "better_supabase"."commission_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "seller_id" uuid not null,
  "currency" text not null constraint bsb_commission_statements_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "starts_on" date not null,
  "ends_on" date not null,
  "status" text not null default 'open' constraint bsb_commission_statements_status_check check ("status" in ('open', 'finalized', 'paid')),
  "total" bigint not null default 0,
  -- The ledger transaction that paid the statement out.
  "ledger_transaction_id" uuid,
  "finalized_at" timestamptz,
  "paid_at" timestamptz,
  "paid_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_statements_check check ("ends_on" >= "starts_on"),
  unique ("tenant_id", "id"),
  unique ("tenant_id", "seller_id", "currency", "starts_on")
);
create index "commission_statements_range_idx" on "better_supabase"."commission_statements" ("tenant_id", "ends_on", "status");
alter table "better_supabase"."commission_statements" enable row level security;
revoke all on "better_supabase"."commission_statements" from public, anon, authenticated;
grant select on "better_supabase"."commission_statements" to authenticated;
grant all on "better_supabase"."commission_statements" to service_role;
create policy bsb_commission_statements_read on "better_supabase"."commission_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

create table "better_supabase"."commissions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  -- The record the commission was earned on, such as invoices and its id.
  "source_type" text not null constraint bsb_commissions_source_type_check check (length("source_type") >= 1 and length("source_type") <= 100),
  "source_id" text not null constraint bsb_commissions_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200),
  -- What the percentage was taken of, and what it came to, in minor units.
  "basis" bigint not null constraint bsb_commissions_basis_check check ("basis" > 0),
  "amount" bigint not null constraint bsb_commissions_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_commissions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "occurred_on" date not null,
  "status" text not null default 'accrued' constraint bsb_commissions_status_check check ("status" in ('accrued', 'reversed')),
  "statement_id" uuid,
  "ledger_transaction_id" uuid,
  "reversed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "source_type", "source_id", "seller_id"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_plans" ("tenant_id", "id") on delete no action,
  foreign key ("tenant_id", "statement_id") references "better_supabase"."commission_statements" ("tenant_id", "id") on delete no action
);
create index "commissions_seller_idx" on "better_supabase"."commissions" ("tenant_id", "seller_id", "currency", "occurred_on");
create index "commissions_statement_idx" on "better_supabase"."commissions" ("tenant_id", "statement_id");
create index "commissions_statement_lookup_idx" on "better_supabase"."commissions" ("statement_id", "status") where "statement_id" is not null;
create index "commissions_plan_idx" on "better_supabase"."commissions" ("tenant_id", "plan_id");
alter table "better_supabase"."commissions" enable row level security;
revoke all on "better_supabase"."commissions" from public, anon, authenticated;
grant select on "better_supabase"."commissions" to authenticated;
grant all on "better_supabase"."commissions" to service_role;
create policy bsb_commissions_read on "better_supabase"."commissions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- Versioned plans: every change of a plan keeps the version it replaced.
-- clawback_days is how long after the sale a cancellation takes the
-- commission back. payable_on is when a commission can go on a statement:
-- the sale's date plus the seller's payout plan hold. plan_version is the
-- plan version that priced a commission.
alter table "better_supabase"."commission_plans" add column "clawback_days" integer constraint bsb_commission_plans_clawback_days_check check ("clawback_days" is null or "clawback_days" >= 1 and "clawback_days" <= 3650);
alter table "better_supabase"."commission_plans" add column "version" integer not null default 1;
alter table "better_supabase"."commissions" add column "payable_on" date;
alter table "better_supabase"."commissions" add column "plan_version" integer;

create table "better_supabase"."commission_plan_versions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "version" integer not null constraint bsb_commission_plan_versions_version_check check ("version" > 0),
  "name" text not null,
  "kind" text not null,
  "rate_bps" integer,
  "tiers" jsonb,
  "clawback_days" integer,
  "created_at" timestamptz not null default now(),
  unique ("plan_id", "version"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_plan_versions_tenant_idx" on "better_supabase"."commission_plan_versions" ("tenant_id", "plan_id");
alter table "better_supabase"."commission_plan_versions" enable row level security;
revoke all on "better_supabase"."commission_plan_versions" from public, anon, authenticated;
grant select on "better_supabase"."commission_plan_versions" to authenticated;
grant all on "better_supabase"."commission_plan_versions" to service_role;
create policy bsb_commission_plan_versions_read on "better_supabase"."commission_plan_versions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

-- Payout plans say when an earned commission can be paid out: hold_days after
-- the sale. They are assigned to sellers apart from the plans that earn.
create table "better_supabase"."commission_payout_plans" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_commission_payout_plans_name_check check (length("name") >= 1 and length("name") <= 200),
  "hold_days" integer not null constraint bsb_commission_payout_plans_hold_days_check check ("hold_days" >= 0 and "hold_days" <= 3650),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "commission_payout_plans_tenant_idx" on "better_supabase"."commission_payout_plans" ("tenant_id", "created_at" desc);
alter table "better_supabase"."commission_payout_plans" enable row level security;
revoke all on "better_supabase"."commission_payout_plans" from public, anon, authenticated;
grant select on "better_supabase"."commission_payout_plans" to authenticated;
grant all on "better_supabase"."commission_payout_plans" to service_role;
create policy bsb_commission_payout_plans_read on "better_supabase"."commission_payout_plans"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

create table "better_supabase"."commission_payout_assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  "starts_on" date not null default current_date,
  "ends_on" date,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_payout_assignments_check check ("ends_on" is null or "ends_on" >= "starts_on"),
  foreign key ("tenant_id", "plan_id") references "better_supabase"."commission_payout_plans" ("tenant_id", "id") on delete cascade
);
create index "commission_payout_assignments_seller_idx" on "better_supabase"."commission_payout_assignments" ("tenant_id", "seller_id", "starts_on" desc);
create index "commission_payout_assignments_plan_idx" on "better_supabase"."commission_payout_assignments" ("tenant_id", "plan_id");
alter table "better_supabase"."commission_payout_assignments" enable row level security;
revoke all on "better_supabase"."commission_payout_assignments" from public, anon, authenticated;
grant select on "better_supabase"."commission_payout_assignments" to authenticated;
grant all on "better_supabase"."commission_payout_assignments" to service_role;
create policy bsb_commission_payout_assignments_read on "better_supabase"."commission_payout_assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission taken back after the sale was cancelled inside the plan's
-- clawback term. reversed: the commission was still open and is reversed.
-- netted: it was already on a finalized or paid statement, so the amount comes
-- off the seller's next statement. applied: that statement took it.
create table "better_supabase"."commission_clawbacks" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "commission_id" uuid not null unique references "better_supabase"."commissions" ("id") on delete no action,
  "seller_id" uuid not null,
  "amount" bigint not null constraint bsb_commission_clawbacks_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_commission_clawbacks_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "cancelled_on" date not null,
  "reason" text constraint bsb_commission_clawbacks_reason_check check ("reason" is null or length("reason") <= 500),
  "status" text not null constraint bsb_commission_clawbacks_status_check check ("status" in ('reversed', 'netted', 'applied')),
  "statement_id" uuid,
  "ledger_transaction_id" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "statement_id") references "better_supabase"."commission_statements" ("tenant_id", "id") on delete no action
);
create index "commission_clawbacks_seller_idx" on "better_supabase"."commission_clawbacks" ("tenant_id", "seller_id", "currency", "status");
create index "commission_clawbacks_statement_idx" on "better_supabase"."commission_clawbacks" ("tenant_id", "statement_id");
alter table "better_supabase"."commission_clawbacks" enable row level security;
revoke all on "better_supabase"."commission_clawbacks" from public, anon, authenticated;
grant select on "better_supabase"."commission_clawbacks" to authenticated;
grant all on "better_supabase"."commission_clawbacks" to service_role;
create policy bsb_commission_clawbacks_read on "better_supabase"."commission_clawbacks"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission as a bigint of minor units. A flat plan takes rate_bps of the
-- basis. A tiered plan takes each tier's bps of the part of the seller's
-- cumulative basis inside the tier, so prior is what the seller sold earlier
-- in the same month. The tiers are marginal and the last one has no upTo.
create or replace function "better_supabase"."commission_amount"(kind text, rate_bps integer, tiers jsonb, prior bigint, basis bigint)
returns bigint
language plpgsql
immutable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tier jsonb;
  v_lower numeric := 0;
  v_upper numeric;
  v_before numeric := 0;
  v_after numeric := 0;
begin
  if commission_amount.kind = 'flat' then
    return round(commission_amount.basis * commission_amount.rate_bps / 10000.0)::bigint;
  end if;
  for v_tier in
    select t.value from jsonb_array_elements(commission_amount.tiers) with ordinality as t(value, n) order by t.n
  loop
    v_upper := (v_tier ->> 'upTo')::numeric;
    v_before := v_before + greatest(0, least(coalesce(v_upper, commission_amount.prior), commission_amount.prior) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    v_after := v_after + greatest(0, least(coalesce(v_upper, commission_amount.prior + commission_amount.basis), commission_amount.prior + commission_amount.basis) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    exit when v_upper is null;
    v_lower := v_upper;
  end loop;
  return round(v_after)::bigint - round(v_before)::bigint;
end;
$$;
revoke execute on function "better_supabase"."commission_amount"(text, integer, jsonb, bigint, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_amount"(text, integer, jsonb, bigint, bigint) to service_role;

-- Whether tiers is a list of { upTo, bps } with rising upTo values and one
-- last tier without upTo.
create or replace function "better_supabase"."commission_tiers_valid"(tiers jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_tier jsonb;
  v_last numeric := 0;
  v_count integer;
  v_n integer := 0;
begin
  if jsonb_typeof(commission_tiers_valid.tiers) is distinct from 'array' then
    return false;
  end if;
  v_count := jsonb_array_length(commission_tiers_valid.tiers);
  if v_count = 0 or v_count > 50 then
    return false;
  end if;
  for v_tier in select t.value from jsonb_array_elements(commission_tiers_valid.tiers) with ordinality as t(value, n) order by t.n loop
    v_n := v_n + 1;
    if jsonb_typeof(v_tier) is distinct from 'object'
      or coalesce(v_tier ->> 'bps', '') !~ '^[0-9]{1,5}$' or (v_tier ->> 'bps')::integer > 10000 then
      return false;
    end if;
    if v_tier ->> 'upTo' is null then
      return v_n = v_count;
    end if;
    if v_tier ->> 'upTo' !~ '^[0-9]{1,18}$' or (v_tier ->> 'upTo')::numeric <= v_last then
      return false;
    end if;
    v_last := (v_tier ->> 'upTo')::numeric;
  end loop;
  return false;
end;
$$;
revoke execute on function "better_supabase"."commission_tiers_valid"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_tiers_valid"(jsonb) to service_role;

-- Creates a plan, or changes the one with plan_id. A flat plan sets rate_bps, a
-- tiered plan sets tiers. archived hides a plan from new assignments. Needs
-- commissions.manage.
create or replace function "better_supabase"."upsert_commission_plan"(tenant uuid, name text, kind text, rate_bps integer default null, tiers jsonb default null, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."commission_plans";
  v_created boolean := upsert_commission_plan.plan_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_plan.name), '') is null or length(trim(upsert_commission_plan.name)) > 200 then
    raise exception 'a plan needs a name of at most 200 characters' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_plan.kind = 'flat' then
    if upsert_commission_plan.rate_bps is null or upsert_commission_plan.rate_bps not between 0 and 10000 or upsert_commission_plan.tiers is not null then
      raise exception 'a flat plan takes rate_bps from 0 to 10000 and no tiers' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  elsif upsert_commission_plan.kind = 'tiered' then
    if upsert_commission_plan.rate_bps is not null or not "better_supabase"."commission_tiers_valid"(upsert_commission_plan.tiers) then
      raise exception 'a tiered plan takes rising { upTo, bps } tiers with a last tier that has no upTo' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  else
    raise exception 'a plan is flat or tiered' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_created then
    insert into "better_supabase"."commission_plans" ("tenant_id", "name", "kind", "rate_bps", "tiers", "archived_at")
    values (upsert_commission_plan.tenant, trim(upsert_commission_plan.name), upsert_commission_plan.kind, upsert_commission_plan.rate_bps, upsert_commission_plan.tiers,
      case when upsert_commission_plan.archived then now() end)
    returning * into v_plan;
    perform "better_supabase"."commission_plan_version"(v_plan."id", false);
    null;
  else
    update "better_supabase"."commission_plans" x set "name" = trim(upsert_commission_plan.name), "kind" = upsert_commission_plan.kind,
      "rate_bps" = upsert_commission_plan.rate_bps, "tiers" = upsert_commission_plan.tiers,
      "archived_at" = case when upsert_commission_plan.archived then coalesce(x."archived_at", now()) end,
      "updated_at" = now()
    where x."id" = upsert_commission_plan.plan_id and x."tenant_id" = upsert_commission_plan.tenant
    returning * into v_plan;
    if not found then
      raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
    perform "better_supabase"."commission_plan_version"(v_plan."id", true);
    select * into v_plan from "better_supabase"."commission_plans" x where x."id" = v_plan."id";
    null;
  end if;
  return jsonb_build_object('id', v_plan."id", 'organizationId', v_plan."tenant_id", 'name', v_plan."name", 'kind', v_plan."kind", 'rateBps', v_plan."rate_bps", 'tiers', v_plan."tiers", 'archivedAt', v_plan."archived_at", 'createdAt', v_plan."created_at", 'updatedAt', v_plan."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a plan from starts_on until ends_on. With a subject the
-- plan applies to sales on that record only, and wins over the seller's own
-- plan. Needs commissions.manage.
create or replace function "better_supabase"."assign_commission_plan"(tenant uuid, plan_id uuid, seller_id uuid, subject_type text default null, subject_id text default null, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_plan.seller_id is null or (assign_commission_plan.subject_type is null) <> (assign_commission_plan.subject_id is null)
    or (assign_commission_plan.ends_on is not null and assign_commission_plan.ends_on < coalesce(assign_commission_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller, a subject with both parts and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."commission_plans" x
    where x."id" = assign_commission_plan.plan_id and x."tenant_id" = assign_commission_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."commission_assignments" ("tenant_id", "plan_id", "seller_id", "subject_type", "subject_id", "starts_on", "ends_on")
  values (assign_commission_plan.tenant, assign_commission_plan.plan_id, assign_commission_plan.seller_id, assign_commission_plan.subject_type,
    assign_commission_plan.subject_id, coalesce(assign_commission_plan.starts_on, current_date), assign_commission_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) from public, anon;
grant execute on function "better_supabase"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) to authenticated, service_role;

-- Ends an assignment today. Needs commissions.manage.
create or replace function "better_supabase"."end_commission_assignment"(assignment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."commission_assignments" x where x."id" = end_commission_assignment.assignment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such assignment' using errcode = 'P0002', hint = 'COMMISSION_ASSIGNMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  update "better_supabase"."commission_assignments" x set "ends_on" = greatest(current_date, x."starts_on")
  where x."id" = v_row."id" and (x."ends_on" is null or x."ends_on" > current_date)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."end_commission_assignment"(uuid) from public, anon;
grant execute on function "better_supabase"."end_commission_assignment"(uuid) to authenticated, service_role;

-- The plan that applies to a seller on a date: the one assigned for the
-- subject, else the seller's own. Null when the seller has none.
create or replace function "better_supabase"."commission_plan_for"(tenant uuid, seller_id uuid, subject_type text, subject_id text, on_date date)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."plan_id" from "better_supabase"."commission_assignments" x
  join "better_supabase"."commission_plans" y on y."id" = x."plan_id" and y."archived_at" is null
  where x."tenant_id" = commission_plan_for.tenant and x."seller_id" = commission_plan_for.seller_id
    and x."starts_on" <= commission_plan_for.on_date and (x."ends_on" is null or x."ends_on" >= commission_plan_for.on_date)
    and (x."subject_type" is null or (x."subject_type" = commission_plan_for.subject_type and x."subject_id" = commission_plan_for.subject_id))
  order by (x."subject_type" is not null) desc, x."starts_on" desc, x."created_at" desc
  limit 1
$$;
revoke execute on function "better_supabase"."commission_plan_for"(uuid, uuid, text, text, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_plan_for"(uuid, uuid, text, text, date) to service_role;

-- Accrues a commission without checking the caller: the invoice trigger and
-- accrue_commission call it. It returns the earlier commission of the same
-- seller on the same record, or null when the seller has no plan or the
-- commission rounds to nothing. The ledger moves the amount from the
-- commission expense account to the seller's payable account.
create or replace function "better_supabase"."commission_accrue"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_plan "better_supabase"."commission_plans";
  v_on date := coalesce(commission_accrue.occurred_on, current_date);
  v_currency text := upper(commission_accrue.currency);
  v_prior bigint;
  v_amount bigint;
  v_tx uuid;
  v_kind text;
  v_rate integer;
  v_tiers jsonb;
  v_version integer;
begin
  if commission_accrue.seller_id is null or nullif(trim(commission_accrue.source_type), '') is null
    or nullif(trim(commission_accrue.source_id), '') is null or coalesce(commission_accrue.basis, 0) <= 0
    or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a commission needs a seller, a source, a positive basis and a currency code' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(commission_accrue.tenant::text || commission_accrue.seller_id::text, 0));
  select * into v_entry from "better_supabase"."commissions" x
  where x."tenant_id" = commission_accrue.tenant and x."source_type" = commission_accrue.source_type
    and x."source_id" = commission_accrue.source_id and x."seller_id" = commission_accrue.seller_id;
  if found then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  select y.* into v_plan from "better_supabase"."commission_plans" y
  where y."id" = "better_supabase"."commission_plan_for"(commission_accrue.tenant, commission_accrue.seller_id, commission_accrue.subject_type, commission_accrue.subject_id, v_on);
  if not found then
    return null;
  end if;
  select coalesce(sum(x."basis"), 0) into v_prior from "better_supabase"."commissions" x
  where x."tenant_id" = commission_accrue.tenant and x."seller_id" = commission_accrue.seller_id
    and x."plan_id" = v_plan."id" and x."currency" = v_currency and x."status" = 'accrued'
    and date_trunc('month', x."occurred_on"::timestamp) = date_trunc('month', v_on::timestamp);
  -- The plan version in force on the sale's date prices it; a sale dated
  -- before the first version takes the first.
  select y."version", y."kind", y."rate_bps", y."tiers"
    into v_version, v_kind, v_rate, v_tiers
    from "better_supabase"."commission_plan_versions" y
    where y."plan_id" = v_plan."id" and y."created_at"::date <= v_on
    order by y."version" desc limit 1;
  if v_version is null then
    select y."version", y."kind", y."rate_bps", y."tiers"
      into v_version, v_kind, v_rate, v_tiers
      from "better_supabase"."commission_plan_versions" y
      where y."plan_id" = v_plan."id"
      order by y."version" limit 1;
  end if;
  if v_version is null then
    v_version := v_plan."version";
    v_kind := v_plan."kind";
    v_rate := v_plan."rate_bps";
    v_tiers := v_plan."tiers";
  end if;
  v_amount := "better_supabase"."commission_amount"(v_kind, v_rate, v_tiers, v_prior, commission_accrue.basis);
  if v_amount <= 0 then
    return null;
  end if;
  v_tx := "better_supabase"."ledger_post"(commission_accrue.tenant, 'commission.accrual',
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'expense', 'commissions:expense:' || v_currency::text, 'Commissions', v_currency::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', (-v_amount)::text),
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'payable', 'commissions:payable:' || commission_accrue.seller_id::text || ':' || v_currency::text, 'Commissions payable', v_currency::text, 0::smallint, null, null, commission_accrue.seller_id, true, 'commissions.read', 'commissions', null), 'amount', v_amount::text)),
    'commissions', commission_accrue.source_type || '/' || commission_accrue.source_id, null,
    'commission:' || commission_accrue.source_type || ':' || commission_accrue.source_id || ':' || commission_accrue.seller_id::text,
    v_on::timestamptz,
    jsonb_build_object('sellerId', commission_accrue.seller_id, 'planId', v_plan."id"));
  insert into "better_supabase"."commissions" ("tenant_id", "plan_id", "seller_id", "source_type", "source_id", "basis", "amount", "currency", "occurred_on", "ledger_transaction_id", "plan_version", "payable_on")
  values (commission_accrue.tenant, v_plan."id", commission_accrue.seller_id, commission_accrue.source_type, commission_accrue.source_id,
    commission_accrue.basis, v_amount, v_currency, v_on, v_tx, v_version, v_on + "better_supabase"."commission_payout_hold"(commission_accrue.tenant, commission_accrue.seller_id, v_on))
  returning * into v_entry;
  null;
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "better_supabase"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) to service_role;

-- Accrues a commission for a seller on a record the app sold, such as an order
-- or a payment the invoice trigger does not see. basis is the amount in minor
-- units the plan takes its percentage of. Calling it again for the same seller
-- and record returns the first commission. Needs commissions.write.
create or replace function "better_supabase"."accrue_commission"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (accrue_commission.tenant is not null and coalesce(better_supabase.can('tenant', accrue_commission.tenant, 'commissions.write'), false))) then
    raise exception 'not allowed to accrue commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "better_supabase"."commission_accrue"(accrue_commission.tenant, accrue_commission.seller_id, accrue_commission.source_type, accrue_commission.source_id,
    accrue_commission.basis, accrue_commission.currency, accrue_commission.occurred_on, accrue_commission.subject_type, accrue_commission.subject_id);
end;
$$;
revoke execute on function "better_supabase"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon;
grant execute on function "better_supabase"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) to authenticated, service_role;

-- Reverses an accrued commission, for example after a refund. The ledger gets
-- the opposite transaction. A commission on a finalized or paid statement
-- can't be reversed. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."reverse_commission"(commission_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_entry from "better_supabase"."commissions" x where x."id" = reverse_commission.commission_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_entry."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission' using errcode = 'P0002', hint = 'COMMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_entry."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to reverse commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_entry."status" = 'reversed' then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  if v_entry."statement_id" is not null then
    select y."status" into v_status from "better_supabase"."commission_statements" y where y."id" = v_entry."statement_id";
    if v_status <> 'open' then
      raise exception 'the commission is on a statement that is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
    end if;
  end if;
  perform "better_supabase"."ledger_post"(v_entry."tenant_id", 'commission.reversal',
    (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
      from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
    'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(reverse_commission.reason), ''),
    'commission-reversal:' || v_entry."id"::text, null,
    jsonb_build_object('reversal', true, 'reason', nullif(trim(reverse_commission.reason), '')),
    v_entry."ledger_transaction_id");
  update "better_supabase"."commissions" x set "status" = 'reversed', "reversed_at" = now()
  where x."id" = v_entry."id" returning * into v_entry;
  if v_entry."statement_id" is not null then
    update "better_supabase"."commission_statements" y set "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = y."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = y."id" and z."status" = 'applied'), 0))
    where y."id" = v_entry."statement_id";
  end if;
  null;
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_commission"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reverse_commission"(uuid, text) to authenticated, service_role;

-- Collects a seller's accrued commissions payable from starts_on to ends_on
-- (the sale's date, or with a payout plan its date plus the hold) that are on
-- no statement into the open statement of that range, takes the seller's
-- pending clawbacks off it, and updates its total. Without checking the caller: build_commission_statement
-- and the period close call it.
create or replace function "better_supabase"."commission_statement_build"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x
  where x."tenant_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."starts_on" = commission_statement_build.starts_on
  for update;
  if found and v_statement."status" <> 'open' then
    raise exception 'the statement of this range is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
  end if;
  if not found then
    insert into "better_supabase"."commission_statements" ("tenant_id", "seller_id", "currency", "starts_on", "ends_on")
    values (commission_statement_build.tenant, commission_statement_build.seller_id, commission_statement_build.currency,
      commission_statement_build.starts_on, commission_statement_build.ends_on)
    returning * into v_statement;
  end if;
  update "better_supabase"."commissions" x set "statement_id" = v_statement."id"
  where x."tenant_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."status" = 'accrued' and x."statement_id" is null
    and coalesce(x."payable_on", x."occurred_on") between commission_statement_build.starts_on and commission_statement_build.ends_on;
  update "better_supabase"."commission_clawbacks" z set "statement_id" = v_statement."id", "status" = 'applied'
  where z."tenant_id" = commission_statement_build.tenant and z."seller_id" = commission_statement_build.seller_id and z."currency" = commission_statement_build.currency and z."status" = 'netted' and z."statement_id" is null;
  update "better_supabase"."commission_statements" x set "ends_on" = commission_statement_build.ends_on, "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id";
  return v_statement."id";
end;
$$;
revoke execute on function "better_supabase"."commission_statement_build"(uuid, uuid, text, date, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_statement_build"(uuid, uuid, text, date, date) to service_role;

-- Builds the statement of one seller and currency for a date range. Calling
-- it again adds commissions accrued since, until the statement is finalized.
-- Needs commissions.manage.
create or replace function "better_supabase"."build_commission_statement"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_statement "better_supabase"."commission_statements";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (build_commission_statement.tenant is not null and coalesce(better_supabase.can('tenant', build_commission_statement.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to build commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if build_commission_statement.seller_id is null or upper(build_commission_statement.currency) !~ '^[A-Z]{3}$'
    or build_commission_statement.starts_on is null or build_commission_statement.ends_on is null
    or build_commission_statement.ends_on < build_commission_statement.starts_on then
    raise exception 'a statement needs a seller, a currency code and a range that ends on or after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  v_id := "better_supabase"."commission_statement_build"(build_commission_statement.tenant, build_commission_statement.seller_id,
    upper(build_commission_statement.currency), build_commission_statement.starts_on, build_commission_statement.ends_on);
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = v_id;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."build_commission_statement"(uuid, uuid, text, date, date) from public, anon;
grant execute on function "better_supabase"."build_commission_statement"(uuid, uuid, text, date, date) to authenticated, service_role;

-- Locks a statement: its commissions can't be reversed afterwards. Without
-- checking the caller; finalize_commission_statement and the period close
-- call it.
create or replace function "better_supabase"."commission_statement_finalize"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = commission_statement_finalize.statement_id for update;
  if not found then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if v_statement."status" <> 'open' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  update "better_supabase"."commission_statements" x set "status" = 'finalized', "finalized_at" = now(), "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id" returning * into v_statement;
  null;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."commission_statement_finalize"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_statement_finalize"(uuid) to service_role;

-- Finalizes an open statement. Finalizing a finalized or paid statement
-- returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."finalize_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."commission_statements" x where x."id" = finalize_commission_statement.statement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to finalize commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "better_supabase"."commission_statement_finalize"(finalize_commission_statement.statement_id);
end;
$$;
revoke execute on function "better_supabase"."finalize_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."finalize_commission_statement"(uuid) to authenticated, service_role;

-- Pays a finalized statement out: the ledger moves the total from the
-- seller's payable account to the commissions paid account. Paying a paid
-- statement returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."pay_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = pay_commission_statement.statement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to pay commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_statement."status" = 'paid' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  if v_statement."status" <> 'finalized' then
    raise exception 'finalize the statement before paying it' using errcode = '55000', hint = 'COMMISSION_STATEMENT_OPEN';
  end if;
  if v_statement."total" > 0 then
    v_tx := "better_supabase"."ledger_post"(v_statement."tenant_id", 'commission.payout',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."tenant_id", 'payable', 'commissions:payable:' || v_statement."seller_id"::text || ':' || v_statement."currency"::text, 'Commissions payable', v_statement."currency"::text, 0::smallint, null, null, v_statement."seller_id", true, 'commissions.read', 'commissions', null), 'amount', (-v_statement."total")::text),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."tenant_id", 'paid', 'commissions:paid:' || v_statement."currency"::text, 'Commissions paid', v_statement."currency"::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', v_statement."total"::text)),
      'commission-statements', v_statement."id"::text, null,
      'commission-statement:' || v_statement."id"::text, null,
      jsonb_build_object('sellerId', v_statement."seller_id"));
  end if;
  update "better_supabase"."commission_statements" x set "status" = 'paid', "paid_at" = now(), "paid_by" = auth.uid(), "ledger_transaction_id" = v_tx
  where x."id" = v_statement."id" returning * into v_statement;
  null;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."pay_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."pay_commission_statement"(uuid) to authenticated, service_role;

-- A statement with its commissions. Needs commissions.read, or the seller's
-- own statement.
create or replace function "better_supabase"."get_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = get_commission_statement.statement_id;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.read'), false))) or v_statement."seller_id" = (select auth.uid())) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at") || jsonb_build_object('entries', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'planId', y."plan_id", 'sellerId', y."seller_id", 'sourceType', y."source_type", 'sourceId', y."source_id", 'basis', y."basis"::text, 'amount', y."amount"::text, 'currency', y."currency", 'occurredOn', y."occurred_on", 'status', y."status", 'statementId', y."statement_id", 'ledgerTransactionId', y."ledger_transaction_id", 'reversedAt', y."reversed_at", 'createdAt', y."created_at") order by y."occurred_on", y."created_at")
    from "better_supabase"."commissions" y where y."statement_id" = v_statement."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."get_commission_statement"(uuid) to authenticated, service_role;

-- An organization's statements, newest first. filters is { seller (a value or a
-- list), status (a value or a list), sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749). Needs commissions.read;
-- without it a member sees their own.
create or replace function "better_supabase"."list_commission_statements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_statements.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_statements.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('endsOn', 'createdAt', 'total') then
    raise exception 'sort is one of endsOn, createdAt, total' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" >= (v_after ->> 0)::numeric and ((x."total" > (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" <= (v_after ->> 0)::numeric and ((x."total" < (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commission_statements"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commission_statements"(uuid, jsonb) to authenticated, service_role;

-- An organization's accrued commissions, newest first. filters is { seller (a
-- value or a list), status (a value or a list), sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749). Needs
-- commissions.read; without it a member sees their own.
create or replace function "better_supabase"."list_commissions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commissions.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commissions.tenant is not null and coalesce(better_supabase.can('tenant', list_commissions.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('occurredOn', 'createdAt', 'amount') then
    raise exception 'sort is one of occurredOn, createdAt, amount' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" >= (v_after ->> 0)::numeric and ((x."amount" > (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" <= (v_after ->> 0)::numeric and ((x."amount" < (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commissions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commissions"(uuid, jsonb) to authenticated, service_role;

-- An organization's plans and the assignments of each, newest first. filters
-- is { archived, sort, direction, facet, count, limit, after, paged,
-- total, totalCap } (ADR 0749). Needs commissions.read.
create or replace function "better_supabase"."list_commission_plans"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_plans.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_plans.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_plans.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name') then
    raise exception 'sort is one of createdAt, name' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name" <= (v_after ->> 0)::text and ((x."name" < (v_after ->> 0)::text) or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commission_plans"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commission_plans"(uuid, jsonb) to authenticated, service_role;

-- What payroll adds for commissions: one line per seller and currency with
-- the total of the finalized and paid statements that end from from_date to
-- to_date. A payroll run reads it as the service role, or as a member with
-- commissions.read; payroll-export does not collect it by itself. amount is
-- in minor units, as text.
create or replace function "better_supabase"."commission_payroll_lines"(tenant uuid, from_date date, to_date date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (commission_payroll_lines.tenant is not null and coalesce(better_supabase.can('tenant', commission_payroll_lines.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('userId', y.seller, 'currency', y.currency, 'amount', y.amount::text, 'statementIds', y.ids) order by y.seller, y.currency)
    from (
      select x."seller_id" as seller, x."currency" as currency, sum(x."total") as amount, jsonb_agg(x."id" order by x."ends_on") as ids
      from "better_supabase"."commission_statements" x
      where x."tenant_id" = commission_payroll_lines.tenant and x."status" in ('finalized', 'paid')
        and x."ends_on" between commission_payroll_lines.from_date and commission_payroll_lines.to_date and x."total" > 0
      group by x."seller_id", x."currency"
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."commission_payroll_lines"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."commission_payroll_lines"(uuid, date, date) to authenticated, service_role;

-- The period engine's close step for a commission period (ADR 0197): builds
-- and finalizes every seller's statement for the range, so a closed period
-- has no accrued commission outside a locked statement.
create or replace function "better_supabase"."commission_close_range"(tenant uuid, starts_on date, ends_on date)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row record;
  v_id uuid;
begin
  for v_row in
    select distinct x."seller_id" as seller, x."currency" as currency from "better_supabase"."commissions" x
    where x."tenant_id" = commission_close_range.tenant and x."status" = 'accrued' and x."statement_id" is null
      and x."occurred_on" between commission_close_range.starts_on and commission_close_range.ends_on
  loop
    perform "better_supabase"."commission_statement_build"(commission_close_range.tenant, v_row.seller, v_row.currency, commission_close_range.starts_on, commission_close_range.ends_on);
  end loop;
  for v_id in
    select x."id" from "better_supabase"."commission_statements" x
    where x."tenant_id" = commission_close_range.tenant and x."status" = 'open'
      and x."starts_on" >= commission_close_range.starts_on and x."ends_on" <= commission_close_range.ends_on
  loop
    perform "better_supabase"."commission_statement_finalize"(v_id);
  end loop;
end;
$$;
revoke execute on function "better_supabase"."commission_close_range"(uuid, date, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_close_range"(uuid, date, date) to service_role;

-- Keeps a plan's current terms as a version. bump moves the plan to its next
-- version first. Only functions of this schema call it.
create or replace function "better_supabase"."commission_plan_version"(plan_id uuid, bump boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if commission_plan_version.bump then
    update "better_supabase"."commission_plans" x set "version" = x."version" + 1 where x."id" = commission_plan_version.plan_id;
  end if;
  insert into "better_supabase"."commission_plan_versions" ("tenant_id", "plan_id", "version", "name", "kind", "rate_bps", "tiers", "clawback_days")
  select x."tenant_id", x."id", x."version", x."name", x."kind", x."rate_bps", x."tiers", x."clawback_days"
  from "better_supabase"."commission_plans" x where x."id" = commission_plan_version.plan_id
    and not exists (select 1 from "better_supabase"."commission_plan_versions" y where y."plan_id" = x."id" and y."version" = x."version");
end;
$$;
revoke execute on function "better_supabase"."commission_plan_version"(uuid, boolean) from public, anon, authenticated;

-- Sets how many days after a sale a cancellation takes the commission back,
-- or null for no clawback. It is a new version of the plan: commissions
-- already accrued keep the version that priced them. Needs commissions.manage.
create or replace function "better_supabase"."set_commission_plan_clawback"(plan_id uuid, clawback_days integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."commission_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_plan from "better_supabase"."commission_plans" x where x."id" = set_commission_plan_clawback.plan_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if set_commission_plan_clawback.clawback_days is not null and set_commission_plan_clawback.clawback_days not between 1 and 3650 then
    raise exception 'clawback_days is from 1 to 3650, or null for none' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  update "better_supabase"."commission_plans" x set "clawback_days" = set_commission_plan_clawback.clawback_days, "updated_at" = now()
    where x."id" = v_plan."id";
  perform "better_supabase"."commission_plan_version"(v_plan."id", true);
  select * into v_plan from "better_supabase"."commission_plans" x where x."id" = v_plan."id";
  return jsonb_build_object('id', v_plan."id", 'version', v_plan."version", 'clawbackDays', v_plan."clawback_days");
end;
$$;
revoke execute on function "better_supabase"."set_commission_plan_clawback"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."set_commission_plan_clawback"(uuid, integer) to authenticated, service_role;

-- The versions of a plan, newest first.
create or replace function "better_supabase"."list_commission_plan_versions"(plan_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."commission_plans" x where x."id" = list_commission_plan_versions.plan_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('version', y."version", 'name', y."name", 'kind', y."kind", 'rateBps', y."rate_bps", 'tiers', y."tiers", 'clawbackDays', y."clawback_days", 'createdAt', y."created_at") order by y."version" desc)
    from "better_supabase"."commission_plan_versions" y where y."plan_id" = list_commission_plan_versions.plan_id), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_commission_plan_versions"(uuid) from public, anon;
grant execute on function "better_supabase"."list_commission_plan_versions"(uuid) to authenticated, service_role;

-- Creates a payout plan, or changes the one with plan_id: hold_days is how
-- many days after a sale its commission can go on a statement. Needs
-- commissions.manage.
create or replace function "better_supabase"."upsert_commission_payout_plan"(tenant uuid, name text, hold_days integer, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_payout_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_payout_plan.name), '') is null or length(trim(upsert_commission_payout_plan.name)) > 200
    or upsert_commission_payout_plan.hold_days is null or upsert_commission_payout_plan.hold_days not between 0 and 3650 then
    raise exception 'a payout plan needs a name and hold_days from 0 to 3650' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_payout_plan.plan_id is null then
    insert into "better_supabase"."commission_payout_plans" ("tenant_id", "name", "hold_days", "archived_at")
    values (upsert_commission_payout_plan.tenant, trim(upsert_commission_payout_plan.name), upsert_commission_payout_plan.hold_days, case when upsert_commission_payout_plan.archived then now() end)
    returning * into v_row;
  else
    update "better_supabase"."commission_payout_plans" x set "name" = trim(upsert_commission_payout_plan.name), "hold_days" = upsert_commission_payout_plan.hold_days,
      "archived_at" = case when upsert_commission_payout_plan.archived then coalesce(x."archived_at", now()) end, "updated_at" = now()
    where x."id" = upsert_commission_payout_plan.plan_id and x."tenant_id" = upsert_commission_payout_plan.tenant
    returning * into v_row;
    if not found then
      raise exception 'no such payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'holdDays', v_row."hold_days", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a payout plan from starts_on until ends_on. Needs
-- commissions.manage.
create or replace function "better_supabase"."assign_commission_payout_plan"(tenant uuid, plan_id uuid, seller_id uuid, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_payout_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_payout_plan.seller_id is null
    or (assign_commission_payout_plan.ends_on is not null and assign_commission_payout_plan.ends_on < coalesce(assign_commission_payout_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."commission_payout_plans" x
    where x."id" = assign_commission_payout_plan.plan_id and x."tenant_id" = assign_commission_payout_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."commission_payout_assignments" ("tenant_id", "plan_id", "seller_id", "starts_on", "ends_on")
  values (assign_commission_payout_plan.tenant, assign_commission_payout_plan.plan_id, assign_commission_payout_plan.seller_id,
    coalesce(assign_commission_payout_plan.starts_on, current_date), assign_commission_payout_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on");
end;
$$;
revoke execute on function "better_supabase"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) from public, anon;
grant execute on function "better_supabase"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) to authenticated, service_role;

-- The hold in days a seller's payout plan gives a sale on a date; 0 without one.
create or replace function "better_supabase"."commission_payout_hold"(tenant uuid, seller_id uuid, on_date date)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select y."hold_days" from "better_supabase"."commission_payout_assignments" x
    join "better_supabase"."commission_payout_plans" y on y."id" = x."plan_id" and y."archived_at" is null
    where x."tenant_id" = commission_payout_hold.tenant and x."seller_id" = commission_payout_hold.seller_id
      and x."starts_on" <= commission_payout_hold.on_date and (x."ends_on" is null or x."ends_on" >= commission_payout_hold.on_date)
    order by x."starts_on" desc, x."created_at" desc
    limit 1
  ), 0)
$$;
revoke execute on function "better_supabase"."commission_payout_hold"(uuid, uuid, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_payout_hold"(uuid, uuid, date) to service_role;

-- Takes back the commissions earned on a record that was cancelled inside the
-- clawback term of the plan version that priced them: cancelled_on (default
-- today) is at most clawback_days after the sale. A commission that is not on
-- a finalized or paid statement is reversed. One that is on one is reversed on
-- the ledger and its amount comes off the seller's next statement. Calling it
-- again changes nothing. Returns the clawbacks. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."clawback_commissions"(tenant uuid, source_type text, source_id text, cancelled_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_claw "better_supabase"."commission_clawbacks";
  v_on date := coalesce(clawback_commissions.cancelled_on, current_date);
  v_days integer;
  v_status text;
  v_tx uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (clawback_commissions.tenant is not null and coalesce(better_supabase.can('tenant', clawback_commissions.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to claw back commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  for v_entry in
    select * from "better_supabase"."commissions" x
    where x."tenant_id" = clawback_commissions.tenant and x."source_type" = clawback_commissions.source_type
      and x."source_id" = clawback_commissions.source_id and x."status" = 'accrued'
    order by x."created_at", x."id"
    for update
  loop
    select coalesce(y."clawback_days", null) into v_days from "better_supabase"."commission_plan_versions" y
      where y."plan_id" = v_entry."plan_id" and y."version" = coalesce(v_entry."plan_version", 1);
    if not found then
      select x."clawback_days" into v_days from "better_supabase"."commission_plans" x where x."id" = v_entry."plan_id";
    end if;
    continue when v_days is null or v_on > v_entry."occurred_on" + v_days;
    v_status := null;
    if v_entry."statement_id" is not null then
      select y."status" into v_status from "better_supabase"."commission_statements" y where y."id" = v_entry."statement_id";
    end if;
    if v_status is null or v_status = 'open' then
      perform "better_supabase"."reverse_commission"(v_entry."id", coalesce(clawback_commissions.reason, 'Clawback after a cancellation'));
      insert into "better_supabase"."commission_clawbacks" ("tenant_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status")
      values (v_entry."tenant_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'reversed')
      returning * into v_claw;
    else
      v_tx := "better_supabase"."ledger_post"(v_entry."tenant_id", 'commission.clawback',
        (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
          from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
        'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(clawback_commissions.reason), ''),
        'commission-clawback:' || v_entry."id"::text, null,
        jsonb_build_object('clawback', true, 'reason', nullif(trim(clawback_commissions.reason), '')),
        v_entry."ledger_transaction_id");
      insert into "better_supabase"."commission_clawbacks" ("tenant_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status", "ledger_transaction_id")
      values (v_entry."tenant_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'netted', v_tx)
      returning * into v_claw;
    end if;
    null;
    v_out := v_out || jsonb_build_object('id', v_claw."id", 'organizationId', v_claw."tenant_id", 'commissionId', v_claw."commission_id", 'sellerId', v_claw."seller_id", 'amount', v_claw."amount"::text, 'currency', v_claw."currency", 'cancelledOn', v_claw."cancelled_on", 'reason', v_claw."reason", 'status', v_claw."status", 'statementId', v_claw."statement_id", 'createdAt', v_claw."created_at");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."clawback_commissions"(uuid, text, text, date, text) from public, anon;
grant execute on function "better_supabase"."clawback_commissions"(uuid, text, text, date, text) to authenticated, service_role;

-- The clawbacks of an organization, newest first; a seller sees their own.
create or replace function "better_supabase"."list_commission_clawbacks"(tenant uuid, seller_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_clawbacks.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_clawbacks.tenant, 'commissions.read'), false)));
begin
  if not v_all and (list_commission_clawbacks.seller_id is distinct from auth.uid()) then
    raise exception 'not allowed to read commission clawbacks' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', z."id", 'organizationId', z."tenant_id", 'commissionId', z."commission_id", 'sellerId', z."seller_id", 'amount', z."amount"::text, 'currency', z."currency", 'cancelledOn', z."cancelled_on", 'reason', z."reason", 'status', z."status", 'statementId', z."statement_id", 'createdAt', z."created_at") order by z."created_at" desc, z."id") from "better_supabase"."commission_clawbacks" z
    where z."tenant_id" = list_commission_clawbacks.tenant
      and (list_commission_clawbacks.seller_id is null or z."seller_id" = list_commission_clawbacks.seller_id)
      and (v_all or z."seller_id" = auth.uid())), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_commission_clawbacks"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_commission_clawbacks"(uuid, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."commission_plans" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_plans" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_plans" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_plans" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_plan_versions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_plan_versions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_plan_versions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_plan_versions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_payout_plans" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_payout_plans" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_payout_plans" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_payout_plans" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_payout_assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_payout_assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_payout_assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_payout_assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_clawbacks" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_clawbacks" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_clawbacks" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_clawbacks" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commissions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commissions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commissions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commissions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."commission_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."commission_payout_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.commissions.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."commission_amount"(kind text, rate_bps integer, tiers jsonb, prior bigint, basis bigint)
returns bigint
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."commission_amount"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."commission_amount"(text, integer, jsonb, bigint, bigint) from public, anon, authenticated;
grant execute on function "api"."commission_amount"(text, integer, jsonb, bigint, bigint) to service_role;

create or replace function "api"."commission_tiers_valid"(tiers jsonb)
returns boolean
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."commission_tiers_valid"($1) $$;
revoke execute on function "api"."commission_tiers_valid"(jsonb) from public, anon, authenticated;
grant execute on function "api"."commission_tiers_valid"(jsonb) to service_role;

create or replace function "api"."upsert_commission_plan"(tenant uuid, name text, kind text, rate_bps integer default null, tiers jsonb default null, plan_id uuid default null, archived boolean default false)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_commission_plan"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) from public, anon;
grant execute on function "api"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) to authenticated, service_role;

create or replace function "api"."assign_commission_plan"(tenant uuid, plan_id uuid, seller_id uuid, subject_type text default null, subject_id text default null, starts_on date default null, ends_on date default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."assign_commission_plan"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) from public, anon;
grant execute on function "api"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) to authenticated, service_role;

create or replace function "api"."end_commission_assignment"(assignment_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."end_commission_assignment"($1) $$;
revoke execute on function "api"."end_commission_assignment"(uuid) from public, anon;
grant execute on function "api"."end_commission_assignment"(uuid) to authenticated, service_role;

create or replace function "api"."commission_plan_for"(tenant uuid, seller_id uuid, subject_type text, subject_id text, on_date date)
returns uuid
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."commission_plan_for"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."commission_plan_for"(uuid, uuid, text, text, date) from public, anon, authenticated;
grant execute on function "api"."commission_plan_for"(uuid, uuid, text, text, date) to service_role;

create or replace function "api"."commission_accrue"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."commission_accrue"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon, authenticated;
grant execute on function "api"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) to service_role;

create or replace function "api"."accrue_commission"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."accrue_commission"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon;
grant execute on function "api"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) to authenticated, service_role;

create or replace function "api"."reverse_commission"(commission_id uuid, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reverse_commission"($1, $2) $$;
revoke execute on function "api"."reverse_commission"(uuid, text) from public, anon;
grant execute on function "api"."reverse_commission"(uuid, text) to authenticated, service_role;

create or replace function "api"."commission_statement_build"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns uuid
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."commission_statement_build"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."commission_statement_build"(uuid, uuid, text, date, date) from public, anon, authenticated;
grant execute on function "api"."commission_statement_build"(uuid, uuid, text, date, date) to service_role;

create or replace function "api"."build_commission_statement"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."build_commission_statement"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."build_commission_statement"(uuid, uuid, text, date, date) from public, anon;
grant execute on function "api"."build_commission_statement"(uuid, uuid, text, date, date) to authenticated, service_role;

create or replace function "api"."commission_statement_finalize"(statement_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."commission_statement_finalize"($1) $$;
revoke execute on function "api"."commission_statement_finalize"(uuid) from public, anon, authenticated;
grant execute on function "api"."commission_statement_finalize"(uuid) to service_role;

create or replace function "api"."finalize_commission_statement"(statement_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."finalize_commission_statement"($1) $$;
revoke execute on function "api"."finalize_commission_statement"(uuid) from public, anon;
grant execute on function "api"."finalize_commission_statement"(uuid) to authenticated, service_role;

create or replace function "api"."pay_commission_statement"(statement_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."pay_commission_statement"($1) $$;
revoke execute on function "api"."pay_commission_statement"(uuid) from public, anon;
grant execute on function "api"."pay_commission_statement"(uuid) to authenticated, service_role;

create or replace function "api"."get_commission_statement"(statement_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_commission_statement"($1) $$;
revoke execute on function "api"."get_commission_statement"(uuid) from public, anon;
grant execute on function "api"."get_commission_statement"(uuid) to authenticated, service_role;

create or replace function "api"."list_commission_statements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_commission_statements"($1, $2) $$;
revoke execute on function "api"."list_commission_statements"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_commission_statements"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."list_commissions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_commissions"($1, $2) $$;
revoke execute on function "api"."list_commissions"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_commissions"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."list_commission_plans"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_commission_plans"($1, $2) $$;
revoke execute on function "api"."list_commission_plans"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_commission_plans"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."commission_payroll_lines"(tenant uuid, from_date date, to_date date)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."commission_payroll_lines"($1, $2, $3) $$;
revoke execute on function "api"."commission_payroll_lines"(uuid, date, date) from public, anon;
grant execute on function "api"."commission_payroll_lines"(uuid, date, date) to authenticated, service_role;

create or replace function "api"."commission_close_range"(tenant uuid, starts_on date, ends_on date)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."commission_close_range"($1, $2, $3) $$;
revoke execute on function "api"."commission_close_range"(uuid, date, date) from public, anon, authenticated;
grant execute on function "api"."commission_close_range"(uuid, date, date) to service_role;

create or replace function "api"."set_commission_plan_clawback"(plan_id uuid, clawback_days integer)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_commission_plan_clawback"($1, $2) $$;
revoke execute on function "api"."set_commission_plan_clawback"(uuid, integer) from public, anon;
grant execute on function "api"."set_commission_plan_clawback"(uuid, integer) to authenticated, service_role;

create or replace function "api"."list_commission_plan_versions"(plan_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_commission_plan_versions"($1) $$;
revoke execute on function "api"."list_commission_plan_versions"(uuid) from public, anon;
grant execute on function "api"."list_commission_plan_versions"(uuid) to authenticated, service_role;

create or replace function "api"."upsert_commission_payout_plan"(tenant uuid, name text, hold_days integer, plan_id uuid default null, archived boolean default false)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_commission_payout_plan"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) from public, anon;
grant execute on function "api"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) to authenticated, service_role;

create or replace function "api"."assign_commission_payout_plan"(tenant uuid, plan_id uuid, seller_id uuid, starts_on date default null, ends_on date default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."assign_commission_payout_plan"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) from public, anon;
grant execute on function "api"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) to authenticated, service_role;

create or replace function "api"."commission_payout_hold"(tenant uuid, seller_id uuid, on_date date)
returns integer
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."commission_payout_hold"($1, $2, $3) $$;
revoke execute on function "api"."commission_payout_hold"(uuid, uuid, date) from public, anon, authenticated;
grant execute on function "api"."commission_payout_hold"(uuid, uuid, date) to service_role;

create or replace function "api"."clawback_commissions"(tenant uuid, source_type text, source_id text, cancelled_on date default null, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."clawback_commissions"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."clawback_commissions"(uuid, text, text, date, text) from public, anon;
grant execute on function "api"."clawback_commissions"(uuid, text, text, date, text) to authenticated, service_role;

create or replace function "api"."list_commission_clawbacks"(tenant uuid, seller_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_commission_clawbacks"($1, $2) $$;
revoke execute on function "api"."list_commission_clawbacks"(uuid, uuid) from public, anon;
grant execute on function "api"."list_commission_clawbacks"(uuid, uuid) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block-data commissions
-- @bsb-hash sha256:817e70daac986addaf1de50e6c6a05c808ddf586ef2f8008e6c6dc9ddf58053e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('commissions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block commissions@1 managed
-- @bsb-hash sha256:01d9380394c3cf52483d8aa6b8bc973e7670d15f4d2739639ee1070e0db22124
-- Commission plans (flat or marginal tiers) assigned to sellers, commissions accrued on the ledger from paid records, statements per period with a payout, and the lines payroll adds.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Commission plans (flat rate or marginal tiers), their assignments to sellers,
-- the commissions accrued from paid records and the statements that collect
-- a seller's commissions per period. Amounts are bigint minor units.
-- better_supabase.commission_plans is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."commission_plans" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."commission_plans" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."commission_plans" add column if not exists "name" text constraint bsb_commission_plans_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."commission_plans" add column if not exists "kind" text constraint bsb_commission_plans_kind_check check ("kind" in ('flat', 'tiered'));
alter table "better_supabase"."commission_plans" add column if not exists "rate_bps" integer constraint bsb_commission_plans_rate_bps_check check ("rate_bps" >= 0 and "rate_bps" <= 10000);
alter table "better_supabase"."commission_plans" add column if not exists "tiers" jsonb constraint bsb_commission_plans_tiers_check check ("tiers" is null or jsonb_typeof("tiers") = 'array');
alter table "better_supabase"."commission_plans" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."commission_plans" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."commission_plans" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "commission_plans_id_idx" on "better_supabase"."commission_plans" ("id");
create index if not exists "commission_plans_tenant_idx" on "better_supabase"."commission_plans" ("tenant_id", "created_at" desc, "id" desc);
alter table "better_supabase"."commission_plans" enable row level security;
grant select on "better_supabase"."commission_plans" to authenticated;
grant all on "better_supabase"."commission_plans" to service_role;
create policy bsb_commission_plans_select on "better_supabase"."commission_plans"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

-- better_supabase.commission_assignments is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."commission_assignments" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."commission_assignments" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."commission_assignments" add column if not exists "plan_id" uuid;
alter table "better_supabase"."commission_assignments" add column if not exists "seller_id" uuid;
alter table "better_supabase"."commission_assignments" add column if not exists "subject_type" text;
alter table "better_supabase"."commission_assignments" add column if not exists "subject_id" text;
alter table "better_supabase"."commission_assignments" add column if not exists "starts_on" date not null default current_date;
alter table "better_supabase"."commission_assignments" add column if not exists "ends_on" date;
alter table "better_supabase"."commission_assignments" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "commission_assignments_id_idx" on "better_supabase"."commission_assignments" ("id");
create index if not exists "commission_assignments_plan_idx" on "better_supabase"."commission_assignments" ("tenant_id", "plan_id");
create index if not exists "commission_assignments_plan_lookup_idx" on "better_supabase"."commission_assignments" ("plan_id");
create index if not exists "commission_assignments_seller_idx" on "better_supabase"."commission_assignments" ("tenant_id", "seller_id", "starts_on" desc);
alter table "better_supabase"."commission_assignments" enable row level security;
grant select on "better_supabase"."commission_assignments" to authenticated;
grant all on "better_supabase"."commission_assignments" to service_role;
create policy bsb_commission_assignments_select on "better_supabase"."commission_assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- better_supabase.commission_statements is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."commission_statements" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."commission_statements" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."commission_statements" add column if not exists "seller_id" uuid;
alter table "better_supabase"."commission_statements" add column if not exists "currency" text constraint bsb_commission_statements_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."commission_statements" add column if not exists "starts_on" date;
alter table "better_supabase"."commission_statements" add column if not exists "ends_on" date;
alter table "better_supabase"."commission_statements" add column if not exists "status" text not null default 'open' constraint bsb_commission_statements_status_check check ("status" in ('open', 'finalized', 'paid'));
alter table "better_supabase"."commission_statements" add column if not exists "total" bigint not null default 0;
alter table "better_supabase"."commission_statements" add column if not exists "ledger_transaction_id" uuid;
alter table "better_supabase"."commission_statements" add column if not exists "finalized_at" timestamptz;
alter table "better_supabase"."commission_statements" add column if not exists "paid_at" timestamptz;
alter table "better_supabase"."commission_statements" add column if not exists "paid_by" uuid;
alter table "better_supabase"."commission_statements" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "commission_statements_id_idx" on "better_supabase"."commission_statements" ("id");
create index if not exists "commission_statements_range_idx" on "better_supabase"."commission_statements" ("tenant_id", "ends_on", "status");
alter table "better_supabase"."commission_statements" enable row level security;
grant select on "better_supabase"."commission_statements" to authenticated;
grant all on "better_supabase"."commission_statements" to service_role;
create policy bsb_commission_statements_select on "better_supabase"."commission_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- better_supabase.commissions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."commissions" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."commissions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."commissions" add column if not exists "plan_id" uuid;
alter table "better_supabase"."commissions" add column if not exists "seller_id" uuid;
alter table "better_supabase"."commissions" add column if not exists "source_type" text constraint bsb_commissions_source_type_check check (length("source_type") >= 1 and length("source_type") <= 100);
alter table "better_supabase"."commissions" add column if not exists "source_id" text constraint bsb_commissions_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200);
alter table "better_supabase"."commissions" add column if not exists "basis" bigint constraint bsb_commissions_basis_check check ("basis" > 0);
alter table "better_supabase"."commissions" add column if not exists "amount" bigint constraint bsb_commissions_amount_check check ("amount" > 0);
alter table "better_supabase"."commissions" add column if not exists "currency" text constraint bsb_commissions_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."commissions" add column if not exists "occurred_on" date;
alter table "better_supabase"."commissions" add column if not exists "status" text not null default 'accrued' constraint bsb_commissions_status_check check ("status" in ('accrued', 'reversed'));
alter table "better_supabase"."commissions" add column if not exists "statement_id" uuid;
alter table "better_supabase"."commissions" add column if not exists "ledger_transaction_id" uuid;
alter table "better_supabase"."commissions" add column if not exists "reversed_at" timestamptz;
alter table "better_supabase"."commissions" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "commissions_id_idx" on "better_supabase"."commissions" ("id");
create index if not exists "commissions_seller_idx" on "better_supabase"."commissions" ("tenant_id", "seller_id", "currency", "occurred_on");
create index if not exists "commissions_statement_idx" on "better_supabase"."commissions" ("tenant_id", "statement_id");
create index if not exists "commissions_statement_lookup_idx" on "better_supabase"."commissions" ("statement_id", "status") where "statement_id" is not null;
create index if not exists "commissions_plan_idx" on "better_supabase"."commissions" ("tenant_id", "plan_id");
alter table "better_supabase"."commissions" enable row level security;
grant select on "better_supabase"."commissions" to authenticated;
grant all on "better_supabase"."commissions" to service_role;
create policy bsb_commissions_select on "better_supabase"."commissions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- Versioned plans: every change of a plan keeps the version it replaced.
-- clawback_days is how long after the sale a cancellation takes the
-- commission back. payable_on is when a commission can go on a statement:
-- the sale's date plus the seller's payout plan hold. plan_version is the
-- plan version that priced a commission.
alter table "better_supabase"."commission_plans" add column if not exists "clawback_days" integer constraint bsb_commission_plans_clawback_days_check check ("clawback_days" is null or "clawback_days" >= 1 and "clawback_days" <= 3650);
alter table "better_supabase"."commission_plans" add column if not exists "version" integer not null default 1;
alter table "better_supabase"."commissions" add column if not exists "payable_on" date;
alter table "better_supabase"."commissions" add column if not exists "plan_version" integer;

-- better_supabase.commission_plan_versions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."commission_plan_versions" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."commission_plan_versions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."commission_plan_versions" add column if not exists "plan_id" uuid;
alter table "better_supabase"."commission_plan_versions" add column if not exists "version" integer constraint bsb_commission_plan_versions_version_check check ("version" > 0);
alter table "better_supabase"."commission_plan_versions" add column if not exists "name" text;
alter table "better_supabase"."commission_plan_versions" add column if not exists "kind" text;
alter table "better_supabase"."commission_plan_versions" add column if not exists "rate_bps" integer;
alter table "better_supabase"."commission_plan_versions" add column if not exists "tiers" jsonb;
alter table "better_supabase"."commission_plan_versions" add column if not exists "clawback_days" integer;
alter table "better_supabase"."commission_plan_versions" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "commission_plan_versions_id_idx" on "better_supabase"."commission_plan_versions" ("id");
create index if not exists "commission_plan_versions_tenant_idx" on "better_supabase"."commission_plan_versions" ("tenant_id", "plan_id");
alter table "better_supabase"."commission_plan_versions" enable row level security;
grant select on "better_supabase"."commission_plan_versions" to authenticated;
grant all on "better_supabase"."commission_plan_versions" to service_role;
create policy bsb_commission_plan_versions_select on "better_supabase"."commission_plan_versions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

-- Payout plans say when an earned commission can be paid out: hold_days after
-- the sale. They are assigned to sellers apart from the plans that earn.
-- better_supabase.commission_payout_plans is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."commission_payout_plans" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."commission_payout_plans" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."commission_payout_plans" add column if not exists "name" text constraint bsb_commission_payout_plans_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."commission_payout_plans" add column if not exists "hold_days" integer constraint bsb_commission_payout_plans_hold_days_check check ("hold_days" >= 0 and "hold_days" <= 3650);
alter table "better_supabase"."commission_payout_plans" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."commission_payout_plans" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."commission_payout_plans" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "commission_payout_plans_id_idx" on "better_supabase"."commission_payout_plans" ("id");
create index if not exists "commission_payout_plans_tenant_idx" on "better_supabase"."commission_payout_plans" ("tenant_id", "created_at" desc);
alter table "better_supabase"."commission_payout_plans" enable row level security;
grant select on "better_supabase"."commission_payout_plans" to authenticated;
grant all on "better_supabase"."commission_payout_plans" to service_role;
create policy bsb_commission_payout_plans_select on "better_supabase"."commission_payout_plans"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

-- better_supabase.commission_payout_assignments is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."commission_payout_assignments" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."commission_payout_assignments" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."commission_payout_assignments" add column if not exists "plan_id" uuid;
alter table "better_supabase"."commission_payout_assignments" add column if not exists "seller_id" uuid;
alter table "better_supabase"."commission_payout_assignments" add column if not exists "starts_on" date not null default current_date;
alter table "better_supabase"."commission_payout_assignments" add column if not exists "ends_on" date;
alter table "better_supabase"."commission_payout_assignments" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "commission_payout_assignments_id_idx" on "better_supabase"."commission_payout_assignments" ("id");
create index if not exists "commission_payout_assignments_seller_idx" on "better_supabase"."commission_payout_assignments" ("tenant_id", "seller_id", "starts_on" desc);
create index if not exists "commission_payout_assignments_plan_idx" on "better_supabase"."commission_payout_assignments" ("tenant_id", "plan_id");
alter table "better_supabase"."commission_payout_assignments" enable row level security;
grant select on "better_supabase"."commission_payout_assignments" to authenticated;
grant all on "better_supabase"."commission_payout_assignments" to service_role;
create policy bsb_commission_payout_assignments_select on "better_supabase"."commission_payout_assignments"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission taken back after the sale was cancelled inside the plan's
-- clawback term. reversed: the commission was still open and is reversed.
-- netted: it was already on a finalized or paid statement, so the amount comes
-- off the seller's next statement. applied: that statement took it.
-- better_supabase.commission_clawbacks is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."commission_clawbacks" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."commission_clawbacks" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."commission_clawbacks" add column if not exists "commission_id" uuid references "better_supabase"."commissions" ("id") on delete no action;
alter table "better_supabase"."commission_clawbacks" add column if not exists "seller_id" uuid;
alter table "better_supabase"."commission_clawbacks" add column if not exists "amount" bigint constraint bsb_commission_clawbacks_amount_check check ("amount" > 0);
alter table "better_supabase"."commission_clawbacks" add column if not exists "currency" text constraint bsb_commission_clawbacks_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."commission_clawbacks" add column if not exists "cancelled_on" date;
alter table "better_supabase"."commission_clawbacks" add column if not exists "reason" text constraint bsb_commission_clawbacks_reason_check check ("reason" is null or length("reason") <= 500);
alter table "better_supabase"."commission_clawbacks" add column if not exists "status" text constraint bsb_commission_clawbacks_status_check check ("status" in ('reversed', 'netted', 'applied'));
alter table "better_supabase"."commission_clawbacks" add column if not exists "statement_id" uuid;
alter table "better_supabase"."commission_clawbacks" add column if not exists "ledger_transaction_id" uuid;
alter table "better_supabase"."commission_clawbacks" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "commission_clawbacks_id_idx" on "better_supabase"."commission_clawbacks" ("id");
create index if not exists "commission_clawbacks_commission_id_idx" on "better_supabase"."commission_clawbacks" ("commission_id");
create index if not exists "commission_clawbacks_seller_idx" on "better_supabase"."commission_clawbacks" ("tenant_id", "seller_id", "currency", "status");
create index if not exists "commission_clawbacks_statement_idx" on "better_supabase"."commission_clawbacks" ("tenant_id", "statement_id");
alter table "better_supabase"."commission_clawbacks" enable row level security;
grant select on "better_supabase"."commission_clawbacks" to authenticated;
grant all on "better_supabase"."commission_clawbacks" to service_role;
create policy bsb_commission_clawbacks_select on "better_supabase"."commission_clawbacks"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission as a bigint of minor units. A flat plan takes rate_bps of the
-- basis. A tiered plan takes each tier's bps of the part of the seller's
-- cumulative basis inside the tier, so prior is what the seller sold earlier
-- in the same month. The tiers are marginal and the last one has no upTo.
create or replace function "better_supabase"."commission_amount"(kind text, rate_bps integer, tiers jsonb, prior bigint, basis bigint)
returns bigint
language plpgsql
immutable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tier jsonb;
  v_lower numeric := 0;
  v_upper numeric;
  v_before numeric := 0;
  v_after numeric := 0;
begin
  if commission_amount.kind = 'flat' then
    return round(commission_amount.basis * commission_amount.rate_bps / 10000.0)::bigint;
  end if;
  for v_tier in
    select t.value from jsonb_array_elements(commission_amount.tiers) with ordinality as t(value, n) order by t.n
  loop
    v_upper := (v_tier ->> 'upTo')::numeric;
    v_before := v_before + greatest(0, least(coalesce(v_upper, commission_amount.prior), commission_amount.prior) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    v_after := v_after + greatest(0, least(coalesce(v_upper, commission_amount.prior + commission_amount.basis), commission_amount.prior + commission_amount.basis) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    exit when v_upper is null;
    v_lower := v_upper;
  end loop;
  return round(v_after)::bigint - round(v_before)::bigint;
end;
$$;
revoke execute on function "better_supabase"."commission_amount"(text, integer, jsonb, bigint, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_amount"(text, integer, jsonb, bigint, bigint) to service_role;

-- Whether tiers is a list of { upTo, bps } with rising upTo values and one
-- last tier without upTo.
create or replace function "better_supabase"."commission_tiers_valid"(tiers jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_tier jsonb;
  v_last numeric := 0;
  v_count integer;
  v_n integer := 0;
begin
  if jsonb_typeof(commission_tiers_valid.tiers) is distinct from 'array' then
    return false;
  end if;
  v_count := jsonb_array_length(commission_tiers_valid.tiers);
  if v_count = 0 or v_count > 50 then
    return false;
  end if;
  for v_tier in select t.value from jsonb_array_elements(commission_tiers_valid.tiers) with ordinality as t(value, n) order by t.n loop
    v_n := v_n + 1;
    if jsonb_typeof(v_tier) is distinct from 'object'
      or coalesce(v_tier ->> 'bps', '') !~ '^[0-9]{1,5}$' or (v_tier ->> 'bps')::integer > 10000 then
      return false;
    end if;
    if v_tier ->> 'upTo' is null then
      return v_n = v_count;
    end if;
    if v_tier ->> 'upTo' !~ '^[0-9]{1,18}$' or (v_tier ->> 'upTo')::numeric <= v_last then
      return false;
    end if;
    v_last := (v_tier ->> 'upTo')::numeric;
  end loop;
  return false;
end;
$$;
revoke execute on function "better_supabase"."commission_tiers_valid"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_tiers_valid"(jsonb) to service_role;

-- Creates a plan, or changes the one with plan_id. A flat plan sets rate_bps, a
-- tiered plan sets tiers. archived hides a plan from new assignments. Needs
-- commissions.manage.
create or replace function "better_supabase"."upsert_commission_plan"(tenant uuid, name text, kind text, rate_bps integer default null, tiers jsonb default null, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."commission_plans";
  v_created boolean := upsert_commission_plan.plan_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_plan.name), '') is null or length(trim(upsert_commission_plan.name)) > 200 then
    raise exception 'a plan needs a name of at most 200 characters' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_plan.kind = 'flat' then
    if upsert_commission_plan.rate_bps is null or upsert_commission_plan.rate_bps not between 0 and 10000 or upsert_commission_plan.tiers is not null then
      raise exception 'a flat plan takes rate_bps from 0 to 10000 and no tiers' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  elsif upsert_commission_plan.kind = 'tiered' then
    if upsert_commission_plan.rate_bps is not null or not "better_supabase"."commission_tiers_valid"(upsert_commission_plan.tiers) then
      raise exception 'a tiered plan takes rising { upTo, bps } tiers with a last tier that has no upTo' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  else
    raise exception 'a plan is flat or tiered' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_created then
    insert into "better_supabase"."commission_plans" ("tenant_id", "name", "kind", "rate_bps", "tiers", "archived_at")
    values (upsert_commission_plan.tenant, trim(upsert_commission_plan.name), upsert_commission_plan.kind, upsert_commission_plan.rate_bps, upsert_commission_plan.tiers,
      case when upsert_commission_plan.archived then now() end)
    returning * into v_plan;
    perform "better_supabase"."commission_plan_version"(v_plan."id", false);
    null;
  else
    update "better_supabase"."commission_plans" x set "name" = trim(upsert_commission_plan.name), "kind" = upsert_commission_plan.kind,
      "rate_bps" = upsert_commission_plan.rate_bps, "tiers" = upsert_commission_plan.tiers,
      "archived_at" = case when upsert_commission_plan.archived then coalesce(x."archived_at", now()) end,
      "updated_at" = now()
    where x."id" = upsert_commission_plan.plan_id and x."tenant_id" = upsert_commission_plan.tenant
    returning * into v_plan;
    if not found then
      raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
    perform "better_supabase"."commission_plan_version"(v_plan."id", true);
    select * into v_plan from "better_supabase"."commission_plans" x where x."id" = v_plan."id";
    null;
  end if;
  return jsonb_build_object('id', v_plan."id", 'organizationId', v_plan."tenant_id", 'name', v_plan."name", 'kind', v_plan."kind", 'rateBps', v_plan."rate_bps", 'tiers', v_plan."tiers", 'archivedAt', v_plan."archived_at", 'createdAt', v_plan."created_at", 'updatedAt', v_plan."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a plan from starts_on until ends_on. With a subject the
-- plan applies to sales on that record only, and wins over the seller's own
-- plan. Needs commissions.manage.
create or replace function "better_supabase"."assign_commission_plan"(tenant uuid, plan_id uuid, seller_id uuid, subject_type text default null, subject_id text default null, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_plan.seller_id is null or (assign_commission_plan.subject_type is null) <> (assign_commission_plan.subject_id is null)
    or (assign_commission_plan.ends_on is not null and assign_commission_plan.ends_on < coalesce(assign_commission_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller, a subject with both parts and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."commission_plans" x
    where x."id" = assign_commission_plan.plan_id and x."tenant_id" = assign_commission_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."commission_assignments" ("tenant_id", "plan_id", "seller_id", "subject_type", "subject_id", "starts_on", "ends_on")
  values (assign_commission_plan.tenant, assign_commission_plan.plan_id, assign_commission_plan.seller_id, assign_commission_plan.subject_type,
    assign_commission_plan.subject_id, coalesce(assign_commission_plan.starts_on, current_date), assign_commission_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) from public, anon;
grant execute on function "better_supabase"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) to authenticated, service_role;

-- Ends an assignment today. Needs commissions.manage.
create or replace function "better_supabase"."end_commission_assignment"(assignment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."commission_assignments" x where x."id" = end_commission_assignment.assignment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such assignment' using errcode = 'P0002', hint = 'COMMISSION_ASSIGNMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  update "better_supabase"."commission_assignments" x set "ends_on" = greatest(current_date, x."starts_on")
  where x."id" = v_row."id" and (x."ends_on" is null or x."ends_on" > current_date)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."end_commission_assignment"(uuid) from public, anon;
grant execute on function "better_supabase"."end_commission_assignment"(uuid) to authenticated, service_role;

-- The plan that applies to a seller on a date: the one assigned for the
-- subject, else the seller's own. Null when the seller has none.
create or replace function "better_supabase"."commission_plan_for"(tenant uuid, seller_id uuid, subject_type text, subject_id text, on_date date)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."plan_id" from "better_supabase"."commission_assignments" x
  join "better_supabase"."commission_plans" y on y."id" = x."plan_id" and y."archived_at" is null
  where x."tenant_id" = commission_plan_for.tenant and x."seller_id" = commission_plan_for.seller_id
    and x."starts_on" <= commission_plan_for.on_date and (x."ends_on" is null or x."ends_on" >= commission_plan_for.on_date)
    and (x."subject_type" is null or (x."subject_type" = commission_plan_for.subject_type and x."subject_id" = commission_plan_for.subject_id))
  order by (x."subject_type" is not null) desc, x."starts_on" desc, x."created_at" desc
  limit 1
$$;
revoke execute on function "better_supabase"."commission_plan_for"(uuid, uuid, text, text, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_plan_for"(uuid, uuid, text, text, date) to service_role;

-- Accrues a commission without checking the caller: the invoice trigger and
-- accrue_commission call it. It returns the earlier commission of the same
-- seller on the same record, or null when the seller has no plan or the
-- commission rounds to nothing. The ledger moves the amount from the
-- commission expense account to the seller's payable account.
create or replace function "better_supabase"."commission_accrue"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_plan "better_supabase"."commission_plans";
  v_on date := coalesce(commission_accrue.occurred_on, current_date);
  v_currency text := upper(commission_accrue.currency);
  v_prior bigint;
  v_amount bigint;
  v_tx uuid;
  v_kind text;
  v_rate integer;
  v_tiers jsonb;
  v_version integer;
begin
  if commission_accrue.seller_id is null or nullif(trim(commission_accrue.source_type), '') is null
    or nullif(trim(commission_accrue.source_id), '') is null or coalesce(commission_accrue.basis, 0) <= 0
    or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a commission needs a seller, a source, a positive basis and a currency code' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(commission_accrue.tenant::text || commission_accrue.seller_id::text, 0));
  select * into v_entry from "better_supabase"."commissions" x
  where x."tenant_id" = commission_accrue.tenant and x."source_type" = commission_accrue.source_type
    and x."source_id" = commission_accrue.source_id and x."seller_id" = commission_accrue.seller_id;
  if found then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  select y.* into v_plan from "better_supabase"."commission_plans" y
  where y."id" = "better_supabase"."commission_plan_for"(commission_accrue.tenant, commission_accrue.seller_id, commission_accrue.subject_type, commission_accrue.subject_id, v_on);
  if not found then
    return null;
  end if;
  select coalesce(sum(x."basis"), 0) into v_prior from "better_supabase"."commissions" x
  where x."tenant_id" = commission_accrue.tenant and x."seller_id" = commission_accrue.seller_id
    and x."plan_id" = v_plan."id" and x."currency" = v_currency and x."status" = 'accrued'
    and date_trunc('month', x."occurred_on"::timestamp) = date_trunc('month', v_on::timestamp);
  -- The plan version in force on the sale's date prices it; a sale dated
  -- before the first version takes the first.
  select y."version", y."kind", y."rate_bps", y."tiers"
    into v_version, v_kind, v_rate, v_tiers
    from "better_supabase"."commission_plan_versions" y
    where y."plan_id" = v_plan."id" and y."created_at"::date <= v_on
    order by y."version" desc limit 1;
  if v_version is null then
    select y."version", y."kind", y."rate_bps", y."tiers"
      into v_version, v_kind, v_rate, v_tiers
      from "better_supabase"."commission_plan_versions" y
      where y."plan_id" = v_plan."id"
      order by y."version" limit 1;
  end if;
  if v_version is null then
    v_version := v_plan."version";
    v_kind := v_plan."kind";
    v_rate := v_plan."rate_bps";
    v_tiers := v_plan."tiers";
  end if;
  v_amount := "better_supabase"."commission_amount"(v_kind, v_rate, v_tiers, v_prior, commission_accrue.basis);
  if v_amount <= 0 then
    return null;
  end if;
  v_tx := "better_supabase"."ledger_post"(commission_accrue.tenant, 'commission.accrual',
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'expense', 'commissions:expense:' || v_currency::text, 'Commissions', v_currency::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', (-v_amount)::text),
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'payable', 'commissions:payable:' || commission_accrue.seller_id::text || ':' || v_currency::text, 'Commissions payable', v_currency::text, 0::smallint, null, null, commission_accrue.seller_id, true, 'commissions.read', 'commissions', null), 'amount', v_amount::text)),
    'commissions', commission_accrue.source_type || '/' || commission_accrue.source_id, null,
    'commission:' || commission_accrue.source_type || ':' || commission_accrue.source_id || ':' || commission_accrue.seller_id::text,
    v_on::timestamptz,
    jsonb_build_object('sellerId', commission_accrue.seller_id, 'planId', v_plan."id"));
  insert into "better_supabase"."commissions" ("tenant_id", "plan_id", "seller_id", "source_type", "source_id", "basis", "amount", "currency", "occurred_on", "ledger_transaction_id", "plan_version", "payable_on")
  values (commission_accrue.tenant, v_plan."id", commission_accrue.seller_id, commission_accrue.source_type, commission_accrue.source_id,
    commission_accrue.basis, v_amount, v_currency, v_on, v_tx, v_version, v_on + "better_supabase"."commission_payout_hold"(commission_accrue.tenant, commission_accrue.seller_id, v_on))
  returning * into v_entry;
  null;
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "better_supabase"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) to service_role;

-- Accrues a commission for a seller on a record the app sold, such as an order
-- or a payment the invoice trigger does not see. basis is the amount in minor
-- units the plan takes its percentage of. Calling it again for the same seller
-- and record returns the first commission. Needs commissions.write.
create or replace function "better_supabase"."accrue_commission"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (accrue_commission.tenant is not null and coalesce(better_supabase.can('tenant', accrue_commission.tenant, 'commissions.write'), false))) then
    raise exception 'not allowed to accrue commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "better_supabase"."commission_accrue"(accrue_commission.tenant, accrue_commission.seller_id, accrue_commission.source_type, accrue_commission.source_id,
    accrue_commission.basis, accrue_commission.currency, accrue_commission.occurred_on, accrue_commission.subject_type, accrue_commission.subject_id);
end;
$$;
revoke execute on function "better_supabase"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon;
grant execute on function "better_supabase"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) to authenticated, service_role;

-- Reverses an accrued commission, for example after a refund. The ledger gets
-- the opposite transaction. A commission on a finalized or paid statement
-- can't be reversed. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."reverse_commission"(commission_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_entry from "better_supabase"."commissions" x where x."id" = reverse_commission.commission_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_entry."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission' using errcode = 'P0002', hint = 'COMMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_entry."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to reverse commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_entry."status" = 'reversed' then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  if v_entry."statement_id" is not null then
    select y."status" into v_status from "better_supabase"."commission_statements" y where y."id" = v_entry."statement_id";
    if v_status <> 'open' then
      raise exception 'the commission is on a statement that is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
    end if;
  end if;
  perform "better_supabase"."ledger_post"(v_entry."tenant_id", 'commission.reversal',
    (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
      from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
    'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(reverse_commission.reason), ''),
    'commission-reversal:' || v_entry."id"::text, null,
    jsonb_build_object('reversal', true, 'reason', nullif(trim(reverse_commission.reason), '')),
    v_entry."ledger_transaction_id");
  update "better_supabase"."commissions" x set "status" = 'reversed', "reversed_at" = now()
  where x."id" = v_entry."id" returning * into v_entry;
  if v_entry."statement_id" is not null then
    update "better_supabase"."commission_statements" y set "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = y."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = y."id" and z."status" = 'applied'), 0))
    where y."id" = v_entry."statement_id";
  end if;
  null;
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."tenant_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_commission"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reverse_commission"(uuid, text) to authenticated, service_role;

-- Collects a seller's accrued commissions payable from starts_on to ends_on
-- (the sale's date, or with a payout plan its date plus the hold) that are on
-- no statement into the open statement of that range, takes the seller's
-- pending clawbacks off it, and updates its total. Without checking the caller: build_commission_statement
-- and the period close call it.
create or replace function "better_supabase"."commission_statement_build"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x
  where x."tenant_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."starts_on" = commission_statement_build.starts_on
  for update;
  if found and v_statement."status" <> 'open' then
    raise exception 'the statement of this range is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
  end if;
  if not found then
    insert into "better_supabase"."commission_statements" ("tenant_id", "seller_id", "currency", "starts_on", "ends_on")
    values (commission_statement_build.tenant, commission_statement_build.seller_id, commission_statement_build.currency,
      commission_statement_build.starts_on, commission_statement_build.ends_on)
    returning * into v_statement;
  end if;
  update "better_supabase"."commissions" x set "statement_id" = v_statement."id"
  where x."tenant_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."status" = 'accrued' and x."statement_id" is null
    and coalesce(x."payable_on", x."occurred_on") between commission_statement_build.starts_on and commission_statement_build.ends_on;
  update "better_supabase"."commission_clawbacks" z set "statement_id" = v_statement."id", "status" = 'applied'
  where z."tenant_id" = commission_statement_build.tenant and z."seller_id" = commission_statement_build.seller_id and z."currency" = commission_statement_build.currency and z."status" = 'netted' and z."statement_id" is null;
  update "better_supabase"."commission_statements" x set "ends_on" = commission_statement_build.ends_on, "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id";
  return v_statement."id";
end;
$$;
revoke execute on function "better_supabase"."commission_statement_build"(uuid, uuid, text, date, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_statement_build"(uuid, uuid, text, date, date) to service_role;

-- Builds the statement of one seller and currency for a date range. Calling
-- it again adds commissions accrued since, until the statement is finalized.
-- Needs commissions.manage.
create or replace function "better_supabase"."build_commission_statement"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_statement "better_supabase"."commission_statements";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (build_commission_statement.tenant is not null and coalesce(better_supabase.can('tenant', build_commission_statement.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to build commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if build_commission_statement.seller_id is null or upper(build_commission_statement.currency) !~ '^[A-Z]{3}$'
    or build_commission_statement.starts_on is null or build_commission_statement.ends_on is null
    or build_commission_statement.ends_on < build_commission_statement.starts_on then
    raise exception 'a statement needs a seller, a currency code and a range that ends on or after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  v_id := "better_supabase"."commission_statement_build"(build_commission_statement.tenant, build_commission_statement.seller_id,
    upper(build_commission_statement.currency), build_commission_statement.starts_on, build_commission_statement.ends_on);
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = v_id;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."build_commission_statement"(uuid, uuid, text, date, date) from public, anon;
grant execute on function "better_supabase"."build_commission_statement"(uuid, uuid, text, date, date) to authenticated, service_role;

-- Locks a statement: its commissions can't be reversed afterwards. Without
-- checking the caller; finalize_commission_statement and the period close
-- call it.
create or replace function "better_supabase"."commission_statement_finalize"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = commission_statement_finalize.statement_id for update;
  if not found then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if v_statement."status" <> 'open' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  update "better_supabase"."commission_statements" x set "status" = 'finalized', "finalized_at" = now(), "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id" returning * into v_statement;
  null;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."commission_statement_finalize"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_statement_finalize"(uuid) to service_role;

-- Finalizes an open statement. Finalizing a finalized or paid statement
-- returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."finalize_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."commission_statements" x where x."id" = finalize_commission_statement.statement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to finalize commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "better_supabase"."commission_statement_finalize"(finalize_commission_statement.statement_id);
end;
$$;
revoke execute on function "better_supabase"."finalize_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."finalize_commission_statement"(uuid) to authenticated, service_role;

-- Pays a finalized statement out: the ledger moves the total from the
-- seller's payable account to the commissions paid account. Paying a paid
-- statement returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."pay_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = pay_commission_statement.statement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to pay commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_statement."status" = 'paid' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  if v_statement."status" <> 'finalized' then
    raise exception 'finalize the statement before paying it' using errcode = '55000', hint = 'COMMISSION_STATEMENT_OPEN';
  end if;
  if v_statement."total" > 0 then
    v_tx := "better_supabase"."ledger_post"(v_statement."tenant_id", 'commission.payout',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."tenant_id", 'payable', 'commissions:payable:' || v_statement."seller_id"::text || ':' || v_statement."currency"::text, 'Commissions payable', v_statement."currency"::text, 0::smallint, null, null, v_statement."seller_id", true, 'commissions.read', 'commissions', null), 'amount', (-v_statement."total")::text),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."tenant_id", 'paid', 'commissions:paid:' || v_statement."currency"::text, 'Commissions paid', v_statement."currency"::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', v_statement."total"::text)),
      'commission-statements', v_statement."id"::text, null,
      'commission-statement:' || v_statement."id"::text, null,
      jsonb_build_object('sellerId', v_statement."seller_id"));
  end if;
  update "better_supabase"."commission_statements" x set "status" = 'paid', "paid_at" = now(), "paid_by" = auth.uid(), "ledger_transaction_id" = v_tx
  where x."id" = v_statement."id" returning * into v_statement;
  null;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."pay_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."pay_commission_statement"(uuid) to authenticated, service_role;

-- A statement with its commissions. Needs commissions.read, or the seller's
-- own statement.
create or replace function "better_supabase"."get_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = get_commission_statement.statement_id;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_statement."tenant_id", 'commissions.read'), false))) or v_statement."seller_id" = (select auth.uid())) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at") || jsonb_build_object('entries', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'planId', y."plan_id", 'sellerId', y."seller_id", 'sourceType', y."source_type", 'sourceId', y."source_id", 'basis', y."basis"::text, 'amount', y."amount"::text, 'currency', y."currency", 'occurredOn', y."occurred_on", 'status', y."status", 'statementId', y."statement_id", 'ledgerTransactionId', y."ledger_transaction_id", 'reversedAt', y."reversed_at", 'createdAt', y."created_at") order by y."occurred_on", y."created_at")
    from "better_supabase"."commissions" y where y."statement_id" = v_statement."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."get_commission_statement"(uuid) to authenticated, service_role;

-- An organization's statements, newest first. filters is { seller (a value or a
-- list), status (a value or a list), sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749). Needs commissions.read;
-- without it a member sees their own.
create or replace function "better_supabase"."list_commission_statements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_statements.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_statements.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('endsOn', 'createdAt', 'total') then
    raise exception 'sort is one of endsOn, createdAt, total' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" >= (v_after ->> 0)::numeric and ((x."total" > (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" <= (v_after ->> 0)::numeric and ((x."total" < (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_statements" x
      where x."tenant_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commission_statements"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commission_statements"(uuid, jsonb) to authenticated, service_role;

-- An organization's accrued commissions, newest first. filters is { seller (a
-- value or a list), status (a value or a list), sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749). Needs
-- commissions.read; without it a member sees their own.
create or replace function "better_supabase"."list_commissions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commissions.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commissions.tenant is not null and coalesce(better_supabase.can('tenant', list_commissions.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('occurredOn', 'createdAt', 'amount') then
    raise exception 'sort is one of occurredOn, createdAt, amount' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" >= (v_after ->> 0)::numeric and ((x."amount" > (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" <= (v_after ->> 0)::numeric and ((x."amount" < (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commissions" x
      where x."tenant_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commissions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commissions"(uuid, jsonb) to authenticated, service_role;

-- An organization's plans and the assignments of each, newest first. filters
-- is { archived, sort, direction, facet, count, limit, after, paged,
-- total, totalCap } (ADR 0749). Needs commissions.read.
create or replace function "better_supabase"."list_commission_plans"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_plans.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_plans.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_plans.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name') then
    raise exception 'sort is one of createdAt, name' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."tenant_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name" <= (v_after ->> 0)::text and ((x."name" < (v_after ->> 0)::text) or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_plans" x
      where x."tenant_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commission_plans"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commission_plans"(uuid, jsonb) to authenticated, service_role;

-- What payroll adds for commissions: one line per seller and currency with
-- the total of the finalized and paid statements that end from from_date to
-- to_date. A payroll run reads it as the service role, or as a member with
-- commissions.read; payroll-export does not collect it by itself. amount is
-- in minor units, as text.
create or replace function "better_supabase"."commission_payroll_lines"(tenant uuid, from_date date, to_date date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (commission_payroll_lines.tenant is not null and coalesce(better_supabase.can('tenant', commission_payroll_lines.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('userId', y.seller, 'currency', y.currency, 'amount', y.amount::text, 'statementIds', y.ids) order by y.seller, y.currency)
    from (
      select x."seller_id" as seller, x."currency" as currency, sum(x."total") as amount, jsonb_agg(x."id" order by x."ends_on") as ids
      from "better_supabase"."commission_statements" x
      where x."tenant_id" = commission_payroll_lines.tenant and x."status" in ('finalized', 'paid')
        and x."ends_on" between commission_payroll_lines.from_date and commission_payroll_lines.to_date and x."total" > 0
      group by x."seller_id", x."currency"
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."commission_payroll_lines"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."commission_payroll_lines"(uuid, date, date) to authenticated, service_role;

-- The period engine's close step for a commission period (ADR 0197): builds
-- and finalizes every seller's statement for the range, so a closed period
-- has no accrued commission outside a locked statement.
create or replace function "better_supabase"."commission_close_range"(tenant uuid, starts_on date, ends_on date)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row record;
  v_id uuid;
begin
  for v_row in
    select distinct x."seller_id" as seller, x."currency" as currency from "better_supabase"."commissions" x
    where x."tenant_id" = commission_close_range.tenant and x."status" = 'accrued' and x."statement_id" is null
      and x."occurred_on" between commission_close_range.starts_on and commission_close_range.ends_on
  loop
    perform "better_supabase"."commission_statement_build"(commission_close_range.tenant, v_row.seller, v_row.currency, commission_close_range.starts_on, commission_close_range.ends_on);
  end loop;
  for v_id in
    select x."id" from "better_supabase"."commission_statements" x
    where x."tenant_id" = commission_close_range.tenant and x."status" = 'open'
      and x."starts_on" >= commission_close_range.starts_on and x."ends_on" <= commission_close_range.ends_on
  loop
    perform "better_supabase"."commission_statement_finalize"(v_id);
  end loop;
end;
$$;
revoke execute on function "better_supabase"."commission_close_range"(uuid, date, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_close_range"(uuid, date, date) to service_role;

-- Keeps a plan's current terms as a version. bump moves the plan to its next
-- version first. Only functions of this schema call it.
create or replace function "better_supabase"."commission_plan_version"(plan_id uuid, bump boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if commission_plan_version.bump then
    update "better_supabase"."commission_plans" x set "version" = x."version" + 1 where x."id" = commission_plan_version.plan_id;
  end if;
  insert into "better_supabase"."commission_plan_versions" ("tenant_id", "plan_id", "version", "name", "kind", "rate_bps", "tiers", "clawback_days")
  select x."tenant_id", x."id", x."version", x."name", x."kind", x."rate_bps", x."tiers", x."clawback_days"
  from "better_supabase"."commission_plans" x where x."id" = commission_plan_version.plan_id
    and not exists (select 1 from "better_supabase"."commission_plan_versions" y where y."plan_id" = x."id" and y."version" = x."version");
end;
$$;
revoke execute on function "better_supabase"."commission_plan_version"(uuid, boolean) from public, anon, authenticated;

-- Sets how many days after a sale a cancellation takes the commission back,
-- or null for no clawback. It is a new version of the plan: commissions
-- already accrued keep the version that priced them. Needs commissions.manage.
create or replace function "better_supabase"."set_commission_plan_clawback"(plan_id uuid, clawback_days integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."commission_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_plan from "better_supabase"."commission_plans" x where x."id" = set_commission_plan_clawback.plan_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_plan."tenant_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if set_commission_plan_clawback.clawback_days is not null and set_commission_plan_clawback.clawback_days not between 1 and 3650 then
    raise exception 'clawback_days is from 1 to 3650, or null for none' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  update "better_supabase"."commission_plans" x set "clawback_days" = set_commission_plan_clawback.clawback_days, "updated_at" = now()
    where x."id" = v_plan."id";
  perform "better_supabase"."commission_plan_version"(v_plan."id", true);
  select * into v_plan from "better_supabase"."commission_plans" x where x."id" = v_plan."id";
  return jsonb_build_object('id', v_plan."id", 'version', v_plan."version", 'clawbackDays', v_plan."clawback_days");
end;
$$;
revoke execute on function "better_supabase"."set_commission_plan_clawback"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."set_commission_plan_clawback"(uuid, integer) to authenticated, service_role;

-- The versions of a plan, newest first.
create or replace function "better_supabase"."list_commission_plan_versions"(plan_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."commission_plans" x where x."id" = list_commission_plan_versions.plan_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('version', y."version", 'name', y."name", 'kind', y."kind", 'rateBps', y."rate_bps", 'tiers', y."tiers", 'clawbackDays', y."clawback_days", 'createdAt', y."created_at") order by y."version" desc)
    from "better_supabase"."commission_plan_versions" y where y."plan_id" = list_commission_plan_versions.plan_id), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_commission_plan_versions"(uuid) from public, anon;
grant execute on function "better_supabase"."list_commission_plan_versions"(uuid) to authenticated, service_role;

-- Creates a payout plan, or changes the one with plan_id: hold_days is how
-- many days after a sale its commission can go on a statement. Needs
-- commissions.manage.
create or replace function "better_supabase"."upsert_commission_payout_plan"(tenant uuid, name text, hold_days integer, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_payout_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_payout_plan.name), '') is null or length(trim(upsert_commission_payout_plan.name)) > 200
    or upsert_commission_payout_plan.hold_days is null or upsert_commission_payout_plan.hold_days not between 0 and 3650 then
    raise exception 'a payout plan needs a name and hold_days from 0 to 3650' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_payout_plan.plan_id is null then
    insert into "better_supabase"."commission_payout_plans" ("tenant_id", "name", "hold_days", "archived_at")
    values (upsert_commission_payout_plan.tenant, trim(upsert_commission_payout_plan.name), upsert_commission_payout_plan.hold_days, case when upsert_commission_payout_plan.archived then now() end)
    returning * into v_row;
  else
    update "better_supabase"."commission_payout_plans" x set "name" = trim(upsert_commission_payout_plan.name), "hold_days" = upsert_commission_payout_plan.hold_days,
      "archived_at" = case when upsert_commission_payout_plan.archived then coalesce(x."archived_at", now()) end, "updated_at" = now()
    where x."id" = upsert_commission_payout_plan.plan_id and x."tenant_id" = upsert_commission_payout_plan.tenant
    returning * into v_row;
    if not found then
      raise exception 'no such payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'holdDays', v_row."hold_days", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a payout plan from starts_on until ends_on. Needs
-- commissions.manage.
create or replace function "better_supabase"."assign_commission_payout_plan"(tenant uuid, plan_id uuid, seller_id uuid, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_payout_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_payout_plan.seller_id is null
    or (assign_commission_payout_plan.ends_on is not null and assign_commission_payout_plan.ends_on < coalesce(assign_commission_payout_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."commission_payout_plans" x
    where x."id" = assign_commission_payout_plan.plan_id and x."tenant_id" = assign_commission_payout_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."commission_payout_assignments" ("tenant_id", "plan_id", "seller_id", "starts_on", "ends_on")
  values (assign_commission_payout_plan.tenant, assign_commission_payout_plan.plan_id, assign_commission_payout_plan.seller_id,
    coalesce(assign_commission_payout_plan.starts_on, current_date), assign_commission_payout_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on");
end;
$$;
revoke execute on function "better_supabase"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) from public, anon;
grant execute on function "better_supabase"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) to authenticated, service_role;

-- The hold in days a seller's payout plan gives a sale on a date; 0 without one.
create or replace function "better_supabase"."commission_payout_hold"(tenant uuid, seller_id uuid, on_date date)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select y."hold_days" from "better_supabase"."commission_payout_assignments" x
    join "better_supabase"."commission_payout_plans" y on y."id" = x."plan_id" and y."archived_at" is null
    where x."tenant_id" = commission_payout_hold.tenant and x."seller_id" = commission_payout_hold.seller_id
      and x."starts_on" <= commission_payout_hold.on_date and (x."ends_on" is null or x."ends_on" >= commission_payout_hold.on_date)
    order by x."starts_on" desc, x."created_at" desc
    limit 1
  ), 0)
$$;
revoke execute on function "better_supabase"."commission_payout_hold"(uuid, uuid, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_payout_hold"(uuid, uuid, date) to service_role;

-- Takes back the commissions earned on a record that was cancelled inside the
-- clawback term of the plan version that priced them: cancelled_on (default
-- today) is at most clawback_days after the sale. A commission that is not on
-- a finalized or paid statement is reversed. One that is on one is reversed on
-- the ledger and its amount comes off the seller's next statement. Calling it
-- again changes nothing. Returns the clawbacks. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."clawback_commissions"(tenant uuid, source_type text, source_id text, cancelled_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_claw "better_supabase"."commission_clawbacks";
  v_on date := coalesce(clawback_commissions.cancelled_on, current_date);
  v_days integer;
  v_status text;
  v_tx uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (clawback_commissions.tenant is not null and coalesce(better_supabase.can('tenant', clawback_commissions.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to claw back commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  for v_entry in
    select * from "better_supabase"."commissions" x
    where x."tenant_id" = clawback_commissions.tenant and x."source_type" = clawback_commissions.source_type
      and x."source_id" = clawback_commissions.source_id and x."status" = 'accrued'
    order by x."created_at", x."id"
    for update
  loop
    select coalesce(y."clawback_days", null) into v_days from "better_supabase"."commission_plan_versions" y
      where y."plan_id" = v_entry."plan_id" and y."version" = coalesce(v_entry."plan_version", 1);
    if not found then
      select x."clawback_days" into v_days from "better_supabase"."commission_plans" x where x."id" = v_entry."plan_id";
    end if;
    continue when v_days is null or v_on > v_entry."occurred_on" + v_days;
    v_status := null;
    if v_entry."statement_id" is not null then
      select y."status" into v_status from "better_supabase"."commission_statements" y where y."id" = v_entry."statement_id";
    end if;
    if v_status is null or v_status = 'open' then
      perform "better_supabase"."reverse_commission"(v_entry."id", coalesce(clawback_commissions.reason, 'Clawback after a cancellation'));
      insert into "better_supabase"."commission_clawbacks" ("tenant_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status")
      values (v_entry."tenant_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'reversed')
      returning * into v_claw;
    else
      v_tx := "better_supabase"."ledger_post"(v_entry."tenant_id", 'commission.clawback',
        (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
          from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
        'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(clawback_commissions.reason), ''),
        'commission-clawback:' || v_entry."id"::text, null,
        jsonb_build_object('clawback', true, 'reason', nullif(trim(clawback_commissions.reason), '')),
        v_entry."ledger_transaction_id");
      insert into "better_supabase"."commission_clawbacks" ("tenant_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status", "ledger_transaction_id")
      values (v_entry."tenant_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'netted', v_tx)
      returning * into v_claw;
    end if;
    null;
    v_out := v_out || jsonb_build_object('id', v_claw."id", 'organizationId', v_claw."tenant_id", 'commissionId', v_claw."commission_id", 'sellerId', v_claw."seller_id", 'amount', v_claw."amount"::text, 'currency', v_claw."currency", 'cancelledOn', v_claw."cancelled_on", 'reason', v_claw."reason", 'status', v_claw."status", 'statementId', v_claw."statement_id", 'createdAt', v_claw."created_at");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."clawback_commissions"(uuid, text, text, date, text) from public, anon;
grant execute on function "better_supabase"."clawback_commissions"(uuid, text, text, date, text) to authenticated, service_role;

-- The clawbacks of an organization, newest first; a seller sees their own.
create or replace function "better_supabase"."list_commission_clawbacks"(tenant uuid, seller_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_clawbacks.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_clawbacks.tenant, 'commissions.read'), false)));
begin
  if not v_all and (list_commission_clawbacks.seller_id is distinct from auth.uid()) then
    raise exception 'not allowed to read commission clawbacks' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', z."id", 'organizationId', z."tenant_id", 'commissionId', z."commission_id", 'sellerId', z."seller_id", 'amount', z."amount"::text, 'currency', z."currency", 'cancelledOn', z."cancelled_on", 'reason', z."reason", 'status', z."status", 'statementId', z."statement_id", 'createdAt', z."created_at") order by z."created_at" desc, z."id") from "better_supabase"."commission_clawbacks" z
    where z."tenant_id" = list_commission_clawbacks.tenant
      and (list_commission_clawbacks.seller_id is null or z."seller_id" = list_commission_clawbacks.seller_id)
      and (v_all or z."seller_id" = auth.uid())), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_commission_clawbacks"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_commission_clawbacks"(uuid, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."commission_plans" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_plans" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_plans" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_plans" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_plan_versions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_plan_versions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_plan_versions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_plan_versions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_payout_plans" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_payout_plans" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_payout_plans" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_payout_plans" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_payout_assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_payout_assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_payout_assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_payout_assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_clawbacks" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_clawbacks" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_clawbacks" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_clawbacks" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_assignments" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_assignments" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_assignments" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_assignments" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commissions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commissions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commissions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commissions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."commission_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."commission_payout_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block-data commissions
-- @bsb-hash sha256:817e70daac986addaf1de50e6c6a05c808ddf586ef2f8008e6c6dc9ddf58053e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('commissions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block commissions@1 managed
-- @bsb-hash sha256:16191d136982be2e33cd2e1ff153516ede4057c6ab3a51db20f379b697a07a19
-- Commission plans (flat or marginal tiers) assigned to sellers, commissions accrued on the ledger from paid records, statements per period with a payout, and the lines payroll adds.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Commission plans (flat rate or marginal tiers), their assignments to sellers,
-- the commissions accrued from paid records and the statements that collect
-- a seller's commissions per period. Amounts are bigint minor units.
create table "better_supabase"."commission_plans" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "name" text not null constraint bsb_commission_plans_name_check check (length("name") >= 1 and length("name") <= 200),
  "kind" text not null constraint bsb_commission_plans_kind_check check ("kind" in ('flat', 'tiered')),
  -- A flat plan's rate in basis points (100 is 1%).
  "rate_bps" integer constraint bsb_commission_plans_rate_bps_check check ("rate_bps" >= 0 and "rate_bps" <= 10000),
  -- A tiered plan's marginal tiers: [{ "upTo": 100000, "bps": 500 }, { "upTo": null, "bps": 800 }].
  "tiers" jsonb constraint bsb_commission_plans_tiers_check check ("tiers" is null or jsonb_typeof("tiers") = 'array'),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "id"),
  constraint bsb_commission_plans_check check (("kind" = 'flat' and "rate_bps" is not null and "tiers" is null)
    or ("kind" = 'tiered' and "rate_bps" is null and "tiers" is not null))
);
create index "commission_plans_tenant_idx" on "better_supabase"."commission_plans" ("org_id", "created_at" desc, "id" desc);
alter table "better_supabase"."commission_plans" enable row level security;
revoke all on "better_supabase"."commission_plans" from public, anon, authenticated;
grant select on "better_supabase"."commission_plans" to authenticated;
grant all on "better_supabase"."commission_plans" to service_role;
create policy bsb_commission_plans_read on "better_supabase"."commission_plans"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

create table "better_supabase"."commission_assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  -- A plan for one record, such as a customer, over the seller's own plan.
  "subject_type" text,
  "subject_id" text,
  "starts_on" date not null default current_date,
  "ends_on" date,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_assignments_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_commission_assignments_check1 check ("ends_on" is null or "ends_on" >= "starts_on"),
  foreign key ("org_id", "plan_id") references "better_supabase"."commission_plans" ("org_id", "id") on delete cascade
);
create index "commission_assignments_plan_idx" on "better_supabase"."commission_assignments" ("org_id", "plan_id");
create index "commission_assignments_plan_lookup_idx" on "better_supabase"."commission_assignments" ("plan_id");
create index "commission_assignments_seller_idx" on "better_supabase"."commission_assignments" ("org_id", "seller_id", "starts_on" desc);
alter table "better_supabase"."commission_assignments" enable row level security;
revoke all on "better_supabase"."commission_assignments" from public, anon, authenticated;
grant select on "better_supabase"."commission_assignments" to authenticated;
grant all on "better_supabase"."commission_assignments" to service_role;
create policy bsb_commission_assignments_read on "better_supabase"."commission_assignments"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

create table "better_supabase"."commission_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "seller_id" uuid not null,
  "currency" text not null constraint bsb_commission_statements_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "starts_on" date not null,
  "ends_on" date not null,
  "status" text not null default 'open' constraint bsb_commission_statements_status_check check ("status" in ('open', 'finalized', 'paid')),
  "total" bigint not null default 0,
  -- The ledger transaction that paid the statement out.
  "ledger_transaction_id" uuid,
  "finalized_at" timestamptz,
  "paid_at" timestamptz,
  "paid_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_statements_check check ("ends_on" >= "starts_on"),
  unique ("org_id", "id"),
  unique ("org_id", "seller_id", "currency", "starts_on")
);
create index "commission_statements_range_idx" on "better_supabase"."commission_statements" ("org_id", "ends_on", "status");
alter table "better_supabase"."commission_statements" enable row level security;
revoke all on "better_supabase"."commission_statements" from public, anon, authenticated;
grant select on "better_supabase"."commission_statements" to authenticated;
grant all on "better_supabase"."commission_statements" to service_role;
create policy bsb_commission_statements_read on "better_supabase"."commission_statements"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

create table "better_supabase"."commissions" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  -- The record the commission was earned on, such as invoices and its id.
  "source_type" text not null constraint bsb_commissions_source_type_check check (length("source_type") >= 1 and length("source_type") <= 100),
  "source_id" text not null constraint bsb_commissions_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200),
  -- What the percentage was taken of, and what it came to, in minor units.
  "basis" bigint not null constraint bsb_commissions_basis_check check ("basis" > 0),
  "amount" bigint not null constraint bsb_commissions_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_commissions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "occurred_on" date not null,
  "status" text not null default 'accrued' constraint bsb_commissions_status_check check ("status" in ('accrued', 'reversed')),
  "statement_id" uuid,
  "ledger_transaction_id" uuid,
  "reversed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("org_id", "source_type", "source_id", "seller_id"),
  foreign key ("org_id", "plan_id") references "better_supabase"."commission_plans" ("org_id", "id") on delete no action,
  foreign key ("org_id", "statement_id") references "better_supabase"."commission_statements" ("org_id", "id") on delete no action
);
create index "commissions_seller_idx" on "better_supabase"."commissions" ("org_id", "seller_id", "currency", "occurred_on");
create index "commissions_statement_idx" on "better_supabase"."commissions" ("org_id", "statement_id");
create index "commissions_statement_lookup_idx" on "better_supabase"."commissions" ("statement_id", "status") where "statement_id" is not null;
create index "commissions_plan_idx" on "better_supabase"."commissions" ("org_id", "plan_id");
alter table "better_supabase"."commissions" enable row level security;
revoke all on "better_supabase"."commissions" from public, anon, authenticated;
grant select on "better_supabase"."commissions" to authenticated;
grant all on "better_supabase"."commissions" to service_role;
create policy bsb_commissions_read on "better_supabase"."commissions"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- Versioned plans: every change of a plan keeps the version it replaced.
-- clawback_days is how long after the sale a cancellation takes the
-- commission back. payable_on is when a commission can go on a statement:
-- the sale's date plus the seller's payout plan hold. plan_version is the
-- plan version that priced a commission.
alter table "better_supabase"."commission_plans" add column "clawback_days" integer constraint bsb_commission_plans_clawback_days_check check ("clawback_days" is null or "clawback_days" >= 1 and "clawback_days" <= 3650);
alter table "better_supabase"."commission_plans" add column "version" integer not null default 1;
alter table "better_supabase"."commissions" add column "payable_on" date;
alter table "better_supabase"."commissions" add column "plan_version" integer;

create table "better_supabase"."commission_plan_versions" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "plan_id" uuid not null,
  "version" integer not null constraint bsb_commission_plan_versions_version_check check ("version" > 0),
  "name" text not null,
  "kind" text not null,
  "rate_bps" integer,
  "tiers" jsonb,
  "clawback_days" integer,
  "created_at" timestamptz not null default now(),
  unique ("plan_id", "version"),
  foreign key ("org_id", "plan_id") references "better_supabase"."commission_plans" ("org_id", "id") on delete cascade
);
create index "commission_plan_versions_tenant_idx" on "better_supabase"."commission_plan_versions" ("org_id", "plan_id");
alter table "better_supabase"."commission_plan_versions" enable row level security;
revoke all on "better_supabase"."commission_plan_versions" from public, anon, authenticated;
grant select on "better_supabase"."commission_plan_versions" to authenticated;
grant all on "better_supabase"."commission_plan_versions" to service_role;
create policy bsb_commission_plan_versions_read on "better_supabase"."commission_plan_versions"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

-- Payout plans say when an earned commission can be paid out: hold_days after
-- the sale. They are assigned to sellers apart from the plans that earn.
create table "better_supabase"."commission_payout_plans" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "name" text not null constraint bsb_commission_payout_plans_name_check check (length("name") >= 1 and length("name") <= 200),
  "hold_days" integer not null constraint bsb_commission_payout_plans_hold_days_check check ("hold_days" >= 0 and "hold_days" <= 3650),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "id")
);
create index "commission_payout_plans_tenant_idx" on "better_supabase"."commission_payout_plans" ("org_id", "created_at" desc);
alter table "better_supabase"."commission_payout_plans" enable row level security;
revoke all on "better_supabase"."commission_payout_plans" from public, anon, authenticated;
grant select on "better_supabase"."commission_payout_plans" to authenticated;
grant all on "better_supabase"."commission_payout_plans" to service_role;
create policy bsb_commission_payout_plans_read on "better_supabase"."commission_payout_plans"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))));

create table "better_supabase"."commission_payout_assignments" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "plan_id" uuid not null,
  "seller_id" uuid not null,
  "starts_on" date not null default current_date,
  "ends_on" date,
  "created_at" timestamptz not null default now(),
  constraint bsb_commission_payout_assignments_check check ("ends_on" is null or "ends_on" >= "starts_on"),
  foreign key ("org_id", "plan_id") references "better_supabase"."commission_payout_plans" ("org_id", "id") on delete cascade
);
create index "commission_payout_assignments_seller_idx" on "better_supabase"."commission_payout_assignments" ("org_id", "seller_id", "starts_on" desc);
create index "commission_payout_assignments_plan_idx" on "better_supabase"."commission_payout_assignments" ("org_id", "plan_id");
alter table "better_supabase"."commission_payout_assignments" enable row level security;
revoke all on "better_supabase"."commission_payout_assignments" from public, anon, authenticated;
grant select on "better_supabase"."commission_payout_assignments" to authenticated;
grant all on "better_supabase"."commission_payout_assignments" to service_role;
create policy bsb_commission_payout_assignments_read on "better_supabase"."commission_payout_assignments"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission taken back after the sale was cancelled inside the plan's
-- clawback term. reversed: the commission was still open and is reversed.
-- netted: it was already on a finalized or paid statement, so the amount comes
-- off the seller's next statement. applied: that statement took it.
create table "better_supabase"."commission_clawbacks" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "commission_id" uuid not null unique references "better_supabase"."commissions" ("id") on delete no action,
  "seller_id" uuid not null,
  "amount" bigint not null constraint bsb_commission_clawbacks_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_commission_clawbacks_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "cancelled_on" date not null,
  "reason" text constraint bsb_commission_clawbacks_reason_check check ("reason" is null or length("reason") <= 500),
  "status" text not null constraint bsb_commission_clawbacks_status_check check ("status" in ('reversed', 'netted', 'applied')),
  "statement_id" uuid,
  "ledger_transaction_id" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("org_id", "statement_id") references "better_supabase"."commission_statements" ("org_id", "id") on delete no action
);
create index "commission_clawbacks_seller_idx" on "better_supabase"."commission_clawbacks" ("org_id", "seller_id", "currency", "status");
create index "commission_clawbacks_statement_idx" on "better_supabase"."commission_clawbacks" ("org_id", "statement_id");
alter table "better_supabase"."commission_clawbacks" enable row level security;
revoke all on "better_supabase"."commission_clawbacks" from public, anon, authenticated;
grant select on "better_supabase"."commission_clawbacks" to authenticated;
grant all on "better_supabase"."commission_clawbacks" to service_role;
create policy bsb_commission_clawbacks_read on "better_supabase"."commission_clawbacks"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()));

-- A commission as a bigint of minor units. A flat plan takes rate_bps of the
-- basis. A tiered plan takes each tier's bps of the part of the seller's
-- cumulative basis inside the tier, so prior is what the seller sold earlier
-- in the same month. The tiers are marginal and the last one has no upTo.
create or replace function "better_supabase"."commission_amount"(kind text, rate_bps integer, tiers jsonb, prior bigint, basis bigint)
returns bigint
language plpgsql
immutable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tier jsonb;
  v_lower numeric := 0;
  v_upper numeric;
  v_before numeric := 0;
  v_after numeric := 0;
begin
  if commission_amount.kind = 'flat' then
    return round(commission_amount.basis * commission_amount.rate_bps / 10000.0)::bigint;
  end if;
  for v_tier in
    select t.value from jsonb_array_elements(commission_amount.tiers) with ordinality as t(value, n) order by t.n
  loop
    v_upper := (v_tier ->> 'upTo')::numeric;
    v_before := v_before + greatest(0, least(coalesce(v_upper, commission_amount.prior), commission_amount.prior) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    v_after := v_after + greatest(0, least(coalesce(v_upper, commission_amount.prior + commission_amount.basis), commission_amount.prior + commission_amount.basis) - v_lower) * (v_tier ->> 'bps')::numeric / 10000.0;
    exit when v_upper is null;
    v_lower := v_upper;
  end loop;
  return round(v_after)::bigint - round(v_before)::bigint;
end;
$$;
revoke execute on function "better_supabase"."commission_amount"(text, integer, jsonb, bigint, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_amount"(text, integer, jsonb, bigint, bigint) to service_role;

-- Whether tiers is a list of { upTo, bps } with rising upTo values and one
-- last tier without upTo.
create or replace function "better_supabase"."commission_tiers_valid"(tiers jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_tier jsonb;
  v_last numeric := 0;
  v_count integer;
  v_n integer := 0;
begin
  if jsonb_typeof(commission_tiers_valid.tiers) is distinct from 'array' then
    return false;
  end if;
  v_count := jsonb_array_length(commission_tiers_valid.tiers);
  if v_count = 0 or v_count > 50 then
    return false;
  end if;
  for v_tier in select t.value from jsonb_array_elements(commission_tiers_valid.tiers) with ordinality as t(value, n) order by t.n loop
    v_n := v_n + 1;
    if jsonb_typeof(v_tier) is distinct from 'object'
      or coalesce(v_tier ->> 'bps', '') !~ '^[0-9]{1,5}$' or (v_tier ->> 'bps')::integer > 10000 then
      return false;
    end if;
    if v_tier ->> 'upTo' is null then
      return v_n = v_count;
    end if;
    if v_tier ->> 'upTo' !~ '^[0-9]{1,18}$' or (v_tier ->> 'upTo')::numeric <= v_last then
      return false;
    end if;
    v_last := (v_tier ->> 'upTo')::numeric;
  end loop;
  return false;
end;
$$;
revoke execute on function "better_supabase"."commission_tiers_valid"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_tiers_valid"(jsonb) to service_role;

-- Creates a plan, or changes the one with plan_id. A flat plan sets rate_bps, a
-- tiered plan sets tiers. archived hides a plan from new assignments. Needs
-- commissions.manage.
create or replace function "better_supabase"."upsert_commission_plan"(tenant uuid, name text, kind text, rate_bps integer default null, tiers jsonb default null, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."commission_plans";
  v_created boolean := upsert_commission_plan.plan_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_plan.name), '') is null or length(trim(upsert_commission_plan.name)) > 200 then
    raise exception 'a plan needs a name of at most 200 characters' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_plan.kind = 'flat' then
    if upsert_commission_plan.rate_bps is null or upsert_commission_plan.rate_bps not between 0 and 10000 or upsert_commission_plan.tiers is not null then
      raise exception 'a flat plan takes rate_bps from 0 to 10000 and no tiers' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  elsif upsert_commission_plan.kind = 'tiered' then
    if upsert_commission_plan.rate_bps is not null or not "better_supabase"."commission_tiers_valid"(upsert_commission_plan.tiers) then
      raise exception 'a tiered plan takes rising { upTo, bps } tiers with a last tier that has no upTo' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
  else
    raise exception 'a plan is flat or tiered' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_created then
    insert into "better_supabase"."commission_plans" ("org_id", "name", "kind", "rate_bps", "tiers", "archived_at")
    values (upsert_commission_plan.tenant, trim(upsert_commission_plan.name), upsert_commission_plan.kind, upsert_commission_plan.rate_bps, upsert_commission_plan.tiers,
      case when upsert_commission_plan.archived then now() end)
    returning * into v_plan;
    perform "better_supabase"."commission_plan_version"(v_plan."id", false);
    null;
  else
    update "better_supabase"."commission_plans" x set "name" = trim(upsert_commission_plan.name), "kind" = upsert_commission_plan.kind,
      "rate_bps" = upsert_commission_plan.rate_bps, "tiers" = upsert_commission_plan.tiers,
      "archived_at" = case when upsert_commission_plan.archived then coalesce(x."archived_at", now()) end,
      "updated_at" = now()
    where x."id" = upsert_commission_plan.plan_id and x."org_id" = upsert_commission_plan.tenant
    returning * into v_plan;
    if not found then
      raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
    perform "better_supabase"."commission_plan_version"(v_plan."id", true);
    select * into v_plan from "better_supabase"."commission_plans" x where x."id" = v_plan."id";
    null;
  end if;
  return jsonb_build_object('id', v_plan."id", 'organizationId', v_plan."org_id", 'name', v_plan."name", 'kind', v_plan."kind", 'rateBps', v_plan."rate_bps", 'tiers', v_plan."tiers", 'archivedAt', v_plan."archived_at", 'createdAt', v_plan."created_at", 'updatedAt', v_plan."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_commission_plan"(uuid, text, text, integer, jsonb, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a plan from starts_on until ends_on. With a subject the
-- plan applies to sales on that record only, and wins over the seller's own
-- plan. Needs commissions.manage.
create or replace function "better_supabase"."assign_commission_plan"(tenant uuid, plan_id uuid, seller_id uuid, subject_type text default null, subject_id text default null, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_plan.seller_id is null or (assign_commission_plan.subject_type is null) <> (assign_commission_plan.subject_id is null)
    or (assign_commission_plan.ends_on is not null and assign_commission_plan.ends_on < coalesce(assign_commission_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller, a subject with both parts and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."commission_plans" x
    where x."id" = assign_commission_plan.plan_id and x."org_id" = assign_commission_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."commission_assignments" ("org_id", "plan_id", "seller_id", "subject_type", "subject_id", "starts_on", "ends_on")
  values (assign_commission_plan.tenant, assign_commission_plan.plan_id, assign_commission_plan.seller_id, assign_commission_plan.subject_type,
    assign_commission_plan.subject_id, coalesce(assign_commission_plan.starts_on, current_date), assign_commission_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) from public, anon;
grant execute on function "better_supabase"."assign_commission_plan"(uuid, uuid, uuid, text, text, date, date) to authenticated, service_role;

-- Ends an assignment today. Needs commissions.manage.
create or replace function "better_supabase"."end_commission_assignment"(assignment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."commission_assignments" x where x."id" = end_commission_assignment.assignment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'commissions.read'), false))) then
    raise exception 'no such assignment' using errcode = 'P0002', hint = 'COMMISSION_ASSIGNMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  update "better_supabase"."commission_assignments" x set "ends_on" = greatest(current_date, x."starts_on")
  where x."id" = v_row."id" and (x."ends_on" is null or x."ends_on" > current_date)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."end_commission_assignment"(uuid) from public, anon;
grant execute on function "better_supabase"."end_commission_assignment"(uuid) to authenticated, service_role;

-- The plan that applies to a seller on a date: the one assigned for the
-- subject, else the seller's own. Null when the seller has none.
create or replace function "better_supabase"."commission_plan_for"(tenant uuid, seller_id uuid, subject_type text, subject_id text, on_date date)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."plan_id" from "better_supabase"."commission_assignments" x
  join "better_supabase"."commission_plans" y on y."id" = x."plan_id" and y."archived_at" is null
  where x."org_id" = commission_plan_for.tenant and x."seller_id" = commission_plan_for.seller_id
    and x."starts_on" <= commission_plan_for.on_date and (x."ends_on" is null or x."ends_on" >= commission_plan_for.on_date)
    and (x."subject_type" is null or (x."subject_type" = commission_plan_for.subject_type and x."subject_id" = commission_plan_for.subject_id))
  order by (x."subject_type" is not null) desc, x."starts_on" desc, x."created_at" desc
  limit 1
$$;
revoke execute on function "better_supabase"."commission_plan_for"(uuid, uuid, text, text, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_plan_for"(uuid, uuid, text, text, date) to service_role;

-- Accrues a commission without checking the caller: the invoice trigger and
-- accrue_commission call it. It returns the earlier commission of the same
-- seller on the same record, or null when the seller has no plan or the
-- commission rounds to nothing. The ledger moves the amount from the
-- commission expense account to the seller's payable account.
create or replace function "better_supabase"."commission_accrue"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_plan "better_supabase"."commission_plans";
  v_on date := coalesce(commission_accrue.occurred_on, current_date);
  v_currency text := upper(commission_accrue.currency);
  v_prior bigint;
  v_amount bigint;
  v_tx uuid;
  v_kind text;
  v_rate integer;
  v_tiers jsonb;
  v_version integer;
begin
  if commission_accrue.seller_id is null or nullif(trim(commission_accrue.source_type), '') is null
    or nullif(trim(commission_accrue.source_id), '') is null or coalesce(commission_accrue.basis, 0) <= 0
    or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a commission needs a seller, a source, a positive basis and a currency code' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(commission_accrue.tenant::text || commission_accrue.seller_id::text, 0));
  select * into v_entry from "better_supabase"."commissions" x
  where x."org_id" = commission_accrue.tenant and x."source_type" = commission_accrue.source_type
    and x."source_id" = commission_accrue.source_id and x."seller_id" = commission_accrue.seller_id;
  if found then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."org_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  select y.* into v_plan from "better_supabase"."commission_plans" y
  where y."id" = "better_supabase"."commission_plan_for"(commission_accrue.tenant, commission_accrue.seller_id, commission_accrue.subject_type, commission_accrue.subject_id, v_on);
  if not found then
    return null;
  end if;
  select coalesce(sum(x."basis"), 0) into v_prior from "better_supabase"."commissions" x
  where x."org_id" = commission_accrue.tenant and x."seller_id" = commission_accrue.seller_id
    and x."plan_id" = v_plan."id" and x."currency" = v_currency and x."status" = 'accrued'
    and date_trunc('month', x."occurred_on"::timestamp) = date_trunc('month', v_on::timestamp);
  -- The plan version in force on the sale's date prices it; a sale dated
  -- before the first version takes the first.
  select y."version", y."kind", y."rate_bps", y."tiers"
    into v_version, v_kind, v_rate, v_tiers
    from "better_supabase"."commission_plan_versions" y
    where y."plan_id" = v_plan."id" and y."created_at"::date <= v_on
    order by y."version" desc limit 1;
  if v_version is null then
    select y."version", y."kind", y."rate_bps", y."tiers"
      into v_version, v_kind, v_rate, v_tiers
      from "better_supabase"."commission_plan_versions" y
      where y."plan_id" = v_plan."id"
      order by y."version" limit 1;
  end if;
  if v_version is null then
    v_version := v_plan."version";
    v_kind := v_plan."kind";
    v_rate := v_plan."rate_bps";
    v_tiers := v_plan."tiers";
  end if;
  v_amount := "better_supabase"."commission_amount"(v_kind, v_rate, v_tiers, v_prior, commission_accrue.basis);
  if v_amount <= 0 then
    return null;
  end if;
  v_tx := "better_supabase"."ledger_post"(commission_accrue.tenant, 'commission.accrual',
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'expense', 'commissions:expense:' || v_currency::text, 'Commissions', v_currency::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', (-v_amount)::text),
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(commission_accrue.tenant, 'payable', 'commissions:payable:' || commission_accrue.seller_id::text || ':' || v_currency::text, 'Commissions payable', v_currency::text, 0::smallint, null, null, commission_accrue.seller_id, true, 'commissions.read', 'commissions', null), 'amount', v_amount::text)),
    'commissions', commission_accrue.source_type || '/' || commission_accrue.source_id, null,
    'commission:' || commission_accrue.source_type || ':' || commission_accrue.source_id || ':' || commission_accrue.seller_id::text,
    v_on::timestamptz,
    jsonb_build_object('sellerId', commission_accrue.seller_id, 'planId', v_plan."id"));
  insert into "better_supabase"."commissions" ("org_id", "plan_id", "seller_id", "source_type", "source_id", "basis", "amount", "currency", "occurred_on", "ledger_transaction_id", "plan_version", "payable_on")
  values (commission_accrue.tenant, v_plan."id", commission_accrue.seller_id, commission_accrue.source_type, commission_accrue.source_id,
    commission_accrue.basis, v_amount, v_currency, v_on, v_tx, v_version, v_on + "better_supabase"."commission_payout_hold"(commission_accrue.tenant, commission_accrue.seller_id, v_on))
  returning * into v_entry;
  null;
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."org_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "better_supabase"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_accrue"(uuid, uuid, text, text, bigint, text, date, text, text) to service_role;

-- Accrues a commission for a seller on a record the app sold, such as an order
-- or a payment the invoice trigger does not see. basis is the amount in minor
-- units the plan takes its percentage of. Calling it again for the same seller
-- and record returns the first commission. Needs commissions.write.
create or replace function "better_supabase"."accrue_commission"(tenant uuid, seller_id uuid, source_type text, source_id text, basis bigint, currency text, occurred_on date default null, subject_type text default null, subject_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (accrue_commission.tenant is not null and coalesce(better_supabase.can('tenant', accrue_commission.tenant, 'commissions.write'), false))) then
    raise exception 'not allowed to accrue commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "better_supabase"."commission_accrue"(accrue_commission.tenant, accrue_commission.seller_id, accrue_commission.source_type, accrue_commission.source_id,
    accrue_commission.basis, accrue_commission.currency, accrue_commission.occurred_on, accrue_commission.subject_type, accrue_commission.subject_id);
end;
$$;
revoke execute on function "better_supabase"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) from public, anon;
grant execute on function "better_supabase"."accrue_commission"(uuid, uuid, text, text, bigint, text, date, text, text) to authenticated, service_role;

-- Reverses an accrued commission, for example after a refund. The ledger gets
-- the opposite transaction. A commission on a finalized or paid statement
-- can't be reversed. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."reverse_commission"(commission_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_entry from "better_supabase"."commissions" x where x."id" = reverse_commission.commission_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."org_id" is not null and coalesce(better_supabase.can('tenant', v_entry."org_id", 'commissions.read'), false))) then
    raise exception 'no such commission' using errcode = 'P0002', hint = 'COMMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_entry."org_id" is not null and coalesce(better_supabase.can('tenant', v_entry."org_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to reverse commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_entry."status" = 'reversed' then
    return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."org_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
  end if;
  if v_entry."statement_id" is not null then
    select y."status" into v_status from "better_supabase"."commission_statements" y where y."id" = v_entry."statement_id";
    if v_status <> 'open' then
      raise exception 'the commission is on a statement that is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
    end if;
  end if;
  perform "better_supabase"."ledger_post"(v_entry."org_id", 'commission.reversal',
    (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
      from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
    'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(reverse_commission.reason), ''),
    'commission-reversal:' || v_entry."id"::text, null,
    jsonb_build_object('reversal', true, 'reason', nullif(trim(reverse_commission.reason), '')),
    v_entry."ledger_transaction_id");
  update "better_supabase"."commissions" x set "status" = 'reversed', "reversed_at" = now()
  where x."id" = v_entry."id" returning * into v_entry;
  if v_entry."statement_id" is not null then
    update "better_supabase"."commission_statements" y set "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = y."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = y."id" and z."status" = 'applied'), 0))
    where y."id" = v_entry."statement_id";
  end if;
  null;
  return jsonb_build_object('id', v_entry."id", 'organizationId', v_entry."org_id", 'planId', v_entry."plan_id", 'sellerId', v_entry."seller_id", 'sourceType', v_entry."source_type", 'sourceId', v_entry."source_id", 'basis', v_entry."basis"::text, 'amount', v_entry."amount"::text, 'currency', v_entry."currency", 'occurredOn', v_entry."occurred_on", 'status', v_entry."status", 'statementId', v_entry."statement_id", 'ledgerTransactionId', v_entry."ledger_transaction_id", 'reversedAt', v_entry."reversed_at", 'createdAt', v_entry."created_at");
end;
$$;
revoke execute on function "better_supabase"."reverse_commission"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reverse_commission"(uuid, text) to authenticated, service_role;

-- Collects a seller's accrued commissions payable from starts_on to ends_on
-- (the sale's date, or with a payout plan its date plus the hold) that are on
-- no statement into the open statement of that range, takes the seller's
-- pending clawbacks off it, and updates its total. Without checking the caller: build_commission_statement
-- and the period close call it.
create or replace function "better_supabase"."commission_statement_build"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x
  where x."org_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."starts_on" = commission_statement_build.starts_on
  for update;
  if found and v_statement."status" <> 'open' then
    raise exception 'the statement of this range is no longer open' using errcode = '55000', hint = 'COMMISSION_STATEMENT_LOCKED';
  end if;
  if not found then
    insert into "better_supabase"."commission_statements" ("org_id", "seller_id", "currency", "starts_on", "ends_on")
    values (commission_statement_build.tenant, commission_statement_build.seller_id, commission_statement_build.currency,
      commission_statement_build.starts_on, commission_statement_build.ends_on)
    returning * into v_statement;
  end if;
  update "better_supabase"."commissions" x set "statement_id" = v_statement."id"
  where x."org_id" = commission_statement_build.tenant and x."seller_id" = commission_statement_build.seller_id
    and x."currency" = commission_statement_build.currency and x."status" = 'accrued' and x."statement_id" is null
    and coalesce(x."payable_on", x."occurred_on") between commission_statement_build.starts_on and commission_statement_build.ends_on;
  update "better_supabase"."commission_clawbacks" z set "statement_id" = v_statement."id", "status" = 'applied'
  where z."org_id" = commission_statement_build.tenant and z."seller_id" = commission_statement_build.seller_id and z."currency" = commission_statement_build.currency and z."status" = 'netted' and z."statement_id" is null;
  update "better_supabase"."commission_statements" x set "ends_on" = commission_statement_build.ends_on, "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id";
  return v_statement."id";
end;
$$;
revoke execute on function "better_supabase"."commission_statement_build"(uuid, uuid, text, date, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_statement_build"(uuid, uuid, text, date, date) to service_role;

-- Builds the statement of one seller and currency for a date range. Calling
-- it again adds commissions accrued since, until the statement is finalized.
-- Needs commissions.manage.
create or replace function "better_supabase"."build_commission_statement"(tenant uuid, seller_id uuid, currency text, starts_on date, ends_on date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_statement "better_supabase"."commission_statements";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (build_commission_statement.tenant is not null and coalesce(better_supabase.can('tenant', build_commission_statement.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to build commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if build_commission_statement.seller_id is null or upper(build_commission_statement.currency) !~ '^[A-Z]{3}$'
    or build_commission_statement.starts_on is null or build_commission_statement.ends_on is null
    or build_commission_statement.ends_on < build_commission_statement.starts_on then
    raise exception 'a statement needs a seller, a currency code and a range that ends on or after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  v_id := "better_supabase"."commission_statement_build"(build_commission_statement.tenant, build_commission_statement.seller_id,
    upper(build_commission_statement.currency), build_commission_statement.starts_on, build_commission_statement.ends_on);
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = v_id;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."org_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."build_commission_statement"(uuid, uuid, text, date, date) from public, anon;
grant execute on function "better_supabase"."build_commission_statement"(uuid, uuid, text, date, date) to authenticated, service_role;

-- Locks a statement: its commissions can't be reversed afterwards. Without
-- checking the caller; finalize_commission_statement and the period close
-- call it.
create or replace function "better_supabase"."commission_statement_finalize"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = commission_statement_finalize.statement_id for update;
  if not found then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if v_statement."status" <> 'open' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."org_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  update "better_supabase"."commission_statements" x set "status" = 'finalized', "finalized_at" = now(), "total" = (coalesce((select sum(e."amount") from "better_supabase"."commissions" e where e."statement_id" = x."id" and e."status" = 'accrued'), 0) - coalesce((select sum(z."amount") from "better_supabase"."commission_clawbacks" z where z."statement_id" = x."id" and z."status" = 'applied'), 0))
  where x."id" = v_statement."id" returning * into v_statement;
  null;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."org_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."commission_statement_finalize"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_statement_finalize"(uuid) to service_role;

-- Finalizes an open statement. Finalizing a finalized or paid statement
-- returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."finalize_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."org_id" into v_tenant from "better_supabase"."commission_statements" x where x."id" = finalize_commission_statement.statement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to finalize commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return "better_supabase"."commission_statement_finalize"(finalize_commission_statement.statement_id);
end;
$$;
revoke execute on function "better_supabase"."finalize_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."finalize_commission_statement"(uuid) to authenticated, service_role;

-- Pays a finalized statement out: the ledger moves the total from the
-- seller's payable account to the commissions paid account. Paying a paid
-- statement returns it unchanged. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."pay_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
  v_tx uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = pay_commission_statement.statement_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."org_id" is not null and coalesce(better_supabase.can('tenant', v_statement."org_id", 'commissions.read'), false))) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."org_id" is not null and coalesce(better_supabase.can('tenant', v_statement."org_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to pay commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_statement."status" = 'paid' then
    return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."org_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
  end if;
  if v_statement."status" <> 'finalized' then
    raise exception 'finalize the statement before paying it' using errcode = '55000', hint = 'COMMISSION_STATEMENT_OPEN';
  end if;
  if v_statement."total" > 0 then
    v_tx := "better_supabase"."ledger_post"(v_statement."org_id", 'commission.payout',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."org_id", 'payable', 'commissions:payable:' || v_statement."seller_id"::text || ':' || v_statement."currency"::text, 'Commissions payable', v_statement."currency"::text, 0::smallint, null, null, v_statement."seller_id", true, 'commissions.read', 'commissions', null), 'amount', (-v_statement."total")::text),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_statement."org_id", 'paid', 'commissions:paid:' || v_statement."currency"::text, 'Commissions paid', v_statement."currency"::text, 0::smallint, null, null, null, true, 'commissions.read', 'commissions', null), 'amount', v_statement."total"::text)),
      'commission-statements', v_statement."id"::text, null,
      'commission-statement:' || v_statement."id"::text, null,
      jsonb_build_object('sellerId', v_statement."seller_id"));
  end if;
  update "better_supabase"."commission_statements" x set "status" = 'paid', "paid_at" = now(), "paid_by" = auth.uid(), "ledger_transaction_id" = v_tx
  where x."id" = v_statement."id" returning * into v_statement;
  null;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."org_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at");
end;
$$;
revoke execute on function "better_supabase"."pay_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."pay_commission_statement"(uuid) to authenticated, service_role;

-- A statement with its commissions. Needs commissions.read, or the seller's
-- own statement.
create or replace function "better_supabase"."get_commission_statement"(statement_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_statement "better_supabase"."commission_statements";
begin
  select * into v_statement from "better_supabase"."commission_statements" x where x."id" = get_commission_statement.statement_id;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_statement."org_id" is not null and coalesce(better_supabase.can('tenant', v_statement."org_id", 'commissions.read'), false))) or v_statement."seller_id" = (select auth.uid())) then
    raise exception 'no such commission statement' using errcode = 'P0002', hint = 'COMMISSION_STATEMENT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."org_id", 'sellerId', v_statement."seller_id", 'currency', v_statement."currency", 'startsOn', v_statement."starts_on", 'endsOn', v_statement."ends_on", 'status', v_statement."status", 'total', v_statement."total"::text, 'ledgerTransactionId', v_statement."ledger_transaction_id", 'finalizedAt', v_statement."finalized_at", 'paidAt', v_statement."paid_at", 'paidBy', v_statement."paid_by", 'createdAt', v_statement."created_at") || jsonb_build_object('entries', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'planId', y."plan_id", 'sellerId', y."seller_id", 'sourceType', y."source_type", 'sourceId', y."source_id", 'basis', y."basis"::text, 'amount', y."amount"::text, 'currency', y."currency", 'occurredOn', y."occurred_on", 'status', y."status", 'statementId', y."statement_id", 'ledgerTransactionId', y."ledger_transaction_id", 'reversedAt', y."reversed_at", 'createdAt', y."created_at") order by y."occurred_on", y."created_at")
    from "better_supabase"."commissions" y where y."statement_id" = v_statement."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_commission_statement"(uuid) from public, anon;
grant execute on function "better_supabase"."get_commission_statement"(uuid) to authenticated, service_role;

-- An organization's statements, newest first. filters is { seller (a value or a
-- list), status (a value or a list), sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749). Needs commissions.read;
-- without it a member sees their own.
create or replace function "better_supabase"."list_commission_statements"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_statements.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_statements.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('endsOn', 'createdAt', 'total') then
    raise exception 'sort is one of endsOn, createdAt, total' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" >= (v_after ->> 0)::date and ((x."ends_on" > (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'endsOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."ends_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."ends_on" <= (v_after ->> 0)::date and ((x."ends_on" < (v_after ->> 0)::date) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."ends_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."ends_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" >= (v_after ->> 0)::numeric and ((x."total" > (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'total' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sellerId', x."seller_id", 'currency', x."currency", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'total', x."total"::text, 'ledgerTransactionId', x."ledger_transaction_id", 'finalizedAt', x."finalized_at", 'paidAt', x."paid_at", 'paidBy', x."paid_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."total")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."total" <= (v_after ->> 0)::numeric and ((x."total" < (v_after ->> 0)::numeric) or (x."total" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."total" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."total" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_statements" x
      where x."org_id" = list_commission_statements.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commission_statements"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commission_statements"(uuid, jsonb) to authenticated, service_role;

-- An organization's accrued commissions, newest first. filters is { seller (a
-- value or a list), status (a value or a list), sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749). Needs
-- commissions.read; without it a member sees their own.
create or replace function "better_supabase"."list_commissions"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commissions.filters, '{}'::jsonb);
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commissions.tenant is not null and coalesce(better_supabase.can('tenant', list_commissions.tenant, 'commissions.read'), false)));
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'seller') then
      raise exception 'facet is one of status, seller' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'seller' then (x."seller_id")::text end) as v
      from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('occurredOn', 'createdAt', 'amount') then
    raise exception 'sort is one of occurredOn, createdAt, amount' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" >= (v_after ->> 0)::date and ((x."occurred_on" > (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'occurredOn' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."occurred_on")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."occurred_on" <= (v_after ->> 0)::date and ((x."occurred_on" < (v_after ->> 0)::date) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."occurred_on" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."occurred_on" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."created_at")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" < (v_after ->> 1)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."created_at" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" >= (v_after ->> 0)::numeric and ((x."amount" > (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'planId', x."plan_id", 'sellerId', x."seller_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'basis', x."basis"::text, 'amount', x."amount"::text, 'currency', x."currency", 'occurredOn', x."occurred_on", 'status', x."status", 'statementId', x."statement_id", 'ledgerTransactionId', x."ledger_transaction_id", 'reversedAt', x."reversed_at", 'createdAt', x."created_at") as j, jsonb_build_array((x."amount")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_after is null or (x."amount" <= (v_after ->> 0)::numeric and ((x."amount" < (v_after ->> 0)::numeric) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" < (v_after ->> 1)::timestamptz) or (x."amount" = (v_after ->> 0)::numeric and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."amount" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commissions" x
      where x."org_id" = list_commissions.tenant
        and (v_all or x."seller_id" = (select auth.uid()))
        and (not (v_filters -> 'seller' is not null and jsonb_typeof(v_filters -> 'seller') <> 'null' and not (jsonb_typeof(v_filters -> 'seller') = 'array' and jsonb_array_length(v_filters -> 'seller') = 0)) or x."seller_id" = any((case when jsonb_typeof(v_filters -> 'seller') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'seller')) else array[v_filters ->> 'seller'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commissions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commissions"(uuid, jsonb) to authenticated, service_role;

-- An organization's plans and the assignments of each, newest first. filters
-- is { archived, sort, direction, facet, count, limit, after, paged,
-- total, totalCap } (ADR 0749). Needs commissions.read.
create or replace function "better_supabase"."list_commission_plans"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_commission_plans.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_plans.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_plans.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'COMMISSION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."commission_plans" x
      where x."org_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_plans" x
      where x."org_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'name') then
    raise exception 'sort is one of createdAt, name' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."org_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."org_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."org_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."org_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."org_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."org_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."org_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."org_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."org_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."org_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'kind', x."kind", 'rateBps', x."rate_bps", 'tiers', x."tiers", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('assignments', coalesce((
        select jsonb_agg(jsonb_build_object('id', a."id", 'organizationId', a."org_id", 'planId', a."plan_id", 'sellerId', a."seller_id", 'subjectType', a."subject_type", 'subjectId', a."subject_id", 'startsOn', a."starts_on", 'endsOn', a."ends_on", 'createdAt', a."created_at") order by a."starts_on" desc, a."created_at" desc)
        from "better_supabase"."commission_assignments" a where a."plan_id" = x."id"
      ), '[]'::jsonb)) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."commission_plans" x
      where x."org_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_after is null or (x."name" <= (v_after ->> 0)::text and ((x."name" < (v_after ->> 0)::text) or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."commission_plans" x
      where x."org_id" = list_commission_plans.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or x."archived_at" is null)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_commission_plans"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_commission_plans"(uuid, jsonb) to authenticated, service_role;

-- What payroll adds for commissions: one line per seller and currency with
-- the total of the finalized and paid statements that end from from_date to
-- to_date. A payroll run reads it as the service role, or as a member with
-- commissions.read; payroll-export does not collect it by itself. amount is
-- in minor units, as text.
create or replace function "better_supabase"."commission_payroll_lines"(tenant uuid, from_date date, to_date date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (commission_payroll_lines.tenant is not null and coalesce(better_supabase.can('tenant', commission_payroll_lines.tenant, 'commissions.read'), false))) then
    raise exception 'not allowed to read commission statements' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('userId', y.seller, 'currency', y.currency, 'amount', y.amount::text, 'statementIds', y.ids) order by y.seller, y.currency)
    from (
      select x."seller_id" as seller, x."currency" as currency, sum(x."total") as amount, jsonb_agg(x."id" order by x."ends_on") as ids
      from "better_supabase"."commission_statements" x
      where x."org_id" = commission_payroll_lines.tenant and x."status" in ('finalized', 'paid')
        and x."ends_on" between commission_payroll_lines.from_date and commission_payroll_lines.to_date and x."total" > 0
      group by x."seller_id", x."currency"
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."commission_payroll_lines"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."commission_payroll_lines"(uuid, date, date) to authenticated, service_role;

-- The period engine's close step for a commission period (ADR 0197): builds
-- and finalizes every seller's statement for the range, so a closed period
-- has no accrued commission outside a locked statement.
create or replace function "better_supabase"."commission_close_range"(tenant uuid, starts_on date, ends_on date)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row record;
  v_id uuid;
begin
  for v_row in
    select distinct x."seller_id" as seller, x."currency" as currency from "better_supabase"."commissions" x
    where x."org_id" = commission_close_range.tenant and x."status" = 'accrued' and x."statement_id" is null
      and x."occurred_on" between commission_close_range.starts_on and commission_close_range.ends_on
  loop
    perform "better_supabase"."commission_statement_build"(commission_close_range.tenant, v_row.seller, v_row.currency, commission_close_range.starts_on, commission_close_range.ends_on);
  end loop;
  for v_id in
    select x."id" from "better_supabase"."commission_statements" x
    where x."org_id" = commission_close_range.tenant and x."status" = 'open'
      and x."starts_on" >= commission_close_range.starts_on and x."ends_on" <= commission_close_range.ends_on
  loop
    perform "better_supabase"."commission_statement_finalize"(v_id);
  end loop;
end;
$$;
revoke execute on function "better_supabase"."commission_close_range"(uuid, date, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_close_range"(uuid, date, date) to service_role;

-- Keeps a plan's current terms as a version. bump moves the plan to its next
-- version first. Only functions of this schema call it.
create or replace function "better_supabase"."commission_plan_version"(plan_id uuid, bump boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if commission_plan_version.bump then
    update "better_supabase"."commission_plans" x set "version" = x."version" + 1 where x."id" = commission_plan_version.plan_id;
  end if;
  insert into "better_supabase"."commission_plan_versions" ("org_id", "plan_id", "version", "name", "kind", "rate_bps", "tiers", "clawback_days")
  select x."org_id", x."id", x."version", x."name", x."kind", x."rate_bps", x."tiers", x."clawback_days"
  from "better_supabase"."commission_plans" x where x."id" = commission_plan_version.plan_id
    and not exists (select 1 from "better_supabase"."commission_plan_versions" y where y."plan_id" = x."id" and y."version" = x."version");
end;
$$;
revoke execute on function "better_supabase"."commission_plan_version"(uuid, boolean) from public, anon, authenticated;

-- Sets how many days after a sale a cancellation takes the commission back,
-- or null for no clawback. It is a new version of the plan: commissions
-- already accrued keep the version that priced them. Needs commissions.manage.
create or replace function "better_supabase"."set_commission_plan_clawback"(plan_id uuid, clawback_days integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."commission_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_plan from "better_supabase"."commission_plans" x where x."id" = set_commission_plan_clawback.plan_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."org_id" is not null and coalesce(better_supabase.can('tenant', v_plan."org_id", 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_plan."org_id" is not null and coalesce(better_supabase.can('tenant', v_plan."org_id", 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if set_commission_plan_clawback.clawback_days is not null and set_commission_plan_clawback.clawback_days not between 1 and 3650 then
    raise exception 'clawback_days is from 1 to 3650, or null for none' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  update "better_supabase"."commission_plans" x set "clawback_days" = set_commission_plan_clawback.clawback_days, "updated_at" = now()
    where x."id" = v_plan."id";
  perform "better_supabase"."commission_plan_version"(v_plan."id", true);
  select * into v_plan from "better_supabase"."commission_plans" x where x."id" = v_plan."id";
  return jsonb_build_object('id', v_plan."id", 'version', v_plan."version", 'clawbackDays', v_plan."clawback_days");
end;
$$;
revoke execute on function "better_supabase"."set_commission_plan_clawback"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."set_commission_plan_clawback"(uuid, integer) to authenticated, service_role;

-- The versions of a plan, newest first.
create or replace function "better_supabase"."list_commission_plan_versions"(plan_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."org_id" into v_tenant from "better_supabase"."commission_plans" x where x."id" = list_commission_plan_versions.plan_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'commissions.read'), false))) then
    raise exception 'no such commission plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('version', y."version", 'name', y."name", 'kind', y."kind", 'rateBps', y."rate_bps", 'tiers', y."tiers", 'clawbackDays', y."clawback_days", 'createdAt', y."created_at") order by y."version" desc)
    from "better_supabase"."commission_plan_versions" y where y."plan_id" = list_commission_plan_versions.plan_id), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_commission_plan_versions"(uuid) from public, anon;
grant execute on function "better_supabase"."list_commission_plan_versions"(uuid) to authenticated, service_role;

-- Creates a payout plan, or changes the one with plan_id: hold_days is how
-- many days after a sale its commission can go on a statement. Needs
-- commissions.manage.
create or replace function "better_supabase"."upsert_commission_payout_plan"(tenant uuid, name text, hold_days integer, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_payout_plans";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', upsert_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to manage commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_commission_payout_plan.name), '') is null or length(trim(upsert_commission_payout_plan.name)) > 200
    or upsert_commission_payout_plan.hold_days is null or upsert_commission_payout_plan.hold_days not between 0 and 3650 then
    raise exception 'a payout plan needs a name and hold_days from 0 to 3650' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if upsert_commission_payout_plan.plan_id is null then
    insert into "better_supabase"."commission_payout_plans" ("org_id", "name", "hold_days", "archived_at")
    values (upsert_commission_payout_plan.tenant, trim(upsert_commission_payout_plan.name), upsert_commission_payout_plan.hold_days, case when upsert_commission_payout_plan.archived then now() end)
    returning * into v_row;
  else
    update "better_supabase"."commission_payout_plans" x set "name" = trim(upsert_commission_payout_plan.name), "hold_days" = upsert_commission_payout_plan.hold_days,
      "archived_at" = case when upsert_commission_payout_plan.archived then coalesce(x."archived_at", now()) end, "updated_at" = now()
    where x."id" = upsert_commission_payout_plan.plan_id and x."org_id" = upsert_commission_payout_plan.tenant
    returning * into v_row;
    if not found then
      raise exception 'no such payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'name', v_row."name", 'holdDays', v_row."hold_days", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."upsert_commission_payout_plan"(uuid, text, integer, uuid, boolean) to authenticated, service_role;

-- Puts a seller on a payout plan from starts_on until ends_on. Needs
-- commissions.manage.
create or replace function "better_supabase"."assign_commission_payout_plan"(tenant uuid, plan_id uuid, seller_id uuid, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."commission_payout_assignments";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (assign_commission_payout_plan.tenant is not null and coalesce(better_supabase.can('tenant', assign_commission_payout_plan.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to assign commission plans' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  if assign_commission_payout_plan.seller_id is null
    or (assign_commission_payout_plan.ends_on is not null and assign_commission_payout_plan.ends_on < coalesce(assign_commission_payout_plan.starts_on, current_date)) then
    raise exception 'an assignment needs a seller and a range that ends after it starts' using errcode = '22023', hint = 'COMMISSION_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."commission_payout_plans" x
    where x."id" = assign_commission_payout_plan.plan_id and x."org_id" = assign_commission_payout_plan.tenant and x."archived_at" is null
  ) then
    raise exception 'no such open payout plan' using errcode = 'P0002', hint = 'COMMISSION_PLAN_NOT_FOUND';
  end if;
  insert into "better_supabase"."commission_payout_assignments" ("org_id", "plan_id", "seller_id", "starts_on", "ends_on")
  values (assign_commission_payout_plan.tenant, assign_commission_payout_plan.plan_id, assign_commission_payout_plan.seller_id,
    coalesce(assign_commission_payout_plan.starts_on, current_date), assign_commission_payout_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'planId', v_row."plan_id", 'sellerId', v_row."seller_id", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on");
end;
$$;
revoke execute on function "better_supabase"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) from public, anon;
grant execute on function "better_supabase"."assign_commission_payout_plan"(uuid, uuid, uuid, date, date) to authenticated, service_role;

-- The hold in days a seller's payout plan gives a sale on a date; 0 without one.
create or replace function "better_supabase"."commission_payout_hold"(tenant uuid, seller_id uuid, on_date date)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select y."hold_days" from "better_supabase"."commission_payout_assignments" x
    join "better_supabase"."commission_payout_plans" y on y."id" = x."plan_id" and y."archived_at" is null
    where x."org_id" = commission_payout_hold.tenant and x."seller_id" = commission_payout_hold.seller_id
      and x."starts_on" <= commission_payout_hold.on_date and (x."ends_on" is null or x."ends_on" >= commission_payout_hold.on_date)
    order by x."starts_on" desc, x."created_at" desc
    limit 1
  ), 0)
$$;
revoke execute on function "better_supabase"."commission_payout_hold"(uuid, uuid, date) from public, anon, authenticated;
grant execute on function "better_supabase"."commission_payout_hold"(uuid, uuid, date) to service_role;

-- Takes back the commissions earned on a record that was cancelled inside the
-- clawback term of the plan version that priced them: cancelled_on (default
-- today) is at most clawback_days after the sale. A commission that is not on
-- a finalized or paid statement is reversed. One that is on one is reversed on
-- the ledger and its amount comes off the seller's next statement. Calling it
-- again changes nothing. Returns the clawbacks. Needs commissions.manage.
-- @bsb-human-only
create or replace function "better_supabase"."clawback_commissions"(tenant uuid, source_type text, source_id text, cancelled_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry "better_supabase"."commissions";
  v_claw "better_supabase"."commission_clawbacks";
  v_on date := coalesce(clawback_commissions.cancelled_on, current_date);
  v_days integer;
  v_status text;
  v_tx uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (clawback_commissions.tenant is not null and coalesce(better_supabase.can('tenant', clawback_commissions.tenant, 'commissions.manage'), false))) then
    raise exception 'not allowed to claw back commissions' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  for v_entry in
    select * from "better_supabase"."commissions" x
    where x."org_id" = clawback_commissions.tenant and x."source_type" = clawback_commissions.source_type
      and x."source_id" = clawback_commissions.source_id and x."status" = 'accrued'
    order by x."created_at", x."id"
    for update
  loop
    select coalesce(y."clawback_days", null) into v_days from "better_supabase"."commission_plan_versions" y
      where y."plan_id" = v_entry."plan_id" and y."version" = coalesce(v_entry."plan_version", 1);
    if not found then
      select x."clawback_days" into v_days from "better_supabase"."commission_plans" x where x."id" = v_entry."plan_id";
    end if;
    continue when v_days is null or v_on > v_entry."occurred_on" + v_days;
    v_status := null;
    if v_entry."statement_id" is not null then
      select y."status" into v_status from "better_supabase"."commission_statements" y where y."id" = v_entry."statement_id";
    end if;
    if v_status is null or v_status = 'open' then
      perform "better_supabase"."reverse_commission"(v_entry."id", coalesce(clawback_commissions.reason, 'Clawback after a cancellation'));
      insert into "better_supabase"."commission_clawbacks" ("org_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status")
      values (v_entry."org_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'reversed')
      returning * into v_claw;
    else
      v_tx := "better_supabase"."ledger_post"(v_entry."org_id", 'commission.clawback',
        (select jsonb_agg(jsonb_build_object('account', e."account_id", 'amount', (-e."amount")::text) order by e."created_at", e."id")
          from "better_supabase"."ledger_entries" e where e."transaction_id" = v_entry."ledger_transaction_id"),
        'commissions', v_entry."source_type" || '/' || v_entry."source_id", nullif(trim(clawback_commissions.reason), ''),
        'commission-clawback:' || v_entry."id"::text, null,
        jsonb_build_object('clawback', true, 'reason', nullif(trim(clawback_commissions.reason), '')),
        v_entry."ledger_transaction_id");
      insert into "better_supabase"."commission_clawbacks" ("org_id", "commission_id", "seller_id", "amount", "currency", "cancelled_on", "reason", "status", "ledger_transaction_id")
      values (v_entry."org_id", v_entry."id", v_entry."seller_id", v_entry."amount", v_entry."currency", v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'netted', v_tx)
      returning * into v_claw;
    end if;
    null;
    v_out := v_out || jsonb_build_object('id', v_claw."id", 'organizationId', v_claw."org_id", 'commissionId', v_claw."commission_id", 'sellerId', v_claw."seller_id", 'amount', v_claw."amount"::text, 'currency', v_claw."currency", 'cancelledOn', v_claw."cancelled_on", 'reason', v_claw."reason", 'status', v_claw."status", 'statementId', v_claw."statement_id", 'createdAt', v_claw."created_at");
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."clawback_commissions"(uuid, text, text, date, text) from public, anon;
grant execute on function "better_supabase"."clawback_commissions"(uuid, text, text, date, text) to authenticated, service_role;

-- The clawbacks of an organization, newest first; a seller sees their own.
create or replace function "better_supabase"."list_commission_clawbacks"(tenant uuid, seller_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_all boolean := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_commission_clawbacks.tenant is not null and coalesce(better_supabase.can('tenant', list_commission_clawbacks.tenant, 'commissions.read'), false)));
begin
  if not v_all and (list_commission_clawbacks.seller_id is distinct from auth.uid()) then
    raise exception 'not allowed to read commission clawbacks' using errcode = '42501', hint = 'COMMISSION_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', z."id", 'organizationId', z."org_id", 'commissionId', z."commission_id", 'sellerId', z."seller_id", 'amount', z."amount"::text, 'currency', z."currency", 'cancelledOn', z."cancelled_on", 'reason', z."reason", 'status', z."status", 'statementId', z."statement_id", 'createdAt', z."created_at") order by z."created_at" desc, z."id") from "better_supabase"."commission_clawbacks" z
    where z."org_id" = list_commission_clawbacks.tenant
      and (list_commission_clawbacks.seller_id is null or z."seller_id" = list_commission_clawbacks.seller_id)
      and (v_all or z."seller_id" = auth.uid())), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_commission_clawbacks"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_commission_clawbacks"(uuid, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."commission_plans" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_plans" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_plans" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_plans" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_plan_versions" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_plan_versions" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_plan_versions" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_plan_versions" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_payout_plans" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_payout_plans" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_payout_plans" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_payout_plans" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_payout_assignments" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_payout_assignments" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_payout_assignments" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_payout_assignments" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_clawbacks" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_clawbacks" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_clawbacks" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_clawbacks" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_assignments" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_assignments" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_assignments" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_assignments" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commissions" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commissions" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commissions" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commissions" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."commission_statements" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('commissions.read'))) or "seller_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."commission_statements" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."commission_statements" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."commission_statements" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."commission_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."commission_payout_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_174_commissions.sql
-- better-supabase module: commissions
-- @bsb-block-data commissions
-- @bsb-hash sha256:817e70daac986addaf1de50e6c6a05c808ddf586ef2f8008e6c6dc9ddf58053e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('commissions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
