import type { BlockSqlContext } from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  loadRecord,
  loadRecordUnguarded,
  requireTouched,
} from "../record-guard.ts";
import { misconfigured, raise, userGrant } from "../shared.ts";
import { accountingSql, sqlList } from "./accounting-shared.ts";
import { appUniqueIndex, lockModuleTable } from "./over-app.ts";

/** What a default dimension value comes from, in the order of its priority. */
const DIMENSION_DEFAULT_SOURCES = [
  "account",
  "party",
  "dimension_value",
] as const;

/** What a rule applies to: one account or every account of a type. */
const DIMENSION_RULE_SCOPES = ["account", "account_type"] as const;

/** `code_mandatory`, `same_code` (one value) or `no_code` (none). */
const DIMENSION_RULE_MODES = [
  "code_mandatory",
  "same_code",
  "no_code",
] as const;

/** How an allocation weighs its targets. */
const ALLOCATION_BASES = ["percentage", "statistical"] as const;

/** The entry source types a post never applies defaults or rules to. */
const DIMENSION_EXEMPT_SOURCES = [
  "fx_revaluation",
  "fiscal_year",
  "opening_balance",
  "allocation",
] as const;

const TABLES = [
  "dimensionDefaults",
  "dimensionRules",
  "dimensionBlocks",
  "allocationRules",
  "allocationTargets",
  "allocationRuns",
] as const;

/** Whether the dimension rule and allocation tables are on. */
export function dimensionRulesOn(ctx: BlockSqlContext): boolean {
  return TABLES.every((table) => ctx.hasTable(table));
}

/**
 * The predicate that matches `column` (a dimensions object) against a filter:
 * `@>` the filter itself, or, with the dimension rule tables on, `@>` any
 * filter its `{ "rollup": code }` values expand to.
 */
export function dimensionFilter(
  ctx: BlockSqlContext,
  column: string,
  tenant: string,
  filter: string,
): string {
  if (!dimensionRulesOn(ctx)) {
    return `${column} @> ${filter}`;
  }

  return `${column} @> any((select ${ctx.fn("accounting_expand_dimension_filter")}(${tenant}, ${filter}))::jsonb[])`;
}

/**
 * The call `accounting_post` makes: it fills the dimensions a line omits from
 * the defaults and checks the rules and blocked pairs. System postings, a
 * year-end close, reversals and ledger imports are exempt.
 */
export function dimensionPostCheck(ctx: BlockSqlContext): string {
  if (!dimensionRulesOn(ctx)) {
    return "";
  }

  const e = (column: string): string => ctx.col("entries", column);

  return `perform ${ctx.fn("accounting_apply_dimension_rules")}(v_row.${e("id")},
    coalesce(accounting_post.closing, false) or better_supabase.import_run() is not null
    or v_row.${e("reverses")} is not null
    or v_row.${e("sourceType")} in (${sqlList(DIMENSION_EXEMPT_SOURCES)}));`;
}

/**
 * Hierarchies, defaults, required and blocked combinations and allocation runs
 * for the dimensions.
 */
export function accountingDimensionRules(ctx: BlockSqlContext): string {
  if (!dimensionRulesOn(ctx)) {
    return "";
  }

  const accounts = ctx.table("accounts");
  const periods = ctx.table("periods");
  const entries = ctx.table("entries");
  const lines = ctx.table("lines");
  const dimensions = ctx.table("dimensions");
  const values = ctx.table("dimensionValues");
  const defaults = ctx.table("dimensionDefaults");
  const rules = ctx.table("dimensionRules");
  const blocks = ctx.table("dimensionBlocks");
  const allocations = ctx.table("allocationRules");
  const targets = ctx.table("allocationTargets");
  const runs = ctx.table("allocationRuns");
  const a = (column: string): string => ctx.col("accounts", column);
  const p = (column: string): string => ctx.col("periods", column);
  const e = (column: string): string => ctx.col("entries", column);
  const l = (column: string): string => ctx.col("lines", column);
  const d = (column: string): string => ctx.col("dimensions", column);
  const v = (column: string): string => ctx.col("dimensionValues", column);
  const df = (column: string): string => ctx.col("dimensionDefaults", column);
  const dr = (column: string): string => ctx.col("dimensionRules", column);
  const db = (column: string): string => ctx.col("dimensionBlocks", column);
  const ar = (column: string): string => ctx.col("allocationRules", column);
  const at = (column: string): string => ctx.col("allocationTargets", column);
  const au = (column: string): string => ctx.col("allocationRuns", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const sql = accountingSql(ctx);
  const hasParent = ctx.has("dimensionValues", "parent");

  const name = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, tenant: string): string =>
    `${lockModuleTable(ctx, logical, { read: true })}
${renderPolicy(
  makePolicy({
    table: ctx.table(logical),
    name: name(logical, "read"),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(tenant, sql.read),
  }),
  { target: ctx.table(logical) },
)}`;

  const invalid = (message: string): string =>
    sql.invalid("ACCOUNTING_DIMENSION", message);

  const manage = (tenant: string, what: string): string =>
    `if not ${sql.allowed(tenant, sql.manage)} then
    ${sql.forbidden("ACCOUNTING_DIMENSION", `not allowed to manage ${what}`)}
  end if;`;

  const defaultJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${df("id")}, 'organizationId', ${row}.${df("tenant")}, 'sourceKind', ${row}.${df("sourceKind")}, 'sourceKey', ${row}.${df("sourceKey")}, 'dimensionId', ${row}.${df("dimension")}, 'valueId', ${row}.${df("value")}, 'priority', ${row}.${df("priority")})`;

  const ruleJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${dr("id")}, 'organizationId', ${row}.${dr("tenant")}, 'scopeKind', ${row}.${dr("scopeKind")}, 'scopeKey', ${row}.${dr("scopeKey")}, 'dimensionId', ${row}.${dr("dimension")}, 'mode', ${row}.${dr("mode")}, 'valueId', ${row}.${dr("value")})`;

  const allocationJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${ar("id")}, 'organizationId', ${row}.${ar("tenant")}, 'name', ${row}.${ar("name")}, 'sourceAccountId', ${row}.${ar("sourceAccount")}, 'sourceDimensions', ${row}.${ar("sourceDimensions")}, 'dimensionId', ${row}.${ar("dimension")}, 'basis', ${row}.${ar("basis")}, 'active', ${row}.${ar("active")}, 'targets', coalesce((select jsonb_agg(jsonb_build_object('valueId', tg.${at("value")}, 'code', tv.${v("code")}, 'weight', tg.${at("weight")}::text) order by tv.${v("code")}) from ${targets} tg join ${values} tv on tv.${v("id")} = tg.${at("value")} where tg.${at("rule")} = ${row}.${ar("id")}), '[]'::jsonb), 'createdAt', ${row}.${ar("createdAt")}, 'updatedAt', ${row}.${ar("updatedAt")})`;

  const runJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${au("id")}, 'organizationId', ${row}.${au("tenant")}, 'ruleId', ${row}.${au("rule")}, 'periodId', ${row}.${au("period")}, 'entryId', ${row}.${au("entry")}, 'amount', ${row}.${au("amount")}::text, 'createdAt', ${row}.${au("createdAt")})`;

  /** The id of a dimension by key, or a not found error. */
  const dimensionOf = (tenant: string, key: string, into: string): string =>
    `select y.${d("id")} into ${into} from ${dimensions} y where y.${d("tenant")} = ${tenant} and y.${d("key")} = ${key};
  if ${into} is null then
    ${sql.notFound("ACCOUNTING_DIMENSION", "dimension not found")}
  end if;`;

  /** The id of a value by dimension id and code, or a not found error. */
  const valueOf = (dimension: string, code: string, into: string): string =>
    `select y.${v("id")} into ${into} from ${values} y where y.${v("dimension")} = ${dimension} and y.${v("code")} = ${code};
  if ${into} is null then
    ${sql.notFound("ACCOUNTING_DIMENSION", "dimension value not found")}
  end if;`;

  const saveHierarchy = hasParent
    ? `
-- Puts a dimension value under another value of the same dimension, or at the
-- top when parent_value_id is null. A value can't sit under itself or under
-- one of its own descendants. Needs accounting.manage.
create or replace function ${fn("set_accounting_dimension_value_parent")}(value_id uuid, parent_value_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_value ${values}%rowtype;
  v_parent ${values}%rowtype;
  v_dimension ${dimensions}%rowtype;
begin
  ${loadRecord(`select * into v_value from ${values} y where y.${v("id")} = set_accounting_dimension_value_parent.value_id for update;`, sql.notFound("ACCOUNTING_DIMENSION", "dimension value not found"), sql.hidden(`v_value.${v("tenant")}`, sql.notFound("ACCOUNTING_DIMENSION", "dimension value not found"), "ACCOUNTING_DIMENSION", sql.manage, "not allowed to manage dimensions"))}
  if set_accounting_dimension_value_parent.parent_value_id is not null then
    select * into v_parent from ${values} y where y.${v("id")} = set_accounting_dimension_value_parent.parent_value_id;
    if not found or v_parent.${v("dimension")} <> v_value.${v("dimension")} then
      ${invalid("a parent is a value of the same dimension")}
    end if;
    if v_parent.${v("id")} = v_value.${v("id")} or exists (
      with recursive up (id) as (
        select v_parent.${v("id")}
        union
        select y.${v("parent")} from ${values} y join up on y.${v("id")} = up.id where y.${v("parent")} is not null
      )
      select 1 from up where up.id = v_value.${v("id")}
    ) then
      ${invalid("a dimension value can't sit under itself or its own descendants")}
    end if;
  end if;
  update ${values} y set ${v("parent")} = set_accounting_dimension_value_parent.parent_value_id where y.${v("id")} = v_value.${v("id")};
  select * into v_dimension from ${dimensions} y where y.${d("id")} = v_value.${v("dimension")};
  return jsonb_build_object('id', v_value.${v("id")}, 'dimensionId', v_value.${v("dimension")}, 'dimensionKey', v_dimension.${d("key")}, 'code', v_value.${v("code")},
    'parentId', set_accounting_dimension_value_parent.parent_value_id);
end;
$$;
${userGrant(`${fn("set_accounting_dimension_value_parent")}(uuid, uuid)`)}
`
    : "";

  const family = hasParent
    ? `with recursive down (id, code) as (
    select w.${v("id")}, w.${v("code")} from ${values} w join ${dimensions} z on z.${d("id")} = w.${v("dimension")}
    where z.${d("tenant")} = accounting_dimension_value_family.tenant and z.${d("key")} = accounting_dimension_value_family.dimension_key
      and w.${v("code")} = accounting_dimension_value_family.code
    union
    select c.${v("id")}, c.${v("code")} from ${values} c join down on c.${v("parent")} = down.id
  )
  select coalesce(array_agg(down.code order by down.code), '{}'::text[]) from down`
    : "select case when accounting_dimension_value_family.code is null then '{}'::text[] else array[accounting_dimension_value_family.code] end";

  return `
-- Dimension hierarchies, defaults, rules, blocked pairs and allocations.
${
  hasParent
    ? `alter table ${values} add column if not exists ${v("parent")} uuid references ${values} (${v("id")}) on delete set null;
create index if not exists ${name("dimensionValues", "parent_idx")} on ${values} (${v("parent")}) where ${v("parent")} is not null;`
    : ""
}
${hasParent ? `alter table ${values} drop constraint if exists ${name("dimensionValues", "parent_self_check")};\nalter table ${values} add constraint ${name("dimensionValues", "parent_self_check")} check (${v("parent")} is null or ${v("parent")} <> ${v("id")});` : ""}

create table if not exists ${defaults} (
  ${df("id")} uuid primary key default gen_random_uuid(),
  ${df("tenant")} ${idType} not null,
  -- Where the default comes from: an account, a party (customer, supplier or
  -- employee) or another dimension value (a relationship default).
  ${df("sourceKind")} text not null check (${df("sourceKind")} in (${sqlList(DIMENSION_DEFAULT_SOURCES)})),
  -- The account or party id, or the dimension value id, as text.
  ${df("sourceKey")} text not null check (length(${df("sourceKey")}) between 1 and 100),
  ${df("dimension")} uuid not null references ${dimensions} (${d("id")}) on delete cascade,
  ${df("value")} uuid not null references ${values} (${v("id")}) on delete cascade,
  -- Lower wins when two sources default the same dimension of a line.
  ${df("priority")} smallint not null default 10 check (${df("priority")} between 1 and 100),
  ${df("createdAt")} timestamptz not null default now(),
  unique (${df("tenant")}, ${df("sourceKind")}, ${df("sourceKey")}, ${df("dimension")})
);${appUniqueIndex(ctx, "dimensionDefaults", ["tenant", "sourceKind", "sourceKey", "dimension"])}
create index if not exists ${name("dimensionDefaults", "value_idx")} on ${defaults} (${df("value")});
create index if not exists ${name("dimensionDefaults", "dimension_idx")} on ${defaults} (${df("dimension")});
${readPolicy("dimensionDefaults", df("tenant"))}

create table if not exists ${rules} (
  ${dr("id")} uuid primary key default gen_random_uuid(),
  ${dr("tenant")} ${idType} not null,
  ${dr("scopeKind")} text not null check (${dr("scopeKind")} in (${sqlList(DIMENSION_RULE_SCOPES)})),
  -- The account id, or the account type, as text.
  ${dr("scopeKey")} text not null check (length(${dr("scopeKey")}) between 1 and 100),
  ${dr("dimension")} uuid not null references ${dimensions} (${d("id")}) on delete cascade,
  ${dr("mode")} text not null check (${dr("mode")} in (${sqlList(DIMENSION_RULE_MODES)})),
  -- The one value a same_code rule allows.
  ${dr("value")} uuid references ${values} (${v("id")}) on delete cascade,
  ${dr("createdAt")} timestamptz not null default now(),
  check ((${dr("mode")} = 'same_code') = (${dr("value")} is not null)),
  unique (${dr("tenant")}, ${dr("scopeKind")}, ${dr("scopeKey")}, ${dr("dimension")})
);${appUniqueIndex(ctx, "dimensionRules", ["tenant", "scopeKind", "scopeKey", "dimension"])}
create index if not exists ${name("dimensionRules", "dimension_idx")} on ${rules} (${dr("dimension")});
create index if not exists ${name("dimensionRules", "value_idx")} on ${rules} (${dr("value")}) where ${dr("value")} is not null;
${readPolicy("dimensionRules", dr("tenant"))}

create table if not exists ${blocks} (
  ${db("id")} uuid primary key default gen_random_uuid(),
  ${db("tenant")} ${idType} not null,
  -- Two values of different dimensions that no line may carry together.
  ${db("valueA")} uuid not null references ${values} (${v("id")}) on delete cascade,
  ${db("valueB")} uuid not null references ${values} (${v("id")}) on delete cascade,
  ${db("createdAt")} timestamptz not null default now(),
  check (${db("valueA")} < ${db("valueB")}),
  unique (${db("tenant")}, ${db("valueA")}, ${db("valueB")})
);${appUniqueIndex(ctx, "dimensionBlocks", ["tenant", "valueA", "valueB"])}
create index if not exists ${name("dimensionBlocks", "value_a_idx")} on ${blocks} (${db("valueA")});
create index if not exists ${name("dimensionBlocks", "value_b_idx")} on ${blocks} (${db("valueB")});
${readPolicy("dimensionBlocks", db("tenant"))}

create table if not exists ${allocations} (
  ${ar("id")} uuid primary key default gen_random_uuid(),
  ${ar("tenant")} ${idType} not null,
  ${ar("name")} text not null check (length(${ar("name")}) between 1 and 200),
  -- The cost that is spread: the net debit on this account in the period, on
  -- lines that carry the source dimensions and none of the target dimension.
  ${ar("sourceAccount")} uuid not null references ${accounts} (${a("id")}) on delete restrict,
  ${ar("sourceDimensions")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${ar("sourceDimensions")}) = 'object'),
  -- The dimension whose values receive the cost.
  ${ar("dimension")} uuid not null references ${dimensions} (${d("id")}) on delete restrict,
  -- percentage weights add up to 100; statistical weights are any basis, such as square meters.
  ${ar("basis")} text not null default 'statistical' check (${ar("basis")} in (${sqlList(ALLOCATION_BASES)})),
  ${ar("active")} boolean not null default true,
  ${ar("createdAt")} timestamptz not null default now(),
  ${ar("updatedAt")} timestamptz not null default now(),
  unique (${ar("tenant")}, ${ar("name")})
);${appUniqueIndex(ctx, "allocationRules", ["tenant", "name"])}
create index if not exists ${name("allocationRules", "source_account_idx")} on ${allocations} (${ar("sourceAccount")});
create index if not exists ${name("allocationRules", "dimension_idx")} on ${allocations} (${ar("dimension")});
${readPolicy("allocationRules", ar("tenant"))}

create table if not exists ${targets} (
  ${at("id")} uuid primary key default gen_random_uuid(),
  ${at("tenant")} ${idType} not null,
  ${at("rule")} uuid not null references ${allocations} (${ar("id")}) on delete cascade,
  ${at("value")} uuid not null references ${values} (${v("id")}) on delete restrict,
  ${at("weight")} numeric not null check (${at("weight")} > 0),
  unique (${at("rule")}, ${at("value")})
);${appUniqueIndex(ctx, "allocationTargets", ["rule", "value"])}
create index if not exists ${name("allocationTargets", "value_idx")} on ${targets} (${at("value")});
${readPolicy("allocationTargets", at("tenant"))}

create table if not exists ${runs} (
  ${au("id")} uuid primary key default gen_random_uuid(),
  ${au("tenant")} ${idType} not null,
  ${au("rule")} uuid not null references ${allocations} (${ar("id")}) on delete restrict,
  ${au("period")} uuid not null references ${periods} (${p("id")}) on delete restrict,
  -- Null when there was nothing to allocate.
  ${au("entry")} uuid references ${entries} (${e("id")}) on delete restrict,
  ${au("amount")} bigint not null,
  ${au("createdBy")} uuid,
  ${au("createdAt")} timestamptz not null default now(),
  unique (${au("rule")}, ${au("period")})
);${appUniqueIndex(ctx, "allocationRuns", ["rule", "period"])}
create index if not exists ${name("allocationRuns", "period_idx")} on ${runs} (${au("period")});
create index if not exists ${name("allocationRuns", "entry_idx")} on ${runs} (${au("entry")}) where ${au("entry")} is not null;
${readPolicy("allocationRuns", au("tenant"))}
${saveHierarchy}
-- The value and every value below it, as codes. A value with no hierarchy
-- returns itself, and an unknown value returns an empty array.
create or replace function ${fn("accounting_dimension_value_family")}(tenant ${idType}, dimension_key text, code text)
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$
  ${family}
$$;
${userGrant(`${fn("accounting_dimension_value_family")}(${idType}, text, text)`)}

-- Turns a dimensions filter into the filters a report matches with @>. A key
-- whose value is { "rollup": "code" } stands for that value and every value
-- below it; any other filter comes back as it is.
create or replace function ${fn("accounting_expand_dimension_filter")}(tenant ${idType}, filter jsonb)
returns jsonb[]
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_result jsonb[] := array[coalesce(accounting_expand_dimension_filter.filter, '{}'::jsonb)];
  v_item record;
  v_codes text[];
  v_next jsonb[];
  v_one jsonb;
begin
  if accounting_expand_dimension_filter.filter is null or not exists (
    select 1 from jsonb_each(accounting_expand_dimension_filter.filter) q where jsonb_typeof(q.value) = 'object'
  ) then
    return v_result;
  end if;
  for v_item in select q.key, q.value from jsonb_each(accounting_expand_dimension_filter.filter) q where jsonb_typeof(q.value) = 'object' loop
    v_codes := ${fn("accounting_dimension_value_family")}(accounting_expand_dimension_filter.tenant, v_item.key, v_item.value ->> 'rollup');
    if cardinality(v_codes) = 0 then
      v_codes := array[coalesce(v_item.value ->> 'rollup', '')];
    end if;
    v_next := '{}'::jsonb[];
    foreach v_one in array v_result loop
      v_next := v_next || array(select (v_one - v_item.key) || jsonb_build_object(v_item.key, c) from unnest(v_codes) c);
    end loop;
    v_result := v_next;
  end loop;
  return v_result;
end;
$$;
${userGrant(`${fn("accounting_expand_dimension_filter")}(${idType}, jsonb)`)}

-- Fills the dimensions the lines of a draft entry omit from the defaults, then
-- checks the required, same code and no code rules and the blocked pairs.
-- Called by accounting_post; exempt skips both.
create or replace function ${fn("accounting_apply_dimension_rules")}(entry_id uuid, exempt boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_entry ${entries}%rowtype;
  v_line record;
  v_pick record;
  v_dims jsonb;
  v_bad record;
begin
  if coalesce(accounting_apply_dimension_rules.exempt, false) then
    return;
  end if;
  ${loadRecordUnguarded(`select * into v_entry from ${entries} y where y.${e("id")} = accounting_apply_dimension_rules.entry_id;`, "return;", "internal function")}
  for v_line in select y.${l("id")} as id, y.${l("account")} as account, y.${l("party")} as party, y.${l("dimensions")} as dimensions
    from ${lines} y where y.${l("entry")} = v_entry.${e("id")} order by y.${l("position")}, y.${l("id")}
  loop
    v_dims := v_line.dimensions;
    for v_pick in
      select distinct on (z.${d("key")}) z.${d("key")} as key, w.${v("code")} as code
      from ${defaults} y
      join ${dimensions} z on z.${d("id")} = y.${df("dimension")}
      join ${values} w on w.${v("id")} = y.${df("value")}
      where y.${df("tenant")} = v_entry.${e("tenant")} and y.${df("sourceKind")} in ('account', 'party') and w.${v("archivedAt")} is null
        and ((y.${df("sourceKind")} = 'party' and y.${df("sourceKey")} = v_line.party::text)
          or (y.${df("sourceKind")} = 'account' and y.${df("sourceKey")} = v_line.account::text))
      order by z.${d("key")}, y.${df("priority")}, y.${df("sourceKind")}
    loop
      if not v_dims ? v_pick.key then
        v_dims := v_dims || jsonb_build_object(v_pick.key, v_pick.code);
      end if;
    end loop;
    for v_pick in
      select distinct on (tz.${d("key")}) tz.${d("key")} as key, tw.${v("code")} as code
      from jsonb_each_text(v_dims) cur
      join ${dimensions} sz on sz.${d("tenant")} = v_entry.${e("tenant")} and sz.${d("key")} = cur.key
      join ${values} sw on sw.${v("dimension")} = sz.${d("id")} and sw.${v("code")} = cur.value
      join ${defaults} y on y.${df("tenant")} = v_entry.${e("tenant")} and y.${df("sourceKind")} = 'dimension_value' and y.${df("sourceKey")} = sw.${v("id")}::text
      join ${dimensions} tz on tz.${d("id")} = y.${df("dimension")}
      join ${values} tw on tw.${v("id")} = y.${df("value")}
      where tw.${v("archivedAt")} is null
      order by tz.${d("key")}, y.${df("priority")}
    loop
      if not v_dims ? v_pick.key then
        v_dims := v_dims || jsonb_build_object(v_pick.key, v_pick.code);
      end if;
    end loop;
    if v_dims is distinct from v_line.dimensions then
      update ${lines} y set ${l("dimensions")} = v_dims where y.${l("id")} = v_line.id;
    end if;
  end loop;
  select q.account_code, q.dim_key, q.mode into v_bad
  from (
    select ac.${a("code")} as account_code, z.${d("key")} as dim_key, r.${dr("mode")} as mode,
      y.${l("dimensions")} as dims, w.${v("code")} as same_code
    from ${lines} y
    join ${accounts} ac on ac.${a("id")} = y.${l("account")}
    join ${rules} r on r.${dr("tenant")} = v_entry.${e("tenant")}
      and ((r.${dr("scopeKind")} = 'account' and r.${dr("scopeKey")} = ac.${a("id")}::text)
        or (r.${dr("scopeKind")} = 'account_type' and r.${dr("scopeKey")} = ac.${a("type")}
          and not exists (
            select 1 from ${rules} o
            where o.${dr("tenant")} = r.${dr("tenant")} and o.${dr("dimension")} = r.${dr("dimension")}
              and o.${dr("scopeKind")} = 'account' and o.${dr("scopeKey")} = ac.${a("id")}::text
          )))
    join ${dimensions} z on z.${d("id")} = r.${dr("dimension")}
    left join ${values} w on w.${v("id")} = r.${dr("value")}
    where y.${l("entry")} = v_entry.${e("id")}
  ) q
  where (q.mode = 'code_mandatory' and not q.dims ? q.dim_key)
    or (q.mode = 'no_code' and q.dims ? q.dim_key)
    or (q.mode = 'same_code' and q.dims ->> q.dim_key is distinct from q.same_code)
  order by q.account_code, q.dim_key
  limit 1;
  if found then
    if v_bad.mode = 'no_code' then
      ${raise("account % takes no % dimension", "22023", "ACCOUNTING_DIMENSION_NOT_ALLOWED", "v_bad.account_code", "v_bad.dim_key")}
    end if;
    ${raise("account % needs the % dimension", "22023", "ACCOUNTING_DIMENSION_REQUIRED", "v_bad.account_code", "v_bad.dim_key")}
  end if;
  if exists (
    select 1 from ${lines} y
    join ${blocks} b on b.${db("tenant")} = v_entry.${e("tenant")}
    join ${values} wa on wa.${v("id")} = b.${db("valueA")}
    join ${dimensions} za on za.${d("id")} = wa.${v("dimension")}
    join ${values} wb on wb.${v("id")} = b.${db("valueB")}
    join ${dimensions} zb on zb.${d("id")} = wb.${v("dimension")}
    where y.${l("entry")} = v_entry.${e("id")}
      and y.${l("dimensions")} ->> za.${d("key")} = wa.${v("code")}
      and y.${l("dimensions")} ->> zb.${d("key")} = wb.${v("code")}
  ) then
    ${raise("a line carries dimension values that are blocked together", "22023", "ACCOUNTING_DIMENSION_BLOCKED")}
  end if;
end;
$$;
revoke execute on function ${fn("accounting_apply_dimension_rules")}(uuid, boolean) from public, anon, authenticated;

-- Sets the dimension value a source defaults on a line that omits the dimension.
-- sourceKind is account, party or dimension_value (a relationship default: a
-- customer presets a location, a location presets a region); source_key is the
-- account, party or value id. A lower priority wins. A null value_code removes
-- the default. Needs accounting.manage.
create or replace function ${fn("upsert_accounting_dimension_default")}(tenant ${idType}, source_kind text, source_key text, dimension_key text, value_code text, priority integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dimension uuid;
  v_value uuid;
  v_row ${defaults}%rowtype;
begin
  ${manage("upsert_accounting_dimension_default.tenant", "dimension defaults")}
  if upsert_accounting_dimension_default.source_kind is null or upsert_accounting_dimension_default.source_kind not in (${sqlList(DIMENSION_DEFAULT_SOURCES)})
    or length(coalesce(upsert_accounting_dimension_default.source_key, '')) not between 1 and 100
    or coalesce(upsert_accounting_dimension_default.priority, 10) not between 1 and 100 then
    ${invalid("a default needs a source kind of account, party or dimension_value, a source key and a priority from 1 to 100")}
  end if;
  ${dimensionOf("upsert_accounting_dimension_default.tenant", "upsert_accounting_dimension_default.dimension_key", "v_dimension")}
  if upsert_accounting_dimension_default.value_code is null then
    delete from ${defaults} y
    where y.${df("tenant")} = upsert_accounting_dimension_default.tenant and y.${df("sourceKind")} = upsert_accounting_dimension_default.source_kind
      and y.${df("sourceKey")} = upsert_accounting_dimension_default.source_key and y.${df("dimension")} = v_dimension
    returning * into v_row;
    return case when v_row.${df("id")} is null then null else ${defaultJson("v_row")} end;
  end if;
  ${valueOf("v_dimension", "upsert_accounting_dimension_default.value_code", "v_value")}
  insert into ${defaults} (${df("tenant")}, ${df("sourceKind")}, ${df("sourceKey")}, ${df("dimension")}, ${df("value")}, ${df("priority")})
  values (upsert_accounting_dimension_default.tenant, upsert_accounting_dimension_default.source_kind, upsert_accounting_dimension_default.source_key,
    v_dimension, v_value, coalesce(upsert_accounting_dimension_default.priority, 10))
  on conflict (${df("tenant")}, ${df("sourceKind")}, ${df("sourceKey")}, ${df("dimension")}) do update
    set ${df("value")} = excluded.${df("value")}, ${df("priority")} = excluded.${df("priority")}
  returning * into v_row;
  return ${defaultJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_accounting_dimension_default")}(${idType}, text, text, text, text, integer)`)}

create or replace function ${fn("list_accounting_dimension_defaults")}(tenant ${idType})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${defaultJson("x")} order by x.${df("sourceKind")}, x.${df("sourceKey")}, x.${df("dimension")}), '[]'::jsonb)
  from ${defaults} x
  where x.${df("tenant")} = list_accounting_dimension_defaults.tenant
$$;
${userGrant(`${fn("list_accounting_dimension_defaults")}(${idType})`)}

-- Sets how a dimension is used on an account (scope_kind account, scope_key its
-- id) or on every account of a type (scope_kind account_type, scope_key such as
-- expense). mode is code_mandatory, same_code (value_code is the only value) or
-- no_code; a null mode removes the rule. A rule on an account wins over one on
-- its type. Posting checks it; system postings, year-end closes and ledger
-- imports are exempt. Needs accounting.manage.
create or replace function ${fn("upsert_accounting_dimension_rule")}(tenant ${idType}, scope_kind text, scope_key text, dimension_key text, mode text, value_code text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dimension uuid;
  v_value uuid;
  v_row ${rules}%rowtype;
begin
  ${manage("upsert_accounting_dimension_rule.tenant", "dimension rules")}
  if upsert_accounting_dimension_rule.scope_kind is null or upsert_accounting_dimension_rule.scope_kind not in (${sqlList(DIMENSION_RULE_SCOPES)})
    or length(coalesce(upsert_accounting_dimension_rule.scope_key, '')) not between 1 and 100
    or (upsert_accounting_dimension_rule.mode is not null and upsert_accounting_dimension_rule.mode not in (${sqlList(DIMENSION_RULE_MODES)}))
    or coalesce(upsert_accounting_dimension_rule.mode = 'same_code', false) <> (upsert_accounting_dimension_rule.value_code is not null) then
    ${invalid("a rule needs a scope of account or account_type, a scope key, a mode of code_mandatory, same_code or no_code, and a value code only for same_code")}
  end if;
  if upsert_accounting_dimension_rule.scope_kind = 'account_type' and upsert_accounting_dimension_rule.scope_key not in (${sqlList(["asset", "liability", "equity", "income", "expense"])}) then
    ${invalid("an account type is asset, liability, equity, income or expense")}
  end if;
  ${dimensionOf("upsert_accounting_dimension_rule.tenant", "upsert_accounting_dimension_rule.dimension_key", "v_dimension")}
  if upsert_accounting_dimension_rule.mode is null then
    delete from ${rules} y
    where y.${dr("tenant")} = upsert_accounting_dimension_rule.tenant and y.${dr("scopeKind")} = upsert_accounting_dimension_rule.scope_kind
      and y.${dr("scopeKey")} = upsert_accounting_dimension_rule.scope_key and y.${dr("dimension")} = v_dimension
    returning * into v_row;
    return case when v_row.${dr("id")} is null then null else ${ruleJson("v_row")} end;
  end if;
  if upsert_accounting_dimension_rule.value_code is not null then
    ${valueOf("v_dimension", "upsert_accounting_dimension_rule.value_code", "v_value")}
  end if;
  insert into ${rules} (${dr("tenant")}, ${dr("scopeKind")}, ${dr("scopeKey")}, ${dr("dimension")}, ${dr("mode")}, ${dr("value")})
  values (upsert_accounting_dimension_rule.tenant, upsert_accounting_dimension_rule.scope_kind, upsert_accounting_dimension_rule.scope_key,
    v_dimension, upsert_accounting_dimension_rule.mode, v_value)
  on conflict (${dr("tenant")}, ${dr("scopeKind")}, ${dr("scopeKey")}, ${dr("dimension")}) do update
    set ${dr("mode")} = excluded.${dr("mode")}, ${dr("value")} = excluded.${dr("value")}
  returning * into v_row;
  return ${ruleJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_accounting_dimension_rule")}(${idType}, text, text, text, text, text)`)}

create or replace function ${fn("list_accounting_dimension_rules")}(tenant ${idType})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${ruleJson("x")} order by x.${dr("scopeKind")}, x.${dr("scopeKey")}, x.${dr("dimension")}), '[]'::jsonb)
  from ${rules} x
  where x.${dr("tenant")} = list_accounting_dimension_rules.tenant
$$;
${userGrant(`${fn("list_accounting_dimension_rules")}(${idType})`)}

-- Blocks (blocked true) or allows (false) a line carrying both values, which
-- belong to two different dimensions. Needs accounting.manage.
create or replace function ${fn("upsert_accounting_dimension_block")}(tenant ${idType}, dimension_a text, code_a text, dimension_b text, code_b text, blocked boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dimension_a uuid;
  v_dimension_b uuid;
  v_a uuid;
  v_b uuid;
begin
  ${manage("upsert_accounting_dimension_block.tenant", "dimension rules")}
  ${dimensionOf("upsert_accounting_dimension_block.tenant", "upsert_accounting_dimension_block.dimension_a", "v_dimension_a")}
  ${dimensionOf("upsert_accounting_dimension_block.tenant", "upsert_accounting_dimension_block.dimension_b", "v_dimension_b")}
  if v_dimension_a = v_dimension_b then
    ${invalid("a blocked pair is two values of different dimensions")}
  end if;
  ${valueOf("v_dimension_a", "upsert_accounting_dimension_block.code_a", "v_a")}
  ${valueOf("v_dimension_b", "upsert_accounting_dimension_block.code_b", "v_b")}
  if coalesce(upsert_accounting_dimension_block.blocked, true) then
    insert into ${blocks} (${db("tenant")}, ${db("valueA")}, ${db("valueB")})
    values (upsert_accounting_dimension_block.tenant, least(v_a, v_b), greatest(v_a, v_b))
    on conflict do nothing;
  else
    delete from ${blocks} y
    where y.${db("tenant")} = upsert_accounting_dimension_block.tenant and y.${db("valueA")} = least(v_a, v_b) and y.${db("valueB")} = greatest(v_a, v_b);
  end if;
  return jsonb_build_object('dimensionA', upsert_accounting_dimension_block.dimension_a, 'codeA', upsert_accounting_dimension_block.code_a,
    'dimensionB', upsert_accounting_dimension_block.dimension_b, 'codeB', upsert_accounting_dimension_block.code_b,
    'blocked', coalesce(upsert_accounting_dimension_block.blocked, true));
end;
$$;
${userGrant(`${fn("upsert_accounting_dimension_block")}(${idType}, text, text, text, text, boolean)`)}

create or replace function ${fn("list_accounting_dimension_blocks")}(tenant ${idType})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('dimensionA', za.${d("key")}, 'codeA', wa.${v("code")}, 'dimensionB', zb.${d("key")}, 'codeB', wb.${v("code")})
    order by za.${d("key")}, wa.${v("code")}, zb.${d("key")}, wb.${v("code")}), '[]'::jsonb)
  from ${blocks} x
  join ${values} wa on wa.${v("id")} = x.${db("valueA")}
  join ${dimensions} za on za.${d("id")} = wa.${v("dimension")}
  join ${values} wb on wb.${v("id")} = x.${db("valueB")}
  join ${dimensions} zb on zb.${d("id")} = wb.${v("dimension")}
  where x.${db("tenant")} = list_accounting_dimension_blocks.tenant
$$;
${userGrant(`${fn("list_accounting_dimension_blocks")}(${idType})`)}

-- Adds or changes an allocation rule that spreads the net debit on an account
-- over the values of a dimension. targets is an array of { code, weight }; the
-- weights of a percentage rule add up to 100. source_dimensions narrows the
-- lines that count. Needs accounting.manage.
create or replace function ${fn("upsert_accounting_allocation_rule")}(tenant ${idType}, name text, source_account_id uuid, dimension_key text, targets jsonb, source_dimensions jsonb default '{}'::jsonb, basis text default 'statistical', active boolean default true, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dimension uuid;
  v_value uuid;
  v_target record;
  v_row ${allocations}%rowtype;
  v_total numeric := 0;
begin
  ${manage("upsert_accounting_allocation_rule.tenant", "allocation rules")}
  if length(trim(coalesce(upsert_accounting_allocation_rule.name, ''))) not between 1 and 200
    or coalesce(upsert_accounting_allocation_rule.basis, 'statistical') not in (${sqlList(ALLOCATION_BASES)})
    or jsonb_typeof(upsert_accounting_allocation_rule.targets) is distinct from 'array'
    or jsonb_array_length(upsert_accounting_allocation_rule.targets) < 1
    or jsonb_typeof(coalesce(upsert_accounting_allocation_rule.source_dimensions, '{}'::jsonb)) <> 'object' then
    ${sql.invalid("ACCOUNTING_ALLOCATION", "a rule needs a name, a basis of percentage or statistical, source dimensions as an object and at least one target")}
  end if;
  if not exists (select 1 from ${accounts} y where y.${a("id")} = upsert_accounting_allocation_rule.source_account_id and y.${a("tenant")} = upsert_accounting_allocation_rule.tenant) then
    ${sql.notFound("ACCOUNTING_ACCOUNT", "the source account doesn't exist here")}
  end if;
  ${dimensionOf("upsert_accounting_allocation_rule.tenant", "upsert_accounting_allocation_rule.dimension_key", "v_dimension")}
  for v_target in select q.value from jsonb_array_elements(upsert_accounting_allocation_rule.targets) q loop
    if jsonb_typeof(v_target.value) is distinct from 'object' or coalesce(v_target.value ->> 'code', '') = ''
      or coalesce(v_target.value ->> 'weight', '') !~ '^[0-9]+(\\.[0-9]+)?$' or (v_target.value ->> 'weight')::numeric <= 0 then
      ${sql.invalid("ACCOUNTING_ALLOCATION", "every target has a code and a weight above zero")}
    end if;
    ${valueOf("v_dimension", "v_target.value ->> 'code'", "v_value")}
    v_total := v_total + (v_target.value ->> 'weight')::numeric;
  end loop;
  if coalesce(upsert_accounting_allocation_rule.basis, 'statistical') = 'percentage' and v_total <> 100 then
    ${sql.invalid("ACCOUNTING_ALLOCATION", "the weights of a percentage rule add up to 100")}
  end if;
  if upsert_accounting_allocation_rule.rule_id is null then
    insert into ${allocations} (${ar("tenant")}, ${ar("name")}, ${ar("sourceAccount")}, ${ar("sourceDimensions")}, ${ar("dimension")}, ${ar("basis")}, ${ar("active")})
    values (upsert_accounting_allocation_rule.tenant, trim(upsert_accounting_allocation_rule.name), upsert_accounting_allocation_rule.source_account_id,
      coalesce(upsert_accounting_allocation_rule.source_dimensions, '{}'::jsonb), v_dimension, coalesce(upsert_accounting_allocation_rule.basis, 'statistical'),
      coalesce(upsert_accounting_allocation_rule.active, true))
    returning * into v_row;
  else
    ${requireTouched(
      `update ${allocations} y set ${ar("name")} = trim(upsert_accounting_allocation_rule.name), ${ar("sourceAccount")} = upsert_accounting_allocation_rule.source_account_id,
      ${ar("sourceDimensions")} = coalesce(upsert_accounting_allocation_rule.source_dimensions, '{}'::jsonb), ${ar("dimension")} = v_dimension,
      ${ar("basis")} = coalesce(upsert_accounting_allocation_rule.basis, 'statistical'), ${ar("active")} = coalesce(upsert_accounting_allocation_rule.active, true), ${ar("updatedAt")} = now()
    where y.${ar("id")} = upsert_accounting_allocation_rule.rule_id and y.${ar("tenant")} = upsert_accounting_allocation_rule.tenant
    returning * into v_row;`,
      sql.notFound("ACCOUNTING_ALLOCATION", "allocation rule not found"),
      4,
    )}
    delete from ${targets} y where y.${at("rule")} = v_row.${ar("id")};
  end if;
  insert into ${targets} (${at("tenant")}, ${at("rule")}, ${at("value")}, ${at("weight")})
  select v_row.${ar("tenant")}, v_row.${ar("id")}, w.${v("id")}, (q.value ->> 'weight')::numeric
  from jsonb_array_elements(upsert_accounting_allocation_rule.targets) q
  join ${values} w on w.${v("dimension")} = v_dimension and w.${v("code")} = q.value ->> 'code';
  return ${allocationJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_accounting_allocation_rule")}(${idType}, text, uuid, text, jsonb, jsonb, text, boolean, uuid)`)}

create or replace function ${fn("list_accounting_allocation_rules")}(tenant ${idType})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${allocationJson("x")} order by x.${ar("name")}), '[]'::jsonb)
  from ${allocations} x
  where x.${ar("tenant")} = list_accounting_allocation_rules.tenant
$$;
${userGrant(`${fn("list_accounting_allocation_rules")}(${idType})`)}

create or replace function ${fn("list_accounting_allocation_runs")}(tenant ${idType}, rule_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${runJson("x")} order by x.${au("createdAt")} desc, x.${au("id")}), '[]'::jsonb)
  from ${runs} x
  where x.${au("tenant")} = list_accounting_allocation_runs.tenant
    and (list_accounting_allocation_runs.rule_id is null or x.${au("rule")} = list_accounting_allocation_runs.rule_id)
$$;
${userGrant(`${fn("list_accounting_allocation_runs")}(${idType}, uuid)`)}

-- Runs an allocation rule for one accounting period. It books one entry dated
-- on the period's last day in the general journal (or journal_id): a credit on
-- the source account for what was spread, and a debit on it per target
-- tagged with the target value, split by weight with the remainder on the last
-- target. The entry carries the source type allocation and the rule and period
-- ids, so a rule runs once per period: a second call returns the first run
-- with alreadyRun true and books nothing. A period with nothing to allocate
-- records a run with no entry. Needs accounting.post.
-- @bsb-human-only
create or replace function ${fn("run_accounting_allocation")}(rule_id uuid, period_id uuid, journal_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule ${allocations}%rowtype;
  v_period ${periods}%rowtype;
  v_run ${runs}%rowtype;
  v_journal uuid := run_accounting_allocation.journal_id;
  v_dimension ${dimensions}%rowtype;
  v_net numeric;
  v_amount bigint;
  v_total_weight numeric;
  v_lines jsonb := '[]'::jsonb;
  v_left bigint;
  v_part bigint;
  v_target record;
  v_count integer;
  v_index integer := 0;
  v_entry jsonb;
  v_debit boolean;
begin
  ${loadRecord(`select * into v_rule from ${allocations} y where y.${ar("id")} = run_accounting_allocation.rule_id for update;`, sql.notFound("ACCOUNTING_ALLOCATION", "allocation rule not found"), sql.hidden(`v_rule.${ar("tenant")}`, sql.notFound("ACCOUNTING_ALLOCATION", "allocation rule not found"), "ACCOUNTING_ALLOCATION", sql.post, "not allowed to run allocations"))}
  ${loadRecordUnguarded(`select * into v_period from ${periods} y where y.${p("id")} = run_accounting_allocation.period_id and y.${p("tenant")} = v_rule.${ar("tenant")};`, sql.notFound("ACCOUNTING_PERIOD", "period not found"), "parent record")}
  select * into v_run from ${runs} y where y.${au("rule")} = v_rule.${ar("id")} and y.${au("period")} = v_period.${p("id")};
  if found then
    return ${runJson("v_run")} || jsonb_build_object('alreadyRun', true);
  end if;
  if not v_rule.${ar("active")} then
    ${sql.invalid("ACCOUNTING_ALLOCATION", "the allocation rule is not active")}
  end if;
  select * into v_dimension from ${dimensions} y where y.${d("id")} = v_rule.${ar("dimension")};
  select coalesce(sum(y.${l("debit")} - y.${l("credit")}), 0) into v_net
  from ${lines} y join ${entries} z on z.${e("id")} = y.${l("entry")}
  where y.${l("account")} = v_rule.${ar("sourceAccount")} and z.${e("tenant")} = v_rule.${ar("tenant")}
    and z.${e("status")} in ('posted', 'reversed') and z.${e("sourceType")} is distinct from 'fiscal_year'
    and z.${e("entryDate")} between v_period.${p("startsOn")} and v_period.${p("endsOn")}
    and y.${l("dimensions")} @> v_rule.${ar("sourceDimensions")} and not y.${l("dimensions")} ? v_dimension.${d("key")};
  v_amount := abs(v_net)::bigint;
  if v_amount = 0 then
    insert into ${runs} (${au("tenant")}, ${au("rule")}, ${au("period")}, ${au("amount")}, ${au("createdBy")})
    values (v_rule.${ar("tenant")}, v_rule.${ar("id")}, v_period.${p("id")}, 0, auth.uid())
    returning * into v_run;
    return ${runJson("v_run")} || jsonb_build_object('alreadyRun', false);
  end if;
  if v_journal is null then
    select y.${ctx.col("journals", "id")} into v_journal from ${ctx.table("journals")} y
    where y.${ctx.col("journals", "tenant")} = v_rule.${ar("tenant")} and y.${ctx.col("journals", "type")} = 'general'
    order by y.${ctx.col("journals", "code")} limit 1;
  end if;
  if v_journal is null then
    ${misconfigured("ACCOUNTING_JOURNAL_NOT_FOUND", "the books have no general journal to post the allocation in")}
  end if;
  select sum(t.${at("weight")}), count(*) into v_total_weight, v_count from ${targets} t where t.${at("rule")} = v_rule.${ar("id")};
  v_debit := v_net > 0;
  -- The spread cost leaves the source lines as they were tagged...
  v_lines := jsonb_build_array(jsonb_build_object('accountId', v_rule.${ar("sourceAccount")},
    case when v_debit then 'credit' else 'debit' end, v_amount::text, 'dimensions', v_rule.${ar("sourceDimensions")}));
  v_left := v_amount;
  -- ...and lands on the targets by weight.
  for v_target in
    select t.${at("weight")} as weight, w.${v("code")} as code from ${targets} t join ${values} w on w.${v("id")} = t.${at("value")}
    where t.${at("rule")} = v_rule.${ar("id")} order by w.${v("code")}
  loop
    v_index := v_index + 1;
    v_part := case when v_index = v_count then v_left else floor(v_amount * v_target.weight / v_total_weight)::bigint end;
    v_left := v_left - v_part;
    if v_part > 0 then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object('accountId', v_rule.${ar("sourceAccount")},
        case when v_debit then 'debit' else 'credit' end, v_part::text,
        'dimensions', v_rule.${ar("sourceDimensions")} || jsonb_build_object(v_dimension.${d("key")}, v_target.code),
        'description', ${sqlString("allocation: ")} || v_rule.${ar("name")}));
    end if;
  end loop;
  v_entry := ${fn("upsert_accounting_entry")}(v_journal, v_period.${p("endsOn")}, v_lines, 'Allocation ' || v_rule.${ar("name")}, null,
    'allocation', v_rule.${ar("id")}::text || ':' || v_period.${p("id")}::text);
  v_entry := ${fn("post_accounting_entry")}((v_entry ->> 'id')::uuid);
  insert into ${runs} (${au("tenant")}, ${au("rule")}, ${au("period")}, ${au("entry")}, ${au("amount")}, ${au("createdBy")})
  values (v_rule.${ar("tenant")}, v_rule.${ar("id")}, v_period.${p("id")}, (v_entry ->> 'id')::uuid, v_amount, auth.uid())
  returning * into v_run;
  return ${runJson("v_run")} || jsonb_build_object('alreadyRun', false);
end;
$$;
${userGrant(`${fn("run_accounting_allocation")}(uuid, uuid, uuid)`)}
`;
}
