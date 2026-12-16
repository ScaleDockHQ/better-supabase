import type { BlockSqlContext } from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  conflict,
  fail,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";
import { keepsContract } from "./contracts-shared.ts";
import { lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

/** Where a coverage comes from. */
const COVERAGE_SOURCES = ["contract", "warranty"] as const;

/** How a covered line is priced. */
const COVERAGE_PRICE_RULES = ["included", "discount", "rate"] as const;

/**
 * A coverage is revised as a new version, which must be approved to take
 * effect.
 */
const COVERAGE_STATUSES = ["draft", "approved", "active", "retired"] as const;

/** The kinds of job line a coverage can cover. */
const COVERAGE_LINES = ["labour", "parts", "travel"] as const;

const list = (values: readonly string[]): string =>
  values.map((value) => sqlString(value)).join(", ");

/** The coverage table, for the contracts module. */
export function coverageTablesSql(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const contracts = ctx.table("contracts");
  const coverages = ctx.table("coverages");
  const c = (column: string): string => ctx.col("contracts", column);
  const v = (column: string): string => ctx.col("coverages", column);
  const read = ctx.permission("read", moduleOperations("contracts").read);

  const index = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("coverages").name}_${suffix}`);

  return `
-- What a service agreement or a warranty covers: which job lines, at what
-- price, in which hours, with which response policy. A coverage is revised as
-- a new version; only an approved version can be activated, and one version
-- per contract and asset is active at a time.
create table if not exists ${coverages} (
  ${v("id")} uuid primary key default gen_random_uuid(),
  ${v("tenant")} ${ctx.idType} not null,
  ${v("contract")} uuid,
  ${v("source")} text not null default 'contract' check (${v("source")} in (${list(COVERAGE_SOURCES)})),
  ${v("asset")} uuid,
  ${v("label")} text check (${v("label")} is null or length(${v("label")}) <= 200),
  ${v("coversLabour")} boolean not null default true,
  ${v("coversParts")} boolean not null default true,
  ${v("coversTravel")} boolean not null default true,
  ${v("priceRule")} text not null default 'included' check (${v("priceRule")} in (${list(COVERAGE_PRICE_RULES)})),
  ${v("discountBps")} integer check (${v("discountBps")} between 0 and 10000),
  -- Minor units per hour for the rate price rule.
  ${v("rateAmount")} bigint check (${v("rateAmount")} >= 0),
  ${v("rateCurrency")} char(3) check (${v("rateCurrency")} ~ '^[A-Z]{3}$'),
  -- Coverage hours: ISO weekdays (1 is Monday) and a daily window in the zone; null is always.
  ${v("days")} smallint[],
  ${v("hoursFrom")} time,
  ${v("hoursTo")} time,
  ${v("timeZone")} text not null default 'UTC',
  ${v("slaPolicy")} uuid,
  -- The lowest number wins when coverages overlap.
  ${v("priority")} integer not null default 100,
  ${v("startsOn")} date,
  ${v("endsOn")} date,
  ${v("version")} integer not null default 1 check (${v("version")} >= 1),
  ${v("status")} text not null default 'draft' check (${v("status")} in (${list(COVERAGE_STATUSES)})),
  ${v("approvedBy")} uuid,
  ${v("approvedAt")} timestamptz,
  ${v("createdBy")} uuid,
  ${v("createdAt")} timestamptz not null default now(),
  check (${v("endsOn")} is null or ${v("startsOn")} is null or ${v("endsOn")} >= ${v("startsOn")}),
  check (${v("source")} <> 'warranty' or (${v("contract")} is null and ${v("asset")} is not null and ${v("startsOn")} is not null and ${v("endsOn")} is not null)),
  check (${v("source")} <> 'contract' or ${v("contract")} is not null),
  check (${v("priceRule")} <> 'discount' or ${v("discountBps")} is not null),
  check (${v("priceRule")} <> 'rate' or (${v("rateAmount")} is not null and ${v("rateCurrency")} is not null)),
  check ((${v("hoursFrom")} is null) = (${v("hoursTo")} is null)),
  foreign key (${v("tenant")}, ${v("contract")}) references ${contracts} (${c("tenant")}, ${c("id")}) on delete cascade
);
create unique index if not exists ${index("active_idx")} on ${coverages} (${v("tenant")}, ${v("contract")}, ${v("asset")}) nulls not distinct where ${v("status")} = 'active';
create index if not exists ${index("asset_idx")} on ${coverages} (${v("tenant")}, ${v("asset")}) where ${v("asset")} is not null;
create index if not exists ${index(ctx.naming.rename("contract_idx"))} on ${coverages} (${v("tenant")}, ${v("contract")}) where ${v("contract")} is not null;
${lockModuleTable(ctx, "coverages", { read: true })}
drop policy if exists ${index("read")} on ${coverages};
${renderPolicy(makePolicy({ table: coverages, name: index("read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(v("tenant"), read) }), { target: coverages })}
`;
}

/** The coverage and entitlement functions, for the contracts module. */
export function entitlementFunctionsSql(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const contracts = ctx.table("contracts");
  const coverages = ctx.table("coverages");
  const c = (column: string): string => ctx.col("contracts", column);
  const v = (column: string): string => ctx.col("coverages", column);
  const fn = (name: string): string => ctx.fn(name);
  const ops = moduleOperations("contracts");
  const read = ctx.permission("read", ops.read);
  const write = ctx.permission("write", ops.write);
  const manage = ctx.permission("manage", ops.manage);
  const revise = ctx.permission("revise", ops.revise);
  const override = ctx.permission("override", ops.override);
  const customerWide = keepsContract(ctx, "counterpartyType");

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const coverageJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${v("id")}, 'organizationId', ${row}.${v("tenant")}, 'contractId', ${row}.${v("contract")}, 'source', ${row}.${v("source")}, 'assetId', ${row}.${v("asset")}, 'label', ${row}.${v("label")}, 'coversLabour', ${row}.${v("coversLabour")}, 'coversParts', ${row}.${v("coversParts")}, 'coversTravel', ${row}.${v("coversTravel")}, 'priceRule', ${row}.${v("priceRule")}, 'discountBps', ${row}.${v("discountBps")}, 'rateAmount', ${row}.${v("rateAmount")}::text, 'rateCurrency', ${row}.${v("rateCurrency")}, 'days', to_jsonb(${row}.${v("days")}), 'hoursFrom', ${row}.${v("hoursFrom")}, 'hoursTo', ${row}.${v("hoursTo")}, 'timeZone', ${row}.${v("timeZone")}, 'slaPolicyId', ${row}.${v("slaPolicy")}, 'priority', ${row}.${v("priority")}, 'startsOn', ${row}.${v("startsOn")}, 'endsOn', ${row}.${v("endsOn")}, 'version', ${row}.${v("version")}, 'status', ${row}.${v("status")}, 'approvedBy', ${row}.${v("approvedBy")}, 'approvedAt', ${row}.${v("approvedAt")}, 'createdAt', ${row}.${v("createdAt")})`;

  const eventPayload = (row: string): string =>
    `jsonb_build_object('organizationId', ${row}.${v("tenant")}, 'coverageId', ${row}.${v("id")}, 'contractId', ${row}.${v("contract")}, 'source', ${row}.${v("source")}, 'assetId', ${row}.${v("asset")}, 'version', ${row}.${v("version")})`;

  const record = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: eventPayload(row),
      subject: `'coverages/' || ${row}.${v("id")}::text`,
      tenant: `${row}.${v("tenant")}::text`,
      audit: {
        category: "billing",
        targetType: "contract_coverage",
        recordId: `${row}.${v("id")}::text`,
        summary,
      },
    });

  // Which counterparty a coverage with no asset serves. Without the columns
  // on the app's contracts table only asset coverages can match.
  const customerMatch = customerWide
    ? `(cov.${v("asset")} is null and k.${c("counterpartyType")} = p_subject_type and k.${c("counterpartyId")} = p_subject_id)`
    : "false";

  const lineColumn = (alias: string): string =>
    `case p_line when 'labour' then ${alias}.${v("coversLabour")} when 'parts' then ${alias}.${v("coversParts")} when 'travel' then ${alias}.${v("coversTravel")} else true end`;

  return `
-- The coverages that could apply to a customer and an asset, ranked, with why
-- each is or is not eligible at a moment. Internal: resolve_entitlement and
-- the dispatch hook call it with their own checks.
create or replace function ${fn("entitlement_candidates")}(tenant ${ctx.idType}, p_subject_type text, p_subject_id text, p_asset uuid, p_at timestamptz, p_line text)
returns table (id uuid, source text, contract_id uuid, priority integer, asset_specific boolean, in_window boolean, in_hours boolean, covers boolean, expired boolean, price_rank integer, from_on date, sla_policy uuid)
language sql
stable
security definer
set search_path = ''
as $$
  select cov.${v("id")}, cov.${v("source")}, cov.${v("contract")}, cov.${v("priority")}, cov.${v("asset")} is not null,
    w.in_window, h.in_hours, ${lineColumn("cov")}, w.expired,
    case cov.${v("priceRule")} when 'included' then 0 when 'discount' then 1 else 2 end,
    w.from_on, cov.${v("slaPolicy")}
  from ${coverages} cov
  left join ${contracts} k on k.${c("id")} = cov.${v("contract")} and k.${c("tenant")} = cov.${v("tenant")}
  cross join lateral (
    select (coalesce(cov.${v("startsOn")}, k.${c("startsOn")}) is null or coalesce(cov.${v("startsOn")}, k.${c("startsOn")}) <= p_at::date)
        and (coalesce(cov.${v("endsOn")}, k.${c("endsOn")}) is null or coalesce(cov.${v("endsOn")}, k.${c("endsOn")}) >= p_at::date) as in_window,
      coalesce(cov.${v("endsOn")}, k.${c("endsOn")}) < p_at::date as expired,
      coalesce(cov.${v("startsOn")}, k.${c("startsOn")}) as from_on
  ) w
  cross join lateral (
    select (p_at at time zone cov.${v("timeZone")}) as local_at
  ) l
  cross join lateral (
    select (cov.${v("days")} is null or extract(isodow from l.local_at)::smallint = any(cov.${v("days")}))
      and (cov.${v("hoursFrom")} is null
        or (cov.${v("hoursFrom")} <= cov.${v("hoursTo")} and l.local_at::time >= cov.${v("hoursFrom")} and l.local_at::time < cov.${v("hoursTo")})
        or (cov.${v("hoursFrom")} > cov.${v("hoursTo")} and (l.local_at::time >= cov.${v("hoursFrom")} or l.local_at::time < cov.${v("hoursTo")}))) as in_hours
  ) h
  where cov.${v("tenant")} = entitlement_candidates.tenant and cov.${v("status")} = 'active'
    and (cov.${v("contract")} is null or k.${c("status")}::text in ('active', 'expired'))
    and ((cov.${v("asset")} is not null and cov.${v("asset")} = p_asset) or ${customerMatch})
$$;
revoke execute on function ${fn("entitlement_candidates")}(${ctx.idType}, text, text, uuid, timestamptz, text) from public, anon, authenticated;

-- Which coverage applies to a job, without a permission check. The winner is
-- the eligible coverage (in its dates and hours, covering the line) with the
-- lowest priority number; ties go to a coverage on the asset itself, then the
-- cheaper price rule (included, discount, rate), then the latest start, then
-- the id. Warranties default to priority 10 and contracts to 100.
-- Warning is none, expired, outside_hours or not_covered; creation is never
-- blocked by it. Internal: the public wrapper, the price function and the
-- dispatch hook call it.
create or replace function ${fn("entitlement_for")}(tenant ${ctx.idType}, subject_type text, subject_id text, asset_id uuid, at timestamptz default null, line text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_at timestamptz := coalesce(entitlement_for.at, now());
  v_line text := entitlement_for.line;
  v_win record;
  v_warning text := 'none';
  v_reason text;
  v_others jsonb;
begin
  if v_line is not null and v_line not in (${list(COVERAGE_LINES)}) then
    ${fail("COVERAGE_INVALID", "line is labour, parts or travel", "22023")}
  end if;
  select * into v_win from ${fn("entitlement_candidates")}(entitlement_for.tenant, entitlement_for.subject_type, entitlement_for.subject_id, entitlement_for.asset_id, v_at, v_line) c
  where c.in_window and c.in_hours and c.covers
  order by c.priority, c.asset_specific desc, c.price_rank, c.from_on desc nulls last, c.id
  limit 1;
  if found then
    select coalesce(jsonb_agg(c.id order by c.priority, c.asset_specific desc, c.price_rank, c.from_on desc nulls last, c.id), '[]'::jsonb) into v_others
    from ${fn("entitlement_candidates")}(entitlement_for.tenant, entitlement_for.subject_type, entitlement_for.subject_id, entitlement_for.asset_id, v_at, v_line) c
    where c.in_window and c.in_hours and c.covers and c.id <> v_win.id;
    v_reason := v_win.source || ' coverage ' || v_win.id::text || ' applies: priority ' || v_win.priority::text
      || case when v_win.asset_specific then ', on the asset itself' else ', for the customer' end
      || case when jsonb_array_length(v_others) > 0 then '; it outranks ' || jsonb_array_length(v_others)::text || ' other eligible coverage' else '' end;
    return jsonb_build_object('source', v_win.source, 'coverageId', v_win.id, 'contractId', v_win.contract_id, 'slaPolicyId', v_win.sla_policy,
      'covered', true, 'warning', 'none', 'reason', v_reason, 'outranked', v_others);
  end if;
  select * into v_win from ${fn("entitlement_candidates")}(entitlement_for.tenant, entitlement_for.subject_type, entitlement_for.subject_id, entitlement_for.asset_id, v_at, v_line) c
  where c.in_window and not c.in_hours and c.covers
  order by c.priority, c.asset_specific desc, c.price_rank, c.from_on desc nulls last, c.id
  limit 1;
  if found then
    return jsonb_build_object('source', v_win.source, 'coverageId', v_win.id, 'contractId', v_win.contract_id, 'slaPolicyId', v_win.sla_policy,
      'covered', false, 'warning', 'outside_hours', 'reason', v_win.source || ' coverage ' || v_win.id::text || ' does not cover this time of day', 'outranked', '[]'::jsonb);
  end if;
  if exists (select 1 from ${fn("entitlement_candidates")}(entitlement_for.tenant, entitlement_for.subject_type, entitlement_for.subject_id, entitlement_for.asset_id, v_at, v_line) c where c.in_window and not c.covers) then
    v_warning := 'not_covered';
    v_reason := 'a coverage applies but does not cover ' || coalesce(v_line, 'this line');
  elsif exists (select 1 from ${fn("entitlement_candidates")}(entitlement_for.tenant, entitlement_for.subject_type, entitlement_for.subject_id, entitlement_for.asset_id, v_at, v_line) c where c.expired) then
    v_warning := 'expired';
    v_reason := 'the coverage ended before this day';
  else
    v_warning := 'not_covered';
    v_reason := 'no coverage applies';
  end if;
  return jsonb_build_object('source', 'none', 'coverageId', null, 'contractId', null, 'slaPolicyId', null,
    'covered', false, 'warning', v_warning, 'reason', v_reason, 'outranked', '[]'::jsonb);
end;
$$;
${serviceGrant(`${fn("entitlement_for")}(${ctx.idType}, text, text, uuid, timestamptz, text)`)}

-- Whether a job on an asset, for a customer, is covered at a moment (now by
-- default), by what, and with which response policy. line (labour, parts or
-- travel) asks about one kind of line. Returns { source, coverageId,
-- contractId, slaPolicyId, covered, warning, reason, outranked }. Needs
-- contracts.read.
create or replace function ${fn("resolve_entitlement")}(tenant ${ctx.idType}, subject_type text default null, subject_id text default null, asset_id uuid default null, at timestamptz default null, line text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("resolve_entitlement.tenant", read)} then
    ${fail("CONTRACT_FORBIDDEN", "not allowed to read coverage")}
  end if;
  return ${fn("entitlement_for")}(resolve_entitlement.tenant, resolve_entitlement.subject_type, resolve_entitlement.subject_id, resolve_entitlement.asset_id, resolve_entitlement.at, resolve_entitlement.line);
end;
$$;
${userGrant(`${fn("resolve_entitlement")}(${ctx.idType}, text, text, uuid, timestamptz, text)`)}

-- Prices a job line against its entitlement: a covered line defaults to the
-- included price (zero), the discount or the contract's hourly rate, with the
-- reason that links the coverage; an uncovered line keeps list_price. It never
-- blocks. override is covered or billable and needs contracts.override, so the
-- person who prices a job can't silently waive or add cost; it is audited.
-- Returns { price, listPrice, covered, source, coverageId, contractId, warning,
-- reason, overridden }, in minor units as text.
create or replace function ${fn("entitlement_price")}(tenant ${ctx.idType}, line text, list_price bigint, subject_type text default null, subject_id text default null, asset_id uuid default null, at timestamptz default null, currency text default null, override text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_ent jsonb;
  v_cov ${coverages}%rowtype;
  v_price bigint := entitlement_price.list_price;
  v_covered boolean;
  v_reason text;
  v_overridden boolean := false;
begin
  if not ${can("entitlement_price.tenant", read)} then
    ${fail("CONTRACT_FORBIDDEN", "not allowed to read coverage")}
  end if;
  if entitlement_price.line is null or entitlement_price.line not in (${list(COVERAGE_LINES)}) then
    ${fail("COVERAGE_INVALID", "line is labour, parts or travel", "22023")}
  end if;
  if entitlement_price.list_price is null or entitlement_price.list_price < 0 then
    ${fail("COVERAGE_INVALID", "list_price is 0 or more minor units", "22023")}
  end if;
  if entitlement_price.override is not null and entitlement_price.override not in ('covered', 'billable') then
    ${fail("COVERAGE_INVALID", "override is covered or billable", "22023")}
  end if;
  v_ent := ${fn("entitlement_for")}(entitlement_price.tenant, entitlement_price.subject_type, entitlement_price.subject_id, entitlement_price.asset_id, entitlement_price.at, entitlement_price.line);
  v_covered := (v_ent ->> 'covered')::boolean;
  v_reason := v_ent ->> 'reason';
  if v_covered then
    select * into v_cov from ${coverages} x where x.${v("id")} = (v_ent ->> 'coverageId')::uuid;
    if v_cov.${v("priceRule")} = 'included' then
      v_price := 0;
    elsif v_cov.${v("priceRule")} = 'discount' then
      v_price := round(entitlement_price.list_price * (10000 - v_cov.${v("discountBps")}) / 10000.0)::bigint;
    elsif entitlement_price.currency is null or entitlement_price.currency = v_cov.${v("rateCurrency")} then
      v_price := v_cov.${v("rateAmount")};
    else
      v_covered := false;
      v_reason := 'the coverage rate is in ' || v_cov.${v("rateCurrency")} || ', not ' || entitlement_price.currency;
    end if;
  end if;
  if entitlement_price.override is not null then
    if not ${can("entitlement_price.tenant", override)} then
      ${fail("CONTRACT_FORBIDDEN", "not allowed to override coverage")}
    end if;
    v_overridden := true;
    v_covered := entitlement_price.override = 'covered';
    v_price := case when v_covered then 0 else entitlement_price.list_price end;
    v_reason := 'overridden to ' || entitlement_price.override || ' (' || coalesce(v_reason, 'no coverage') || ')';
    ${ctx.record({
      type: "contract_coverage.override_applied",
      payload: `jsonb_build_object('organizationId', entitlement_price.tenant, 'coverageId', v_ent -> 'coverageId', 'line', entitlement_price.line, 'override', entitlement_price.override)`,
      subject: "'coverages/' || coalesce(v_ent ->> 'coverageId', 'none')",
      tenant: "entitlement_price.tenant::text",
      audit: {
        category: "billing",
        targetType: "contract_coverage",
        recordId: "coalesce(v_ent ->> 'coverageId', 'none')",
        summary: "'overrode a coverage price'",
      },
    })}
  end if;
  return jsonb_build_object('price', v_price::text, 'listPrice', entitlement_price.list_price::text, 'covered', v_covered,
    'source', v_ent -> 'source', 'coverageId', v_ent -> 'coverageId', 'contractId', v_ent -> 'contractId',
    'warning', v_ent -> 'warning', 'reason', v_reason, 'overridden', v_overridden);
end;
$$;
${userGrant(`${fn("entitlement_price")}(${ctx.idType}, text, bigint, text, text, uuid, timestamptz, text, text)`)}

-- Creates a draft coverage, or changes the draft coverage_id names. A coverage
-- that is approved or active is never edited; revise_contract_coverage copies
-- it into a new draft version. attrs: contractId, source, assetId, label,
-- coversLabour, coversParts, coversTravel, priceRule, discountBps, rateAmount,
-- rateCurrency, days, hoursFrom, hoursTo, timeZone, slaPolicyId, priority,
-- startsOn, endsOn. Needs contracts.write.
create or replace function ${fn("save_contract_coverage")}(tenant ${ctx.idType}, attrs jsonb, coverage_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(save_contract_coverage.attrs, '{}'::jsonb);
  v_old ${coverages}%rowtype;
  v_row ${coverages}%rowtype;
  v_source text;
begin
  if not ${can("save_contract_coverage.tenant", write)} then
    ${fail("CONTRACT_FORBIDDEN", "not allowed to change coverage")}
  end if;
  if save_contract_coverage.coverage_id is not null then
    ${loadRecordUnguarded(`select * into v_old from ${coverages} x where x.${v("id")} = save_contract_coverage.coverage_id and x.${v("tenant")} = save_contract_coverage.tenant for update;`, fail("COVERAGE_NOT_FOUND", "no such coverage", "P0002"), "organization argument", 4)}
    if v_old.${v("status")} <> 'draft' then
      ${conflict("COVERAGE_STATE", "only a draft coverage can change; revise it into a new version")}
    end if;
  end if;
  v_source := coalesce(v_a ->> 'source', v_old.${v("source")}, 'contract');
  begin
    if save_contract_coverage.coverage_id is null then
      insert into ${coverages} (${v("tenant")}, ${v("contract")}, ${v("source")}, ${v("asset")}, ${v("label")}, ${v("coversLabour")}, ${v("coversParts")}, ${v("coversTravel")}, ${v("priceRule")}, ${v("discountBps")}, ${v("rateAmount")}, ${v("rateCurrency")}, ${v("days")}, ${v("hoursFrom")}, ${v("hoursTo")}, ${v("timeZone")}, ${v("slaPolicy")}, ${v("priority")}, ${v("startsOn")}, ${v("endsOn")}, ${v("createdBy")})
      values (save_contract_coverage.tenant, (v_a ->> 'contractId')::uuid, v_source, (v_a ->> 'assetId')::uuid, v_a ->> 'label',
        coalesce((v_a ->> 'coversLabour')::boolean, true), coalesce((v_a ->> 'coversParts')::boolean, true), coalesce((v_a ->> 'coversTravel')::boolean, true),
        coalesce(v_a ->> 'priceRule', 'included'), (v_a ->> 'discountBps')::integer, (v_a ->> 'rateAmount')::bigint, upper(v_a ->> 'rateCurrency'),
        (select array_agg(d::smallint) from jsonb_array_elements_text(v_a -> 'days') d), (v_a ->> 'hoursFrom')::time, (v_a ->> 'hoursTo')::time,
        coalesce(v_a ->> 'timeZone', 'UTC'), (v_a ->> 'slaPolicyId')::uuid, coalesce((v_a ->> 'priority')::integer, case when v_source = 'warranty' then 10 else 100 end),
        (v_a ->> 'startsOn')::date, (v_a ->> 'endsOn')::date, auth.uid())
      returning * into v_row;
    else
      update ${coverages} x set ${v("contract")} = case when v_a ? 'contractId' then (v_a ->> 'contractId')::uuid else x.${v("contract")} end,
        ${v("source")} = v_source, ${v("asset")} = case when v_a ? 'assetId' then (v_a ->> 'assetId')::uuid else x.${v("asset")} end,
        ${v("label")} = case when v_a ? 'label' then v_a ->> 'label' else x.${v("label")} end,
        ${v("coversLabour")} = coalesce((v_a ->> 'coversLabour')::boolean, x.${v("coversLabour")}), ${v("coversParts")} = coalesce((v_a ->> 'coversParts')::boolean, x.${v("coversParts")}),
        ${v("coversTravel")} = coalesce((v_a ->> 'coversTravel')::boolean, x.${v("coversTravel")}), ${v("priceRule")} = coalesce(v_a ->> 'priceRule', x.${v("priceRule")}),
        ${v("discountBps")} = case when v_a ? 'discountBps' then (v_a ->> 'discountBps')::integer else x.${v("discountBps")} end,
        ${v("rateAmount")} = case when v_a ? 'rateAmount' then (v_a ->> 'rateAmount')::bigint else x.${v("rateAmount")} end,
        ${v("rateCurrency")} = case when v_a ? 'rateCurrency' then upper(v_a ->> 'rateCurrency') else x.${v("rateCurrency")} end,
        ${v("days")} = case when v_a ? 'days' then (select array_agg(d::smallint) from jsonb_array_elements_text(v_a -> 'days') d) else x.${v("days")} end,
        ${v("hoursFrom")} = case when v_a ? 'hoursFrom' then (v_a ->> 'hoursFrom')::time else x.${v("hoursFrom")} end,
        ${v("hoursTo")} = case when v_a ? 'hoursTo' then (v_a ->> 'hoursTo')::time else x.${v("hoursTo")} end,
        ${v("timeZone")} = coalesce(v_a ->> 'timeZone', x.${v("timeZone")}), ${v("slaPolicy")} = case when v_a ? 'slaPolicyId' then (v_a ->> 'slaPolicyId')::uuid else x.${v("slaPolicy")} end,
        ${v("priority")} = coalesce((v_a ->> 'priority')::integer, x.${v("priority")}),
        ${v("startsOn")} = case when v_a ? 'startsOn' then (v_a ->> 'startsOn')::date else x.${v("startsOn")} end,
        ${v("endsOn")} = case when v_a ? 'endsOn' then (v_a ->> 'endsOn')::date else x.${v("endsOn")} end
      where x.${v("id")} = save_contract_coverage.coverage_id
      returning * into v_row;
    end if;
  exception when check_violation or foreign_key_violation or not_null_violation or invalid_text_representation or datetime_field_overflow or invalid_datetime_format or numeric_value_out_of_range then
    ${fail("COVERAGE_INVALID", "the coverage is incomplete or inconsistent: a contract coverage needs its contract, a warranty needs an asset and both dates, a discount a percentage, a rate an amount and currency, and hours need both ends", "22023")}
  end;
  return ${coverageJson("v_row")};
end;
$$;
${userGrant(`${fn("save_contract_coverage")}(${ctx.idType}, jsonb, uuid)`)}

-- Copies a coverage into a new draft with the next version, leaving the
-- active one in force until the draft is approved and activated. Needs
-- contracts.write.
create or replace function ${fn("revise_contract_coverage")}(coverage_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old ${coverages}%rowtype;
  v_row ${coverages}%rowtype;
begin
  select * into v_old from ${coverages} x where x.${v("id")} = revise_contract_coverage.coverage_id;
  if not found or not ${can(`v_old.${v("tenant")}`, write)} then
    ${fail("COVERAGE_NOT_FOUND", "no such coverage you can change", "P0002")}
  end if;
  if v_old.${v("status")} not in ('approved', 'active') then
    ${conflict("COVERAGE_STATE", "only an approved or active coverage is revised")}
  end if;
  insert into ${coverages} (${v("tenant")}, ${v("contract")}, ${v("source")}, ${v("asset")}, ${v("label")}, ${v("coversLabour")}, ${v("coversParts")}, ${v("coversTravel")}, ${v("priceRule")}, ${v("discountBps")}, ${v("rateAmount")}, ${v("rateCurrency")}, ${v("days")}, ${v("hoursFrom")}, ${v("hoursTo")}, ${v("timeZone")}, ${v("slaPolicy")}, ${v("priority")}, ${v("startsOn")}, ${v("endsOn")}, ${v("version")}, ${v("createdBy")})
  select x.${v("tenant")}, x.${v("contract")}, x.${v("source")}, x.${v("asset")}, x.${v("label")}, x.${v("coversLabour")}, x.${v("coversParts")}, x.${v("coversTravel")}, x.${v("priceRule")}, x.${v("discountBps")}, x.${v("rateAmount")}, x.${v("rateCurrency")}, x.${v("days")}, x.${v("hoursFrom")}, x.${v("hoursTo")}, x.${v("timeZone")}, x.${v("slaPolicy")}, x.${v("priority")}, x.${v("startsOn")}, x.${v("endsOn")},
    (select max(y.${v("version")}) + 1 from ${coverages} y where y.${v("tenant")} = x.${v("tenant")} and y.${v("contract")} is not distinct from x.${v("contract")} and y.${v("asset")} is not distinct from x.${v("asset")}), auth.uid()
  from ${coverages} x where x.${v("id")} = v_old.${v("id")}
  returning * into v_row;
  return ${coverageJson("v_row")};
end;
$$;
${userGrant(`${fn("revise_contract_coverage")}(uuid)`)}

-- Approves a draft coverage. Needs contracts.revise, which writing does not
-- grant, so the person who drafts a change does not approve it by default.
create or replace function ${fn("approve_contract_coverage")}(coverage_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${coverages}%rowtype;
begin
  select * into v_row from ${coverages} x where x.${v("id")} = approve_contract_coverage.coverage_id for update;
  if not found or not ${can(`v_row.${v("tenant")}`, revise)} then
    ${fail("COVERAGE_NOT_FOUND", "no such coverage you can approve", "P0002")}
  end if;
  if v_row.${v("status")} <> 'draft' then
    ${conflict("COVERAGE_STATE", "only a draft coverage is approved")}
  end if;
  update ${coverages} x set ${v("status")} = 'approved', ${v("approvedBy")} = auth.uid(), ${v("approvedAt")} = now()
  where x.${v("id")} = v_row.${v("id")}
  returning * into v_row;
  return ${coverageJson("v_row")};
end;
$$;
${userGrant(`${fn("approve_contract_coverage")}(uuid)`)}

-- Makes an approved coverage the one in force for its contract and asset and
-- retires the one it replaces. Needs contracts.revise.
create or replace function ${fn("activate_contract_coverage")}(coverage_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${coverages}%rowtype;
begin
  select * into v_row from ${coverages} x where x.${v("id")} = activate_contract_coverage.coverage_id for update;
  if not found or not ${can(`v_row.${v("tenant")}`, revise)} then
    ${fail("COVERAGE_NOT_FOUND", "no such coverage you can activate", "P0002")}
  end if;
  if v_row.${v("status")} <> 'approved' then
    ${conflict("COVERAGE_STATE", "only an approved coverage is activated")}
  end if;
  update ${coverages} x set ${v("status")} = 'retired'
  where x.${v("tenant")} = v_row.${v("tenant")} and x.${v("contract")} is not distinct from v_row.${v("contract")}
    and x.${v("asset")} is not distinct from v_row.${v("asset")} and x.${v("status")} = 'active';
  update ${coverages} x set ${v("status")} = 'active' where x.${v("id")} = v_row.${v("id")} returning * into v_row;
  ${record("contract_coverage.activated", "v_row", "'activated a coverage'")}
  return ${coverageJson("v_row")};
end;
$$;
${userGrant(`${fn("activate_contract_coverage")}(uuid)`)}

-- Starts a warranty on an asset: labour and parts included for months from
-- starts_on (today by default), at priority 10, replacing the asset's active
-- warranty. Call it when a serialized product with a warranty is delivered.
-- attrs may carry label, slaPolicyId, coversLabour, coversParts, coversTravel
-- and priority. Needs contracts.manage.
create or replace function ${fn("grant_warranty")}(tenant ${ctx.idType}, asset_id uuid, months integer, starts_on date default null, attrs jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(grant_warranty.attrs, '{}'::jsonb);
  v_from date := coalesce(grant_warranty.starts_on, current_date);
  v_row ${coverages}%rowtype;
begin
  if not ${can("grant_warranty.tenant", manage)} then
    ${fail("CONTRACT_FORBIDDEN", "not allowed to grant a warranty")}
  end if;
  if grant_warranty.asset_id is null or grant_warranty.months is null or grant_warranty.months < 1 or grant_warranty.months > 1200 then
    ${fail("COVERAGE_INVALID", "name an asset and a warranty of 1 to 1200 months", "22023")}
  end if;
  update ${coverages} x set ${v("status")} = 'retired'
  where x.${v("tenant")} = grant_warranty.tenant and x.${v("contract")} is null and x.${v("asset")} = grant_warranty.asset_id and x.${v("status")} = 'active';
  insert into ${coverages} (${v("tenant")}, ${v("source")}, ${v("asset")}, ${v("label")}, ${v("coversLabour")}, ${v("coversParts")}, ${v("coversTravel")}, ${v("priceRule")}, ${v("slaPolicy")}, ${v("priority")}, ${v("startsOn")}, ${v("endsOn")}, ${v("version")}, ${v("status")}, ${v("approvedBy")}, ${v("approvedAt")}, ${v("createdBy")})
  values (grant_warranty.tenant, 'warranty', grant_warranty.asset_id, coalesce(v_a ->> 'label', 'Warranty'),
    coalesce((v_a ->> 'coversLabour')::boolean, true), coalesce((v_a ->> 'coversParts')::boolean, true), coalesce((v_a ->> 'coversTravel')::boolean, false),
    'included', (v_a ->> 'slaPolicyId')::uuid, coalesce((v_a ->> 'priority')::integer, 10), v_from, (v_from + make_interval(months => grant_warranty.months))::date - 1,
    coalesce((select max(y.${v("version")}) + 1 from ${coverages} y where y.${v("tenant")} = grant_warranty.tenant and y.${v("contract")} is null and y.${v("asset")} = grant_warranty.asset_id), 1),
    'active', auth.uid(), now(), auth.uid())
  returning * into v_row;
  ${record("contract_coverage.activated", "v_row", "'granted a warranty'")}
  return ${coverageJson("v_row")};
end;
$$;
${userGrant(`${fn("grant_warranty")}(${ctx.idType}, uuid, integer, date, jsonb)`)}

-- The coverages of a contract, an asset or the organization, newest version
-- first. Needs contracts.read.
create or replace function ${fn("list_contract_coverages")}(tenant ${ctx.idType}, contract_id uuid default null, asset_id uuid default null, status text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("list_contract_coverages.tenant", read)} then
    ${fail("CONTRACT_FORBIDDEN", "not allowed to read coverage")}
  end if;
  return (
    select coalesce(jsonb_agg(${coverageJson("q")} order by q.${v("createdAt")} desc, q.${v("id")}), '[]'::jsonb)
    from (
      select * from ${coverages} x
      where x.${v("tenant")} = list_contract_coverages.tenant
        and (list_contract_coverages.contract_id is null or x.${v("contract")} = list_contract_coverages.contract_id)
        and (list_contract_coverages.asset_id is null or x.${v("asset")} = list_contract_coverages.asset_id)
        and (list_contract_coverages.status is null or x.${v("status")} = list_contract_coverages.status)
      order by x.${v("createdAt")} desc, x.${v("id")}
      limit least(greatest(coalesce(list_contract_coverages.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
${userGrant(`${fn("list_contract_coverages")}(${ctx.idType}, uuid, uuid, text, integer)`)}
`;
}
