import type { BlockSqlContext } from "../context.ts";
import type { CommissionSql } from "./commissions-sql.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import { fail, lockTable, serviceGrant, userGrant } from "../shared.ts";

/** The clawback states: reversed in place, netted on a later statement, applied. */
const CLAWBACK_STATUSES: readonly string[] = ["reversed", "netted", "applied"];

/**
 * Whether the commissions tables have the columns and tables for plan versions,
 * clawbacks and payout plans. An app's own tables without them keep the plain
 * engine.
 */
export function termsOn(ctx: BlockSqlContext): boolean {
  return (
    ctx.has("plans", "clawbackDays") &&
    ctx.has("plans", "version") &&
    ctx.has("entries", "payableOn") &&
    ctx.has("entries", "planVersion") &&
    ctx.hasTable("planVersions") &&
    ctx.hasTable("payoutPlans") &&
    ctx.hasTable("payoutAssignments") &&
    ctx.hasTable("clawbacks")
  );
}

const list = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/** The columns and tables of plan versions, payout plans and clawbacks. */
export function termsTables(k: CommissionSql): string {
  if (!termsOn(k.ctx)) {
    return "";
  }

  const { ctx, idType, plans, entries, statements, p, c, s } = k;
  const v = (column: string): string => ctx.col("planVersions", column);
  const o = (column: string): string => ctx.col("payoutPlans", column);
  const q = (column: string): string => ctx.col("payoutAssignments", column);
  const w = (column: string): string => ctx.col("clawbacks", column);

  const name = (table: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(table).name}_${suffix}`);

  const readPolicy = (table: string, tenant: string, own?: string): string =>
    renderPolicy(
      makePolicy({
        table: ctx.table(table),
        name: name(table, "read"),
        command: "select",
        roles: ["authenticated"],
        using:
          own === undefined
            ? ctx.scope.check(tenant, k.read)
            : `${ctx.scope.check(tenant, k.read)} or ${own} = (select auth.uid())`,
      }),
      { target: ctx.table(table) },
    );

  return `
-- Versioned plans: every change of a plan keeps the version it replaced.
-- clawback_days is how long after the sale a cancellation takes the
-- commission back. payable_on is when a commission can go on a statement:
-- the sale's date plus the seller's payout plan hold. plan_version is the
-- plan version that priced a commission.
alter table ${plans} add column if not exists ${p("clawbackDays")} integer check (${p("clawbackDays")} is null or ${p("clawbackDays")} between 1 and 3650);
alter table ${plans} add column if not exists ${p("version")} integer not null default 1;
alter table ${entries} add column if not exists ${c("payableOn")} date;
alter table ${entries} add column if not exists ${c("planVersion")} integer;

create table if not exists ${ctx.table("planVersions")} (
  ${v("id")} uuid primary key default gen_random_uuid(),
  ${v("tenant")} ${idType} not null,
  ${v("plan")} uuid not null,
  ${v("version")} integer not null check (${v("version")} > 0),
  ${v("name")} text not null,
  ${v("kind")} text not null,
  ${v("rateBps")} integer,
  ${v("tiers")} jsonb,
  ${v("clawbackDays")} integer,
  ${v("createdAt")} timestamptz not null default now(),
  unique (${v("plan")}, ${v("version")}),
  foreign key (${v("tenant")}, ${v("plan")}) references ${plans} (${p("tenant")}, ${p("id")}) on delete cascade
);
create index if not exists ${name("planVersions", "tenant_idx")} on ${ctx.table("planVersions")} (${v("tenant")}, ${v("plan")});
${lockTable(ctx.table("planVersions"), { read: true })}
${readPolicy("planVersions", v("tenant"))}

-- Payout plans say when an earned commission can be paid out: hold_days after
-- the sale. They are assigned to sellers apart from the plans that earn.
create table if not exists ${ctx.table("payoutPlans")} (
  ${o("id")} uuid primary key default gen_random_uuid(),
  ${o("tenant")} ${idType} not null,
  ${o("name")} text not null check (length(${o("name")}) between 1 and 200),
  ${o("holdDays")} integer not null check (${o("holdDays")} between 0 and 3650),
  ${o("archivedAt")} timestamptz,
  ${o("createdAt")} timestamptz not null default now(),
  ${o("updatedAt")} timestamptz not null default now(),
  unique (${o("tenant")}, ${o("id")})
);
create index if not exists ${name("payoutPlans", "tenant_idx")} on ${ctx.table("payoutPlans")} (${o("tenant")}, ${o("createdAt")} desc);
${lockTable(ctx.table("payoutPlans"), { read: true })}
${readPolicy("payoutPlans", o("tenant"))}

create table if not exists ${ctx.table("payoutAssignments")} (
  ${q("id")} uuid primary key default gen_random_uuid(),
  ${q("tenant")} ${idType} not null,
  ${q("plan")} uuid not null,
  ${q("seller")} uuid not null,
  ${q("startsOn")} date not null default current_date,
  ${q("endsOn")} date,
  ${q("createdAt")} timestamptz not null default now(),
  check (${q("endsOn")} is null or ${q("endsOn")} >= ${q("startsOn")}),
  foreign key (${q("tenant")}, ${q("plan")}) references ${ctx.table("payoutPlans")} (${o("tenant")}, ${o("id")}) on delete cascade
);
create index if not exists ${name("payoutAssignments", "seller_idx")} on ${ctx.table("payoutAssignments")} (${q("tenant")}, ${q("seller")}, ${q("startsOn")} desc);
create index if not exists ${name("payoutAssignments", "plan_idx")} on ${ctx.table("payoutAssignments")} (${q("tenant")}, ${q("plan")});
${lockTable(ctx.table("payoutAssignments"), { read: true })}
${readPolicy("payoutAssignments", q("tenant"), q("seller"))}

-- A commission taken back after the sale was cancelled inside the plan's
-- clawback term. reversed: the commission was still open and is reversed.
-- netted: it was already on a finalized or paid statement, so the amount comes
-- off the seller's next statement. applied: that statement took it.
create table if not exists ${ctx.table("clawbacks")} (
  ${w("id")} uuid primary key default gen_random_uuid(),
  ${w("tenant")} ${idType} not null,
  ${w("commission")} uuid not null unique references ${entries} (${c("id")}) on delete no action,
  ${w("seller")} uuid not null,
  ${w("amount")} bigint not null check (${w("amount")} > 0),
  ${w("currency")} text not null check (${w("currency")} ~ '^[A-Z]{3}$'),
  ${w("cancelledOn")} date not null,
  ${w("reason")} text check (${w("reason")} is null or length(${w("reason")}) <= 500),
  ${w("status")} text not null check (${w("status")} in (${list(CLAWBACK_STATUSES)})),
  ${w("statement")} uuid,
  ${w("ledgerTransaction")} uuid,
  ${w("createdAt")} timestamptz not null default now(),
  foreign key (${w("tenant")}, ${w("statement")}) references ${statements} (${s("tenant")}, ${s("id")}) on delete no action
);
create index if not exists ${name("clawbacks", "seller_idx")} on ${ctx.table("clawbacks")} (${w("tenant")}, ${w("seller")}, ${w("currency")}, ${w("status")});
create index if not exists ${name("clawbacks", "statement_idx")} on ${ctx.table("clawbacks")} (${w("tenant")}, ${w("statement")});
${lockTable(ctx.table("clawbacks"), { read: true })}
${readPolicy("clawbacks", w("tenant"), w("seller"))}
`;
}

/**
 * The expression for a statement's total: its accrued commissions less
 * clawbacks.
 */
export function statementTotal(k: CommissionSql, alias: string): string {
  const { ctx, entries, c, s } = k;
  const base = `coalesce((select sum(e.${c("amount")}) from ${entries} e where e.${c("statement")} = ${alias}.${s("id")} and e.${c("status")} = 'accrued'), 0)`;

  if (!termsOn(ctx)) {
    return base;
  }

  const w = (column: string): string => ctx.col("clawbacks", column);

  return `(${base} - coalesce((select sum(z.${w("amount")}) from ${ctx.table("clawbacks")} z where z.${w("statement")} = ${alias}.${s("id")} and z.${w("status")} = 'applied'), 0))`;
}

/** The functions of plan versions, payout plans and clawbacks. */
export function termsFunctions(k: CommissionSql): string {
  const { ctx, idType, fn, plans, entries, statements, p, c, s, ledger } = k;

  if (!termsOn(ctx)) {
    return "";
  }

  const v = (column: string): string => ctx.col("planVersions", column);
  const o = (column: string): string => ctx.col("payoutPlans", column);
  const q = (column: string): string => ctx.col("payoutAssignments", column);
  const w = (column: string): string => ctx.col("clawbacks", column);
  const le = (column: string): string => ledger.col("entries", column);
  const ledgerEntries = ledger.table("entries");

  const forbidden = (message: string): string =>
    fail("COMMISSION_FORBIDDEN", message);

  const invalid = (message: string): string =>
    fail("COMMISSION_INVALID", message, "22023");

  const record = ctx.record({
    type: "commission.recovered",
    payload: `jsonb_build_object('organizationId', v_claw.${w("tenant")}, 'id', v_claw.${w("id")}, 'commissionId', v_claw.${w("commission")}, 'sellerId', v_claw.${w("seller")}, 'sourceType', v_entry.${c("sourceType")}, 'sourceId', v_entry.${c("sourceId")}, 'amount', v_claw.${w("amount")}::text, 'currency', v_claw.${w("currency")}, 'status', v_claw.${w("status")})`,
    subject: `'commissions/' || v_entry.${c("id")}::text`,
    tenant: `v_claw.${w("tenant")}`,
    audit: {
      category: "billing",
      targetType: "commission",
      recordId: `v_entry.${c("id")}::text`,
      summary: `'clawed back a commission'`,
    },
  });

  const clawJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${w("id")}, 'organizationId', ${row}.${w("tenant")}, 'commissionId', ${row}.${w("commission")}, 'sellerId', ${row}.${w("seller")}, 'amount', ${row}.${w("amount")}::text, 'currency', ${row}.${w("currency")}, 'cancelledOn', ${row}.${w("cancelledOn")}, 'reason', ${row}.${w("reason")}, 'status', ${row}.${w("status")}, 'statementId', ${row}.${w("statement")}, 'createdAt', ${row}.${w("createdAt")})`;

  const payoutJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${o("id")}, 'organizationId', ${row}.${o("tenant")}, 'name', ${row}.${o("name")}, 'holdDays', ${row}.${o("holdDays")}, 'archivedAt', ${row}.${o("archivedAt")}, 'createdAt', ${row}.${o("createdAt")}, 'updatedAt', ${row}.${o("updatedAt")})`;

  return `
-- Keeps a plan's current terms as a version. bump moves the plan to its next
-- version first. Only functions of this schema call it.
create or replace function ${fn("commission_plan_version")}(plan_id uuid, bump boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if commission_plan_version.bump then
    update ${plans} x set ${p("version")} = x.${p("version")} + 1 where x.${p("id")} = commission_plan_version.plan_id;
  end if;
  insert into ${ctx.table("planVersions")} (${v("tenant")}, ${v("plan")}, ${v("version")}, ${v("name")}, ${v("kind")}, ${v("rateBps")}, ${v("tiers")}, ${v("clawbackDays")})
  select x.${p("tenant")}, x.${p("id")}, x.${p("version")}, x.${p("name")}, x.${p("kind")}, x.${p("rateBps")}, x.${p("tiers")}, x.${p("clawbackDays")}
  from ${plans} x where x.${p("id")} = commission_plan_version.plan_id
    and not exists (select 1 from ${ctx.table("planVersions")} y where y.${v("plan")} = x.${p("id")} and y.${v("version")} = x.${p("version")});
end;
$$;
revoke execute on function ${fn("commission_plan_version")}(uuid, boolean) from public, anon, authenticated;

-- Sets how many days after a sale a cancellation takes the commission back,
-- or null for no clawback. It is a new version of the plan: commissions
-- already accrued keep the version that priced them. Needs commissions.manage.
create or replace function ${fn("set_commission_plan_clawback")}(plan_id uuid, clawback_days integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_plan ${plans};
begin
  select * into v_plan from ${plans} x where x.${p("id")} = set_commission_plan_clawback.plan_id for update;
  if not found or not ${k.allowed(`v_plan.${p("tenant")}`, k.read)} then
    ${fail("COMMISSION_PLAN_NOT_FOUND", "no such commission plan", "P0002")}
  end if;
  if not ${k.allowed(`v_plan.${p("tenant")}`, k.manage)} then
    ${forbidden("not allowed to manage commission plans")}
  end if;
  if set_commission_plan_clawback.clawback_days is not null and set_commission_plan_clawback.clawback_days not between 1 and 3650 then
    ${invalid("clawback_days is from 1 to 3650, or null for none")}
  end if;
  update ${plans} x set ${p("clawbackDays")} = set_commission_plan_clawback.clawback_days, ${p("updatedAt")} = now()
    where x.${p("id")} = v_plan.${p("id")};
  perform ${fn("commission_plan_version")}(v_plan.${p("id")}, true);
  select * into v_plan from ${plans} x where x.${p("id")} = v_plan.${p("id")};
  return jsonb_build_object('id', v_plan.${p("id")}, 'version', v_plan.${p("version")}, 'clawbackDays', v_plan.${p("clawbackDays")});
end;
$$;
${userGrant(`${fn("set_commission_plan_clawback")}(uuid, integer)`)}

-- The versions of a plan, newest first.
create or replace function ${fn("list_commission_plan_versions")}(plan_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant ${idType};
begin
  select x.${p("tenant")} into v_tenant from ${plans} x where x.${p("id")} = list_commission_plan_versions.plan_id;
  if not found or not ${k.allowed("v_tenant", k.read)} then
    ${fail("COMMISSION_PLAN_NOT_FOUND", "no such commission plan", "P0002")}
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('version', y.${v("version")}, 'name', y.${v("name")}, 'kind', y.${v("kind")}, 'rateBps', y.${v("rateBps")}, 'tiers', y.${v("tiers")}, 'clawbackDays', y.${v("clawbackDays")}, 'createdAt', y.${v("createdAt")}) order by y.${v("version")} desc)
    from ${ctx.table("planVersions")} y where y.${v("plan")} = list_commission_plan_versions.plan_id), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_commission_plan_versions")}(uuid)`)}

-- Creates a payout plan, or changes the one with plan_id: hold_days is how
-- many days after a sale its commission can go on a statement. Needs
-- commissions.manage.
create or replace function ${fn("upsert_commission_payout_plan")}(tenant ${idType}, name text, hold_days integer, plan_id uuid default null, archived boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${ctx.table("payoutPlans")};
begin
  if not ${k.allowed("upsert_commission_payout_plan.tenant", k.manage)} then
    ${forbidden("not allowed to manage commission plans")}
  end if;
  if nullif(trim(upsert_commission_payout_plan.name), '') is null or length(trim(upsert_commission_payout_plan.name)) > 200
    or upsert_commission_payout_plan.hold_days is null or upsert_commission_payout_plan.hold_days not between 0 and 3650 then
    ${invalid("a payout plan needs a name and hold_days from 0 to 3650")}
  end if;
  if upsert_commission_payout_plan.plan_id is null then
    insert into ${ctx.table("payoutPlans")} (${o("tenant")}, ${o("name")}, ${o("holdDays")}, ${o("archivedAt")})
    values (upsert_commission_payout_plan.tenant, trim(upsert_commission_payout_plan.name), upsert_commission_payout_plan.hold_days, case when upsert_commission_payout_plan.archived then now() end)
    returning * into v_row;
  else
    ${requireTouched(
      `update ${ctx.table("payoutPlans")} x set ${o("name")} = trim(upsert_commission_payout_plan.name), ${o("holdDays")} = upsert_commission_payout_plan.hold_days,
      ${o("archivedAt")} = case when upsert_commission_payout_plan.archived then coalesce(x.${o("archivedAt")}, now()) end, ${o("updatedAt")} = now()
    where x.${o("id")} = upsert_commission_payout_plan.plan_id and x.${o("tenant")} = upsert_commission_payout_plan.tenant
    returning * into v_row;`,
      fail("COMMISSION_PLAN_NOT_FOUND", "no such payout plan", "P0002"),
      4,
    )}
  end if;
  return ${payoutJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_commission_payout_plan")}(${idType}, text, integer, uuid, boolean)`)}

-- Puts a seller on a payout plan from starts_on until ends_on. Needs
-- commissions.manage.
create or replace function ${fn("assign_commission_payout_plan")}(tenant ${idType}, plan_id uuid, seller_id uuid, starts_on date default null, ends_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${ctx.table("payoutAssignments")};
begin
  if not ${k.allowed("assign_commission_payout_plan.tenant", k.manage)} then
    ${forbidden("not allowed to assign commission plans")}
  end if;
  if assign_commission_payout_plan.seller_id is null
    or (assign_commission_payout_plan.ends_on is not null and assign_commission_payout_plan.ends_on < coalesce(assign_commission_payout_plan.starts_on, current_date)) then
    ${invalid("an assignment needs a seller and a range that ends after it starts")}
  end if;
  if not exists (
    select 1 from ${ctx.table("payoutPlans")} x
    where x.${o("id")} = assign_commission_payout_plan.plan_id and x.${o("tenant")} = assign_commission_payout_plan.tenant and x.${o("archivedAt")} is null
  ) then
    ${fail("COMMISSION_PLAN_NOT_FOUND", "no such open payout plan", "P0002")}
  end if;
  insert into ${ctx.table("payoutAssignments")} (${q("tenant")}, ${q("plan")}, ${q("seller")}, ${q("startsOn")}, ${q("endsOn")})
  values (assign_commission_payout_plan.tenant, assign_commission_payout_plan.plan_id, assign_commission_payout_plan.seller_id,
    coalesce(assign_commission_payout_plan.starts_on, current_date), assign_commission_payout_plan.ends_on)
  returning * into v_row;
  return jsonb_build_object('id', v_row.${q("id")}, 'organizationId', v_row.${q("tenant")}, 'planId', v_row.${q("plan")}, 'sellerId', v_row.${q("seller")}, 'startsOn', v_row.${q("startsOn")}, 'endsOn', v_row.${q("endsOn")});
end;
$$;
${userGrant(`${fn("assign_commission_payout_plan")}(${idType}, uuid, uuid, date, date)`)}

-- The hold in days a seller's payout plan gives a sale on a date; 0 without one.
create or replace function ${fn("commission_payout_hold")}(tenant ${idType}, seller_id uuid, on_date date)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select y.${o("holdDays")} from ${ctx.table("payoutAssignments")} x
    join ${ctx.table("payoutPlans")} y on y.${o("id")} = x.${q("plan")} and y.${o("archivedAt")} is null
    where x.${q("tenant")} = commission_payout_hold.tenant and x.${q("seller")} = commission_payout_hold.seller_id
      and x.${q("startsOn")} <= commission_payout_hold.on_date and (x.${q("endsOn")} is null or x.${q("endsOn")} >= commission_payout_hold.on_date)
    order by x.${q("startsOn")} desc, x.${q("createdAt")} desc
    limit 1
  ), 0)
$$;
${serviceGrant(`${fn("commission_payout_hold")}(${idType}, uuid, date)`)}

-- Takes back the commissions earned on a record that was cancelled inside the
-- clawback term of the plan version that priced them: cancelled_on (default
-- today) is at most clawback_days after the sale. A commission that is not on
-- a finalized or paid statement is reversed. One that is on one is reversed on
-- the ledger and its amount comes off the seller's next statement. Calling it
-- again changes nothing. Returns the clawbacks. Needs commissions.manage.
-- @bsb-human-only
create or replace function ${fn("clawback_commissions")}(tenant ${idType}, source_type text, source_id text, cancelled_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_entry ${entries};
  v_claw ${ctx.table("clawbacks")};
  v_on date := coalesce(clawback_commissions.cancelled_on, current_date);
  v_days integer;
  v_status text;
  v_tx uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not ${k.allowed("clawback_commissions.tenant", k.manage)} then
    ${forbidden("not allowed to claw back commissions")}
  end if;
  for v_entry in
    select * from ${entries} x
    where x.${c("tenant")} = clawback_commissions.tenant and x.${c("sourceType")} = clawback_commissions.source_type
      and x.${c("sourceId")} = clawback_commissions.source_id and x.${c("status")} = 'accrued'
    order by x.${c("createdAt")}, x.${c("id")}
    for update
  loop
    ${loadRecordUnguarded(
      `select coalesce(y.${v("clawbackDays")}, null) into v_days from ${ctx.table("planVersions")} y
      where y.${v("plan")} = v_entry.${c("plan")} and y.${v("version")} = coalesce(v_entry.${c("planVersion")}, 1);`,
      `select x.${p("clawbackDays")} into v_days from ${plans} x where x.${p("id")} = v_entry.${c("plan")};`,
      "parent record",
      4,
    )}
    continue when v_days is null or v_on > v_entry.${c("occurredOn")} + v_days;
    v_status := null;
    if v_entry.${c("statement")} is not null then
      select y.${s("status")} into v_status from ${statements} y where y.${s("id")} = v_entry.${c("statement")};
    end if;
    if v_status is null or v_status = 'open' then
      perform ${fn("reverse_commission")}(v_entry.${c("id")}, coalesce(clawback_commissions.reason, 'Clawback after a cancellation'));
      insert into ${ctx.table("clawbacks")} (${w("tenant")}, ${w("commission")}, ${w("seller")}, ${w("amount")}, ${w("currency")}, ${w("cancelledOn")}, ${w("reason")}, ${w("status")})
      values (v_entry.${c("tenant")}, v_entry.${c("id")}, v_entry.${c("seller")}, v_entry.${c("amount")}, v_entry.${c("currency")}, v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'reversed')
      returning * into v_claw;
    else
      v_tx := ${ledger.fn("ledger_post")}(v_entry.${c("tenant")}, 'commission.clawback',
        (select jsonb_agg(jsonb_build_object('account', e.${le("account")}, 'amount', (-e.${le("amount")})::text) order by e.${le("createdAt")}, e.${le("id")})
          from ${ledgerEntries} e where e.${le("transaction")} = v_entry.${c("ledgerTransaction")}),
        'commissions', v_entry.${c("sourceType")} || '/' || v_entry.${c("sourceId")}, nullif(trim(clawback_commissions.reason), ''),
        'commission-clawback:' || v_entry.${c("id")}::text, null,
        jsonb_build_object('clawback', true, 'reason', nullif(trim(clawback_commissions.reason), '')),
        v_entry.${c("ledgerTransaction")});
      insert into ${ctx.table("clawbacks")} (${w("tenant")}, ${w("commission")}, ${w("seller")}, ${w("amount")}, ${w("currency")}, ${w("cancelledOn")}, ${w("reason")}, ${w("status")}, ${w("ledgerTransaction")})
      values (v_entry.${c("tenant")}, v_entry.${c("id")}, v_entry.${c("seller")}, v_entry.${c("amount")}, v_entry.${c("currency")}, v_on, left(nullif(trim(clawback_commissions.reason), ''), 500), 'netted', v_tx)
      returning * into v_claw;
    end if;
    ${record}
    v_out := v_out || ${clawJson("v_claw")};
  end loop;
  return v_out;
end;
$$;
${userGrant(`${fn("clawback_commissions")}(${idType}, text, text, date, text)`)}

-- The clawbacks of an organization, newest first; a seller sees their own.
create or replace function ${fn("list_commission_clawbacks")}(tenant ${idType}, seller_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_all boolean := ${k.allowed("list_commission_clawbacks.tenant", k.read)};
begin
  if not v_all and (list_commission_clawbacks.seller_id is distinct from auth.uid()) then
    ${forbidden("not allowed to read commission clawbacks")}
  end if;
  return coalesce((select jsonb_agg(${clawJson("z")} order by z.${w("createdAt")} desc, z.${w("id")}) from ${ctx.table("clawbacks")} z
    where z.${w("tenant")} = list_commission_clawbacks.tenant
      and (list_commission_clawbacks.seller_id is null or z.${w("seller")} = list_commission_clawbacks.seller_id)
      and (v_all or z.${w("seller")} = auth.uid())), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_commission_clawbacks")}(${idType}, uuid)`)}
`;
}

/** SQL that takes pending clawbacks of the seller onto statement `v_statement`. */
export function netClawbacks(
  k: CommissionSql,
  tenant: string,
  seller: string,
  currency: string,
): string {
  const { ctx, s } = k;

  if (!termsOn(ctx)) {
    return "";
  }

  const w = (column: string): string => ctx.col("clawbacks", column);

  return `
  update ${ctx.table("clawbacks")} z set ${w("statement")} = v_statement.${s("id")}, ${w("status")} = 'applied'
  where z.${w("tenant")} = ${tenant} and z.${w("seller")} = ${seller} and z.${w("currency")} = ${currency} and z.${w("status")} = 'netted' and z.${w("statement")} is null;`;
}
