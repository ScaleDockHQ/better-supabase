import type { BlockSqlContext, BlockSqlNames } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded, whenUntouched } from "../record-guard.ts";
import { userGrant } from "../shared.ts";
import { accountingSql, sqlList } from "./accounting-shared.ts";
import { appUniqueIndex, lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

const tenantTable = { tenant: "tenant", export: true } as const;

/** The consolidation tables, merged into the accounting names. */
export const CONSOLIDATION_TABLES: NonNullable<BlockSqlNames["tables"]> = {
  consolidationSettings: {
    name: "accounting_consolidation_settings",
    app: {},
    optionalTable: true,
    lifecycle: tenantTable,
    columns: {
      tenant: "tenant_id",
      presentationCurrency: "presentation_currency",
      translationAccount: "translation_account_id",
      rateTypes: "rate_types",
      createdAt: "created_at",
      updatedAt: "updated_at",
    },
  },
  entities: {
    name: "accounting_entities",
    app: {},
    optionalTable: true,
    lifecycle: tenantTable,
    columns: {
      id: "id",
      tenant: "tenant_id",
      code: "code",
      name: "name",
      currency: "currency",
      legalEntity: "legal_entity_id",
      createdAt: "created_at",
    },
  },
  interentityAccounts: {
    name: "accounting_interentity_accounts",
    app: {},
    optionalTable: true,
    lifecycle: tenantTable,
    columns: {
      id: "id",
      tenant: "tenant_id",
      entity: "entity_code",
      counterparty: "counterparty_code",
      dueFromAccount: "due_from_account_id",
      dueToAccount: "due_to_account_id",
      updatedAt: "updated_at",
    },
  },
  interentityLinks: {
    name: "accounting_interentity_links",
    app: {},
    optionalTable: true,
    lifecycle: tenantTable,
    columns: {
      id: "id",
      tenant: "tenant_id",
      fromEntity: "from_entity",
      toEntity: "to_entity",
      fromEntry: "from_entry_id",
      toEntry: "to_entry_id",
      amount: "amount",
      currency: "currency",
      createdBy: "created_by",
      createdAt: "created_at",
    },
  },
  consolidationRates: {
    name: "accounting_consolidation_rates",
    app: {},
    optionalTable: true,
    lifecycle: tenantTable,
    columns: {
      tenant: "tenant_id",
      base: "base",
      quote: "quote",
      asOf: "as_of",
      rateType: "rate_type",
      rate: "rate",
      createdAt: "created_at",
    },
  },
  consolidationGroups: {
    name: "accounting_consolidation_groups",
    app: {},
    optionalTable: true,
    lifecycle: tenantTable,
    columns: {
      id: "id",
      tenant: "tenant_id",
      code: "code",
      name: "name",
      createdAt: "created_at",
    },
  },
  consolidationMembers: {
    name: "accounting_consolidation_members",
    app: {},
    optionalTable: true,
    lifecycle: tenantTable,
    columns: { tenant: "tenant_id", group: "group_id", entity: "entity_code" },
  },
};

/** The rate types a consolidation rate is stored under. */
const CONSOLIDATION_RATE_TYPES = ["average", "closing", "historical"] as const;

/**
 * The rate type each account type translates at unless the settings say
 * otherwise.
 */
const DEFAULT_RATE_TYPES = {
  asset: "closing",
  liability: "closing",
  equity: "historical",
  income: "average",
  expense: "average",
} as const;

const TABLES = [
  "consolidationSettings",
  "entities",
  "interentityAccounts",
  "interentityLinks",
  "consolidationRates",
  "consolidationGroups",
  "consolidationMembers",
] as const;

/** Whether the consolidation and intercompany tables are on. */
export function consolidationOn(ctx: BlockSqlContext): boolean {
  return TABLES.every((table) => ctx.hasTable(table));
}

/**
 * Entities, intercompany postings and consolidation: an `entity` and an
 * `affiliate` dimension whose values are entity codes, inter-entity accounts
 * per entity or entity pair, `post_interentity` that books both sides in one
 * transaction, consolidation rates per currency pair, date and rate type, and
 * `consolidate_accounting`, a report that translates each entity's balances,
 * removes the lines that carry an affiliate and returns the translation
 * difference. The report posts nothing.
 */
export function accountingConsolidation(ctx: BlockSqlContext): string {
  if (!consolidationOn(ctx)) {
    return "";
  }

  const settings = ctx.table("settings");
  const accounts = ctx.table("accounts");
  const entries = ctx.table("entries");
  const lines = ctx.table("lines");
  const dimensions = ctx.table("dimensions");
  const values = ctx.table("dimensionValues");
  const cs = ctx.table("consolidationSettings");
  const ents = ctx.table("entities");
  const ia = ctx.table("interentityAccounts");
  const il = ctx.table("interentityLinks");
  const cr = ctx.table("consolidationRates");
  const cg = ctx.table("consolidationGroups");
  const cm = ctx.table("consolidationMembers");
  const s = (column: string): string => ctx.col("settings", column);
  const a = (column: string): string => ctx.col("accounts", column);
  const e = (column: string): string => ctx.col("entries", column);
  const l = (column: string): string => ctx.col("lines", column);
  const d = (column: string): string => ctx.col("dimensions", column);
  const v = (column: string): string => ctx.col("dimensionValues", column);

  const k = (column: string): string =>
    ctx.col("consolidationSettings", column);

  const n = (column: string): string => ctx.col("entities", column);
  const x = (column: string): string => ctx.col("interentityAccounts", column);
  const y = (column: string): string => ctx.col("interentityLinks", column);
  const r = (column: string): string => ctx.col("consolidationRates", column);
  const g = (column: string): string => ctx.col("consolidationGroups", column);
  const m = (column: string): string => ctx.col("consolidationMembers", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const sql = accountingSql(ctx);
  const ops = moduleOperations("accounting");
  const consolidate = ctx.permission("consolidate", ops.consolidate);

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
    sql.invalid("ACCOUNTING_CONSOLIDATION", message);

  const manage = (tenant: string, what: string): string =>
    `if not ${sql.allowed(tenant, sql.manage)} then
    ${sql.forbidden("ACCOUNTING_CONSOLIDATION", `not allowed to manage ${what}`)}
  end if;`;

  const currency = (column: string): string =>
    `check (${column} ~ '^[A-Z]{3}$')`;

  const entityJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${n("id")}, 'organizationId', ${row}.${n("tenant")}, 'code', ${row}.${n("code")}, 'name', ${row}.${n("name")}, 'currency', ${row}.${n("currency")}, 'legalEntityId', ${row}.${n("legalEntity")}, 'createdAt', ${row}.${n("createdAt")})`;

  const settingsJson = (row: string): string =>
    `jsonb_build_object('organizationId', ${row}.${k("tenant")}, 'presentationCurrency', ${row}.${k("presentationCurrency")}, 'translationAccountId', ${row}.${k("translationAccount")}, 'rateTypes', ${row}.${k("rateTypes")}, 'updatedAt', ${row}.${k("updatedAt")})`;

  /** The account a pair of entities books its due-from or due-to on. */
  const pairAccount = (
    tenant: string,
    entity: string,
    counterparty: string,
    column: string,
  ): string =>
    `(select z.${x(column)} from ${ia} z where z.${x("tenant")} = ${tenant} and z.${x("entity")} = ${entity}
      and (z.${x("counterparty")} = ${counterparty} or z.${x("counterparty")} is null)
      order by (z.${x("counterparty")} is null) limit 1)`;

  const linkPayload = (row: string): string =>
    `jsonb_build_object('organizationId', ${row}.${y("tenant")}, 'id', ${row}.${y("id")}, 'fromEntity', ${row}.${y("fromEntity")}, 'toEntity', ${row}.${y("toEntity")}, 'fromEntryId', ${row}.${y("fromEntry")}, 'toEntryId', ${row}.${y("toEntry")}, 'amount', ${row}.${y("amount")}::text, 'currency', ${row}.${y("currency")})`;

  return `
-- Entities, intercompany postings and consolidation. An entity is a legal
-- entity (or any unit with its own books) kept in one organization's books
-- through two dimensions, entity and affiliate, whose values are entity codes.
create table if not exists ${cs} (
  ${k("tenant")} ${idType} primary key,
  -- The currency the consolidated report is in.
  ${k("presentationCurrency")} text not null ${currency(k("presentationCurrency"))},
  -- The equity account that takes the translation difference.
  ${k("translationAccount")} uuid references ${accounts} (${a("id")}) on delete restrict,
  -- The rate type each account type translates at.
  ${k("rateTypes")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${k("rateTypes")}) = 'object'),
  ${k("createdAt")} timestamptz not null default now(),
  ${k("updatedAt")} timestamptz not null default now()
);${appUniqueIndex(ctx, "consolidationSettings", ["tenant"])}
create index if not exists ${name("consolidationSettings", "account_idx")} on ${cs} (${k("translationAccount")}) where ${k("translationAccount")} is not null;
${readPolicy("consolidationSettings", k("tenant"))}

create table if not exists ${ents} (
  ${n("id")} uuid primary key default gen_random_uuid(),
  ${n("tenant")} ${idType} not null,
  -- The value of the entity and affiliate dimensions.
  ${n("code")} text not null check (${n("code")} ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$'),
  ${n("name")} text not null check (length(${n("name")}) between 1 and 200),
  -- The currency the entity keeps its books in.
  ${n("currency")} text not null ${currency(n("currency"))},
  -- The legal entity (legal-entities block) it stands for, when there is one.
  ${n("legalEntity")} uuid,
  ${n("createdAt")} timestamptz not null default now(),
  unique (${n("tenant")}, ${n("code")})
);${appUniqueIndex(ctx, "entities", ["tenant", "code"])}
${readPolicy("entities", n("tenant"))}

create table if not exists ${ia} (
  ${x("id")} uuid primary key default gen_random_uuid(),
  ${x("tenant")} ${idType} not null,
  ${x("entity")} text not null,
  -- Null is the default of the entity for every counterparty.
  ${x("counterparty")} text,
  -- What the entity is owed by the counterparty, and what it owes.
  ${x("dueFromAccount")} uuid not null references ${accounts} (${a("id")}) on delete restrict,
  ${x("dueToAccount")} uuid not null references ${accounts} (${a("id")}) on delete restrict,
  ${x("updatedAt")} timestamptz not null default now()
);
create unique index if not exists ${name("interentityAccounts", "key_idx")} on ${ia} (${x("tenant")}, ${x("entity")}, coalesce(${x("counterparty")}, ''));
create index if not exists ${name("interentityAccounts", "due_from_idx")} on ${ia} (${x("dueFromAccount")});
create index if not exists ${name("interentityAccounts", "due_to_idx")} on ${ia} (${x("dueToAccount")});
${readPolicy("interentityAccounts", x("tenant"))}

create table if not exists ${il} (
  ${y("id")} uuid primary key default gen_random_uuid(),
  ${y("tenant")} ${idType} not null,
  ${y("fromEntity")} text not null,
  ${y("toEntity")} text not null,
  ${y("fromEntry")} uuid not null references ${entries} (${e("id")}) on delete restrict,
  ${y("toEntry")} uuid not null references ${entries} (${e("id")}) on delete restrict,
  -- Minor units of currency, the amount the first entity charged the second.
  ${y("amount")} bigint not null check (${y("amount")} > 0),
  ${y("currency")} text not null ${currency(y("currency"))},
  ${y("createdBy")} uuid,
  ${y("createdAt")} timestamptz not null default now(),
  check (${y("fromEntity")} <> ${y("toEntity")})
);
create index if not exists ${name("interentityLinks", "tenant_idx")} on ${il} (${y("tenant")}, ${y("createdAt")} desc);
create index if not exists ${name("interentityLinks", "from_entry_idx")} on ${il} (${y("fromEntry")});
create index if not exists ${name("interentityLinks", "to_entry_idx")} on ${il} (${y("toEntry")});
${readPolicy("interentityLinks", y("tenant"))}

create table if not exists ${cr} (
  ${r("tenant")} ${idType} not null,
  ${r("base")} text not null ${currency(r("base"))},
  ${r("quote")} text not null ${currency(r("quote"))},
  -- The date the rate holds from: the period end for average and closing rates.
  ${r("asOf")} date not null,
  ${r("rateType")} text not null check (${r("rateType")} in (${sqlList(CONSOLIDATION_RATE_TYPES)})),
  -- One unit of base costs rate units of quote.
  ${r("rate")} numeric not null check (${r("rate")} > 0),
  ${r("createdAt")} timestamptz not null default now(),
  primary key (${r("tenant")}, ${r("base")}, ${r("quote")}, ${r("rateType")}, ${r("asOf")}),
  check (${r("base")} <> ${r("quote")})
);${appUniqueIndex(ctx, "consolidationRates", ["tenant", "base", "quote", "rateType", "asOf"])}
${readPolicy("consolidationRates", r("tenant"))}

create table if not exists ${cg} (
  ${g("id")} uuid primary key default gen_random_uuid(),
  ${g("tenant")} ${idType} not null,
  ${g("code")} text not null check (${g("code")} ~ '^[a-z0-9][a-z0-9_-]{0,62}$'),
  ${g("name")} text not null check (length(${g("name")}) between 1 and 200),
  ${g("createdAt")} timestamptz not null default now(),
  unique (${g("tenant")}, ${g("code")})
);${appUniqueIndex(ctx, "consolidationGroups", ["tenant", "code"])}
${readPolicy("consolidationGroups", g("tenant"))}

create table if not exists ${cm} (
  ${m("tenant")} ${idType} not null,
  ${m("group")} uuid not null references ${cg} (${g("id")}) on delete cascade,
  ${m("entity")} text not null,
  primary key (${m("group")}, ${m("entity")})
);${appUniqueIndex(ctx, "consolidationMembers", ["group", "entity"])}
create index if not exists ${name("consolidationMembers", "tenant_idx")} on ${cm} (${m("tenant")}, ${m("entity")});
${readPolicy("consolidationMembers", m("tenant"))}

-- Sets how the organization consolidates: the presentation currency, the
-- equity account that takes the translation difference and the rate type per
-- account type (average, closing or historical; default: income and expenses
-- at average, assets and liabilities at closing, equity at historical). Adds
-- the entity and affiliate dimensions. Needs accounting.manage.
create or replace function ${fn("setup_accounting_consolidation")}(tenant ${idType}, presentation_currency text, translation_account_id uuid default null, rate_types jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_currency text := upper(trim(setup_accounting_consolidation.presentation_currency));
  v_types jsonb := '${JSON.stringify(DEFAULT_RATE_TYPES)}'::jsonb || coalesce(setup_accounting_consolidation.rate_types, '{}'::jsonb);
  v_item record;
  v_row ${cs}%rowtype;
begin
  ${manage("setup_accounting_consolidation.tenant", "consolidation")}
  if not exists (select 1 from ${settings} z where z.${s("tenant")} = setup_accounting_consolidation.tenant) then
    ${sql.notFound("ACCOUNTING_SETTINGS", "accounting isn't set up for this organization")}
  end if;
  if coalesce(v_currency, '') !~ '^[A-Z]{3}$' then
    ${invalid("the presentation currency is an ISO 4217 code such as EUR")}
  end if;
  if jsonb_typeof(v_types) <> 'object' then
    ${invalid("rate types is an object of account types to average, closing or historical")}
  end if;
  for v_item in select q.key, q.value from jsonb_each(v_types) q loop
    if v_item.key not in ('asset', 'liability', 'equity', 'income', 'expense') or (v_item.value #>> '{}') not in (${sqlList(CONSOLIDATION_RATE_TYPES)}) then
      ${invalid("rate types maps asset, liability, equity, income and expense to average, closing or historical")}
    end if;
  end loop;
  if setup_accounting_consolidation.translation_account_id is not null and not exists (
    select 1 from ${accounts} z where z.${a("id")} = setup_accounting_consolidation.translation_account_id
      and z.${a("tenant")} = setup_accounting_consolidation.tenant and z.${a("type")} = 'equity'
  ) then
    ${invalid("the translation account is an equity account of this organization")}
  end if;
  insert into ${cs} (${k("tenant")}, ${k("presentationCurrency")}, ${k("translationAccount")}, ${k("rateTypes")})
  values (setup_accounting_consolidation.tenant, v_currency, setup_accounting_consolidation.translation_account_id, v_types)
  on conflict (${k("tenant")}) do update set ${k("presentationCurrency")} = excluded.${k("presentationCurrency")},
    ${k("translationAccount")} = excluded.${k("translationAccount")}, ${k("rateTypes")} = excluded.${k("rateTypes")}, ${k("updatedAt")} = now()
  returning * into v_row;
  insert into ${dimensions} (${d("tenant")}, ${d("key")}, ${d("name")})
  values (v_row.${k("tenant")}, 'entity', 'Entity'), (v_row.${k("tenant")}, 'affiliate', 'Affiliate entity')
  on conflict (${d("tenant")}, ${d("key")}) do nothing;
  return ${settingsJson("v_row")};
end;
$$;
${userGrant(`${fn("setup_accounting_consolidation")}(${idType}, text, uuid, jsonb)`)}

-- The consolidation settings, or null before setup_accounting_consolidation.
create or replace function ${fn("get_accounting_consolidation")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${cs}%rowtype;
begin
  if not ${sql.allowed("get_accounting_consolidation.tenant", sql.read)} then
    ${sql.forbidden("ACCOUNTING_CONSOLIDATION", "not allowed to read accounting")}
  end if;
  ${loadRecordUnguarded(`select * into v_row from ${cs} z where z.${k("tenant")} = get_accounting_consolidation.tenant;`, "return null;", "organization argument")}
  return ${settingsJson("v_row")};
end;
$$;
${userGrant(`${fn("get_accounting_consolidation")}(${idType})`)}

-- Adds or changes an entity and makes its code a value of the entity and
-- affiliate dimensions. The currency is the one the entity keeps its books in;
-- an entity outside the functional currency books in it. Needs
-- accounting.manage and setup_accounting_consolidation.
create or replace function ${fn("upsert_accounting_entity")}(tenant ${idType}, code text, name text, currency text, legal_entity_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${ents}%rowtype;
  v_currency text := upper(trim(upsert_accounting_entity.currency));
begin
  ${manage("upsert_accounting_entity.tenant", "entities")}
  if not exists (select 1 from ${cs} z where z.${k("tenant")} = upsert_accounting_entity.tenant) then
    ${sql.notFound("ACCOUNTING_CONSOLIDATION", "set up consolidation first")}
  end if;
  if coalesce(upsert_accounting_entity.code, '') !~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$' or length(coalesce(trim(upsert_accounting_entity.name), '')) not between 1 and 200
    or coalesce(v_currency, '') !~ '^[A-Z]{3}$' then
    ${invalid("an entity needs a code, a name and an ISO 4217 currency")}
  end if;
  insert into ${ents} (${n("tenant")}, ${n("code")}, ${n("name")}, ${n("currency")}, ${n("legalEntity")})
  values (upsert_accounting_entity.tenant, upsert_accounting_entity.code, trim(upsert_accounting_entity.name), v_currency, upsert_accounting_entity.legal_entity_id)
  on conflict (${n("tenant")}, ${n("code")}) do update set ${n("name")} = excluded.${n("name")}, ${n("currency")} = excluded.${n("currency")}, ${n("legalEntity")} = excluded.${n("legalEntity")}
  returning * into v_row;
  insert into ${values} (${v("tenant")}, ${v("dimension")}, ${v("code")}, ${v("name")})
  select v_row.${n("tenant")}, z.${d("id")}, v_row.${n("code")}, v_row.${n("name")}
  from ${dimensions} z where z.${d("tenant")} = v_row.${n("tenant")} and z.${d("key")} in ('entity', 'affiliate')
  on conflict (${v("dimension")}, ${v("code")}) do update set ${v("name")} = excluded.${v("name")}, ${v("archivedAt")} = null;
  return ${entityJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_accounting_entity")}(${idType}, text, text, text, uuid)`)}

create or replace function ${fn("list_accounting_entities")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${sql.allowed("list_accounting_entities.tenant", sql.read)} then
    ${sql.forbidden("ACCOUNTING_CONSOLIDATION", "not allowed to read accounting")}
  end if;
  return (select coalesce(jsonb_agg(${entityJson("z")} order by z.${n("code")}), '[]'::jsonb)
    from ${ents} z where z.${n("tenant")} = list_accounting_entities.tenant);
end;
$$;
${userGrant(`${fn("list_accounting_entities")}(${idType})`)}

-- Sets the accounts an entity books what it is owed by (due from) and what it
-- owes (due to) another entity on. counterparty null is the entity's default
-- for every counterparty; a row for a pair wins. Needs accounting.manage.
create or replace function ${fn("set_accounting_interentity_accounts")}(tenant ${idType}, entity text, counterparty text, due_from_account_id uuid, due_to_account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${ia}%rowtype;
begin
  ${manage("set_accounting_interentity_accounts.tenant", "inter-entity accounts")}
  if not exists (select 1 from ${ents} z where z.${n("tenant")} = set_accounting_interentity_accounts.tenant and z.${n("code")} = set_accounting_interentity_accounts.entity)
    or (set_accounting_interentity_accounts.counterparty is not null and not exists (
      select 1 from ${ents} z where z.${n("tenant")} = set_accounting_interentity_accounts.tenant and z.${n("code")} = set_accounting_interentity_accounts.counterparty)) then
    ${sql.notFound("ACCOUNTING_ENTITY", "entity not found")}
  end if;
  if (select count(*) from ${accounts} z where z.${a("tenant")} = set_accounting_interentity_accounts.tenant
    and z.${a("id")} in (set_accounting_interentity_accounts.due_from_account_id, set_accounting_interentity_accounts.due_to_account_id)
    and z.${a("archivedAt")} is null) <> (case when set_accounting_interentity_accounts.due_from_account_id = set_accounting_interentity_accounts.due_to_account_id then 1 else 2 end) then
    ${sql.notFound("ACCOUNTING_ACCOUNT", "an inter-entity account doesn't exist here or is archived")}
  end if;
  ${whenUntouched(
    `update ${ia} z set ${x("dueFromAccount")} = set_accounting_interentity_accounts.due_from_account_id,
    ${x("dueToAccount")} = set_accounting_interentity_accounts.due_to_account_id, ${x("updatedAt")} = now()
  where z.${x("tenant")} = set_accounting_interentity_accounts.tenant and z.${x("entity")} = set_accounting_interentity_accounts.entity
    and z.${x("counterparty")} is not distinct from set_accounting_interentity_accounts.counterparty
  returning * into v_row;`,
    `insert into ${ia} (${x("tenant")}, ${x("entity")}, ${x("counterparty")}, ${x("dueFromAccount")}, ${x("dueToAccount")})
    values (set_accounting_interentity_accounts.tenant, set_accounting_interentity_accounts.entity, set_accounting_interentity_accounts.counterparty,
      set_accounting_interentity_accounts.due_from_account_id, set_accounting_interentity_accounts.due_to_account_id)
    returning * into v_row;`,
  )}
  return jsonb_build_object('organizationId', v_row.${x("tenant")}, 'entity', v_row.${x("entity")}, 'counterparty', v_row.${x("counterparty")},
    'dueFromAccountId', v_row.${x("dueFromAccount")}, 'dueToAccountId', v_row.${x("dueToAccount")});
end;
$$;
${userGrant(`${fn("set_accounting_interentity_accounts")}(${idType}, text, text, uuid, uuid)`)}

create or replace function ${fn("list_accounting_interentity_accounts")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${sql.allowed("list_accounting_interentity_accounts.tenant", sql.read)} then
    ${sql.forbidden("ACCOUNTING_CONSOLIDATION", "not allowed to read accounting")}
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('organizationId', z.${x("tenant")}, 'entity', z.${x("entity")}, 'counterparty', z.${x("counterparty")},
      'dueFromAccountId', z.${x("dueFromAccount")}, 'dueToAccountId', z.${x("dueToAccount")}) order by z.${x("entity")}, z.${x("counterparty")} nulls first), '[]'::jsonb)
    from ${ia} z where z.${x("tenant")} = list_accounting_interentity_accounts.tenant);
end;
$$;
${userGrant(`${fn("list_accounting_interentity_accounts")}(${idType})`)}

-- Books an intercompany charge in one transaction: an entry for from_entity
-- (debit its due-from account for to_entity, credit from_account, such as
-- intercompany revenue) and the mirror entry for to_entity (debit to_account,
-- such as intercompany expense, credit its due-to account for from_entity).
-- Every line carries the entity and affiliate dimensions, both entries post,
-- and a link row ties them together. The amount is in minor units of
-- currency, which an entity outside the functional currency must use. Needs
-- accounting.post and accounting.write.
-- @bsb-human-only
create or replace function ${fn("post_interentity")}(tenant ${idType}, journal_id uuid, entry_date date, from_entity text, to_entity text, amount bigint, currency text, from_account_id uuid, to_account_id uuid, memo text default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_from ${ents}%rowtype;
  v_to ${ents}%rowtype;
  v_functional text;
  v_currency text := upper(trim(post_interentity.currency));
  v_link uuid := gen_random_uuid();
  v_due_from uuid;
  v_due_to uuid;
  v_first ${entries}%rowtype;
  v_second ${entries}%rowtype;
  v_row ${il}%rowtype;
  v_signed bigint;
begin
  if not ${sql.allowed("post_interentity.tenant", sql.post)} then
    ${sql.forbidden("ACCOUNTING_INTERENTITY", "not allowed to post accounting entries")}
  end if;
  select z.${s("functionalCurrency")} into v_functional from ${settings} z where z.${s("tenant")} = post_interentity.tenant;
  if v_functional is null then
    ${sql.notFound("ACCOUNTING_SETTINGS", "accounting isn't set up for this organization")}
  end if;
  select * into v_from from ${ents} z where z.${n("tenant")} = post_interentity.tenant and z.${n("code")} = post_interentity.from_entity;
  select * into v_to from ${ents} z where z.${n("tenant")} = post_interentity.tenant and z.${n("code")} = post_interentity.to_entity;
  if v_from.${n("id")} is null or v_to.${n("id")} is null then
    ${sql.notFound("ACCOUNTING_ENTITY", "entity not found")}
  end if;
  if v_from.${n("id")} = v_to.${n("id")} or post_interentity.amount is null or post_interentity.amount <= 0 or coalesce(v_currency, '') !~ '^[A-Z]{3}$' then
    ${sql.invalid("ACCOUNTING_INTERENTITY", "an intercompany charge is between two entities, with an amount above zero and an ISO 4217 currency")}
  end if;
  if (v_from.${n("currency")} <> v_functional and v_from.${n("currency")} <> v_currency) or (v_to.${n("currency")} <> v_functional and v_to.${n("currency")} <> v_currency) then
    ${sql.invalid("ACCOUNTING_INTERENTITY", "an entity outside the functional currency books in its own currency")}
  end if;
  v_due_from := ${pairAccount("post_interentity.tenant", "post_interentity.from_entity", "post_interentity.to_entity", "dueFromAccount")};
  v_due_to := ${pairAccount("post_interentity.tenant", "post_interentity.to_entity", "post_interentity.from_entity", "dueToAccount")};
  if v_due_from is null or v_due_to is null then
    ${sql.notFound("ACCOUNTING_INTERENTITY", "set the inter-entity accounts of both entities first")}
  end if;
  v_signed := case when v_currency = v_functional then 0 else post_interentity.amount end;
  v_first := ${fn("accounting_interentity_entry")}(post_interentity.tenant, post_interentity.journal_id, post_interentity.entry_date, v_link, v_from.${n("code")}, v_to.${n("code")},
    v_due_from, post_interentity.from_account_id, true, post_interentity.amount, v_currency, post_interentity.memo, post_interentity.reference);
  v_second := ${fn("accounting_interentity_entry")}(post_interentity.tenant, post_interentity.journal_id, post_interentity.entry_date, v_link, v_to.${n("code")}, v_from.${n("code")},
    post_interentity.to_account_id, v_due_to, false, post_interentity.amount, v_currency, post_interentity.memo, post_interentity.reference);
  insert into ${il} (${y("id")}, ${y("tenant")}, ${y("fromEntity")}, ${y("toEntity")}, ${y("fromEntry")}, ${y("toEntry")}, ${y("amount")}, ${y("currency")}, ${y("createdBy")})
  values (v_link, post_interentity.tenant, v_from.${n("code")}, v_to.${n("code")}, v_first.${e("id")}, v_second.${e("id")}, post_interentity.amount, v_currency, auth.uid())
  returning * into v_row;
  ${ctx.record({
    type: "accounting_interentity.posted",
    payload: linkPayload("v_row"),
    subject: `'accounting-interentities/' || v_row.${y("id")}::text`,
    tenant: `v_row.${y("tenant")}`,
    audit: {
      category: "data",
      targetType: "accounting_interentity",
      recordId: `v_row.${y("id")}::text`,
      targetLabel: `v_row.${y("fromEntity")} || ' to ' || v_row.${y("toEntity")}`,
      summary: "'posted an intercompany charge'",
    },
  })}
  return jsonb_build_object('linkId', v_row.${y("id")}, 'fromEntryId', v_first.${e("id")}, 'toEntryId', v_second.${e("id")},
    'fromEntity', v_row.${y("fromEntity")}, 'toEntity', v_row.${y("toEntity")}, 'amount', v_row.${y("amount")}::text, 'currency', v_row.${y("currency")});
end;
$$;
${userGrant(`${fn("post_interentity")}(${idType}, uuid, date, text, text, bigint, text, uuid, uuid, text, text)`)}

-- One side of an intercompany charge: a draft entry for entity, with the
-- counterparty as affiliate, posted at once. The debit side comes first when
-- debit_first. Called by post_interentity.
create or replace function ${fn("accounting_interentity_entry")}(tenant ${idType}, journal_id uuid, entry_date date, link_id uuid, entity text, affiliate text, debit_account_id uuid, credit_account_id uuid, due_first boolean, amount bigint, currency text, memo text, reference text)
returns ${entries}
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_functional text;
  v_dims jsonb := jsonb_build_object('entity', accounting_interentity_entry.entity, 'affiliate', accounting_interentity_entry.affiliate);
  v_lines jsonb;
  v_draft jsonb;
  v_row ${entries}%rowtype;
begin
  select z.${s("functionalCurrency")} into v_functional from ${settings} z where z.${s("tenant")} = accounting_interentity_entry.tenant;
  v_lines := jsonb_build_array(
    jsonb_build_object('accountId', accounting_interentity_entry.debit_account_id, 'currency', accounting_interentity_entry.currency,
      'amountCurrency', accounting_interentity_entry.amount, 'dimensions', v_dims,
      'description', accounting_interentity_entry.memo)
      || case when accounting_interentity_entry.currency = v_functional then jsonb_build_object('debit', accounting_interentity_entry.amount) else '{}'::jsonb end,
    jsonb_build_object('accountId', accounting_interentity_entry.credit_account_id, 'currency', accounting_interentity_entry.currency,
      'amountCurrency', -accounting_interentity_entry.amount, 'dimensions', v_dims,
      'description', accounting_interentity_entry.memo)
      || case when accounting_interentity_entry.currency = v_functional then jsonb_build_object('credit', accounting_interentity_entry.amount) else '{}'::jsonb end);
  v_draft := ${fn("upsert_accounting_entry")}(accounting_interentity_entry.journal_id, accounting_interentity_entry.entry_date, v_lines,
    accounting_interentity_entry.memo, accounting_interentity_entry.reference, 'interentity',
    accounting_interentity_entry.link_id::text || ':' || accounting_interentity_entry.entity);
  v_row := ${fn("accounting_post")}((v_draft ->> 'id')::uuid);
  return v_row;
end;
$$;
revoke execute on function ${fn("accounting_interentity_entry")}(${idType}, uuid, date, uuid, text, text, uuid, uuid, boolean, bigint, text, text, text) from public, anon, authenticated;

-- The intercompany charges, newest first; entity narrows to those it sent or
-- received.
create or replace function ${fn("list_accounting_interentity_links")}(tenant ${idType}, entity text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${sql.allowed("list_accounting_interentity_links.tenant", sql.read)} then
    ${sql.forbidden("ACCOUNTING_CONSOLIDATION", "not allowed to read accounting")}
  end if;
  return (select coalesce(jsonb_agg(${linkPayload("z")} || jsonb_build_object('createdAt', z.${y("createdAt")}) order by z.${y("createdAt")} desc, z.${y("id")}), '[]'::jsonb)
    from ${il} z where z.${y("tenant")} = list_accounting_interentity_links.tenant
      and (list_accounting_interentity_links.entity is null or list_accounting_interentity_links.entity in (z.${y("fromEntity")}, z.${y("toEntity")})));
end;
$$;
${userGrant(`${fn("list_accounting_interentity_links")}(${idType}, text)`)}

-- Stores a consolidation rate: one unit of base costs rate units of quote on
-- the date, as an average, closing or historical rate. A rate stored again for
-- the same pair, type and date is replaced. Needs accounting.manage.
create or replace function ${fn("set_accounting_consolidation_rate")}(tenant ${idType}, base text, quote text, as_of date, rate_type text, rate numeric)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_base text := upper(trim(set_accounting_consolidation_rate.base));
  v_quote text := upper(trim(set_accounting_consolidation_rate.quote));
begin
  ${manage("set_accounting_consolidation_rate.tenant", "consolidation rates")}
  if coalesce(v_base, '') !~ '^[A-Z]{3}$' or coalesce(v_quote, '') !~ '^[A-Z]{3}$' or v_base = v_quote
    or set_accounting_consolidation_rate.as_of is null or set_accounting_consolidation_rate.rate is null or set_accounting_consolidation_rate.rate <= 0
    or coalesce(set_accounting_consolidation_rate.rate_type, '') not in (${sqlList(CONSOLIDATION_RATE_TYPES)}) then
    ${invalid("a rate needs two different ISO 4217 codes, a date, an average, closing or historical type and a positive rate")}
  end if;
  insert into ${cr} (${r("tenant")}, ${r("base")}, ${r("quote")}, ${r("asOf")}, ${r("rateType")}, ${r("rate")})
  values (set_accounting_consolidation_rate.tenant, v_base, v_quote, set_accounting_consolidation_rate.as_of, set_accounting_consolidation_rate.rate_type, set_accounting_consolidation_rate.rate)
  on conflict (${r("tenant")}, ${r("base")}, ${r("quote")}, ${r("rateType")}, ${r("asOf")}) do update set ${r("rate")} = excluded.${r("rate")};
  return jsonb_build_object('organizationId', set_accounting_consolidation_rate.tenant, 'base', v_base, 'quote', v_quote,
    'asOf', set_accounting_consolidation_rate.as_of, 'rateType', set_accounting_consolidation_rate.rate_type, 'rate', set_accounting_consolidation_rate.rate::text);
end;
$$;
${userGrant(`${fn("set_accounting_consolidation_rate")}(${idType}, text, text, date, text, numeric)`)}

create or replace function ${fn("list_accounting_consolidation_rates")}(tenant ${idType}, since date default null, until date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${sql.allowed("list_accounting_consolidation_rates.tenant", sql.read)} then
    ${sql.forbidden("ACCOUNTING_CONSOLIDATION", "not allowed to read accounting")}
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('organizationId', z.${r("tenant")}, 'base', z.${r("base")}, 'quote', z.${r("quote")},
      'asOf', z.${r("asOf")}, 'rateType', z.${r("rateType")}, 'rate', z.${r("rate")}::text)
      order by z.${r("asOf")} desc, z.${r("base")}, z.${r("quote")}, z.${r("rateType")}), '[]'::jsonb)
    from ${cr} z where z.${r("tenant")} = list_accounting_consolidation_rates.tenant
      and (list_accounting_consolidation_rates.since is null or z.${r("asOf")} >= list_accounting_consolidation_rates.since)
      and (list_accounting_consolidation_rates.until is null or z.${r("asOf")} <= list_accounting_consolidation_rates.until));
end;
$$;
${userGrant(`${fn("list_accounting_consolidation_rates")}(${idType}, date, date)`)}

-- Saves a consolidation group: the entities whose books consolidate together,
-- as an array of entity codes that replaces the members. Needs accounting.manage.
create or replace function ${fn("upsert_accounting_consolidation_group")}(tenant ${idType}, code text, name text, members jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${cg}%rowtype;
  v_member text;
begin
  ${manage("upsert_accounting_consolidation_group.tenant", "consolidation groups")}
  if coalesce(upsert_accounting_consolidation_group.code, '') !~ '^[a-z0-9][a-z0-9_-]{0,62}$' or length(coalesce(trim(upsert_accounting_consolidation_group.name), '')) not between 1 and 200
    or jsonb_typeof(upsert_accounting_consolidation_group.members) is distinct from 'array' then
    ${invalid("a group needs a lower-case code, a name and an array of entity codes")}
  end if;
  for v_member in select q.value #>> '{}' from jsonb_array_elements(upsert_accounting_consolidation_group.members) q loop
    if not exists (select 1 from ${ents} z where z.${n("tenant")} = upsert_accounting_consolidation_group.tenant and z.${n("code")} = v_member) then
      ${sql.notFound("ACCOUNTING_ENTITY", "a member isn't an entity of this organization")}
    end if;
  end loop;
  insert into ${cg} (${g("tenant")}, ${g("code")}, ${g("name")})
  values (upsert_accounting_consolidation_group.tenant, upsert_accounting_consolidation_group.code, trim(upsert_accounting_consolidation_group.name))
  on conflict (${g("tenant")}, ${g("code")}) do update set ${g("name")} = excluded.${g("name")}
  returning * into v_row;
  delete from ${cm} z where z.${m("group")} = v_row.${g("id")};
  insert into ${cm} (${m("tenant")}, ${m("group")}, ${m("entity")})
  select v_row.${g("tenant")}, v_row.${g("id")}, q.value #>> '{}' from jsonb_array_elements(upsert_accounting_consolidation_group.members) q
  on conflict do nothing;
  return jsonb_build_object('id', v_row.${g("id")}, 'organizationId', v_row.${g("tenant")}, 'code', v_row.${g("code")}, 'name', v_row.${g("name")},
    'members', (select coalesce(jsonb_agg(z.${m("entity")} order by z.${m("entity")}), '[]'::jsonb) from ${cm} z where z.${m("group")} = v_row.${g("id")}));
end;
$$;
${userGrant(`${fn("upsert_accounting_consolidation_group")}(${idType}, text, text, jsonb)`)}

create or replace function ${fn("list_accounting_consolidation_groups")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${sql.allowed("list_accounting_consolidation_groups.tenant", sql.read)} then
    ${sql.forbidden("ACCOUNTING_CONSOLIDATION", "not allowed to read accounting")}
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', z.${g("id")}, 'organizationId', z.${g("tenant")}, 'code', z.${g("code")}, 'name', z.${g("name")},
      'members', (select coalesce(jsonb_agg(q.${m("entity")} order by q.${m("entity")}), '[]'::jsonb) from ${cm} q where q.${m("group")} = z.${g("id")})) order by z.${g("code")}), '[]'::jsonb)
    from ${cg} z where z.${g("tenant")} = list_accounting_consolidation_groups.tenant);
end;
$$;
${userGrant(`${fn("list_accounting_consolidation_groups")}(${idType})`)}

-- The consolidated report of a group (every entity when group_code is null)
-- for the period since through until, with the balance sheet accounts as of
-- until. Each entity's balances are taken in its own currency (the functional
-- amounts for an entity in the functional currency, the line amounts in the
-- entity's currency otherwise) and translated to the presentation currency at
-- the average, closing or historical rate of the account's type, the latest
-- rate of that type on or before until. The lines that carry an affiliate
-- dimension are intercompany and are removed. The translation difference is
-- the amount that restates each entity's balanced books at those rates: the
-- difference between the average and the closing rate on what an entity
-- earned. It posts nothing. Needs accounting.consolidate.
create or replace function ${fn("consolidate_accounting")}(tenant ${idType}, group_code text default null, since date default null, until date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_settings ${cs}%rowtype;
  v_functional text;
  v_until date := coalesce(consolidate_accounting.until, current_date);
  v_group uuid;
  v_result jsonb;
  v_missing jsonb;
begin
  if not ${sql.allowed("consolidate_accounting.tenant", consolidate)} then
    ${sql.forbidden("ACCOUNTING_CONSOLIDATION", "not allowed to consolidate accounting")}
  end if;
  select * into v_settings from ${cs} z where z.${k("tenant")} = consolidate_accounting.tenant;
  select z.${s("functionalCurrency")} into v_functional from ${settings} z where z.${s("tenant")} = consolidate_accounting.tenant;
  if v_settings.${k("tenant")} is null or v_functional is null then
    ${sql.notFound("ACCOUNTING_CONSOLIDATION", "set up consolidation first")}
  end if;
  if consolidate_accounting.group_code is not null then
    select z.${g("id")} into v_group from ${cg} z where z.${g("tenant")} = consolidate_accounting.tenant and z.${g("code")} = consolidate_accounting.group_code;
    if v_group is null then
      ${sql.notFound("ACCOUNTING_CONSOLIDATION", "consolidation group not found")}
    end if;
  end if;
  with scope as (
    select en.${n("code")} as entity, en.${n("currency")} as ecur
    from ${ents} en
    where en.${n("tenant")} = consolidate_accounting.tenant
      and (v_group is null or exists (select 1 from ${cm} mm where mm.${m("group")} = v_group and mm.${m("entity")} = en.${n("code")}))
  ),
  raw as (
    select sc.entity, sc.ecur, ln.${l("account")} as account_id, nullif(ln.${l("dimensions")} ->> 'affiliate', '') as affiliate,
      ac.${a("type")} as type, ac.${a("code")} as code, ac.${a("name")} as name,
      case when sc.ecur = v_functional then ln.${l("debit")} - ln.${l("credit")}
        when ln.${l("currency")} = sc.ecur then ln.${l("amountCurrency")} else null end as local_amount
    from ${lines} ln
    join ${entries} en2 on en2.${e("id")} = ln.${l("entry")}
    join ${accounts} ac on ac.${a("id")} = ln.${l("account")}
    join scope sc on sc.entity = ln.${l("dimensions")} ->> 'entity'
    where ln.${l("tenant")} = consolidate_accounting.tenant and en2.${e("status")} in ('posted', 'reversed')
      and en2.${e("entryDate")} <= v_until
      and (ac.${a("type")} not in ('income', 'expense') or consolidate_accounting.since is null or en2.${e("entryDate")} >= consolidate_accounting.since)
  ),
  agg as (
    select r.entity, r.ecur, r.account_id, r.affiliate, r.type, r.code, r.name, sum(r.local_amount)::bigint as local
    from raw r where r.local_amount is not null
    group by r.entity, r.ecur, r.account_id, r.affiliate, r.type, r.code, r.name
  ),
  priced as (
    select q.*, v_settings.${k("rateTypes")} ->> q.type as rate_type,
      case when q.ecur = v_settings.${k("presentationCurrency")} then 1::numeric else (
        select z.${r("rate")} from ${cr} z
        where z.${r("tenant")} = consolidate_accounting.tenant and z.${r("base")} = q.ecur and z.${r("quote")} = v_settings.${k("presentationCurrency")}
          and z.${r("rateType")} = v_settings.${k("rateTypes")} ->> q.type and z.${r("asOf")} <= v_until
        order by z.${r("asOf")} desc limit 1) end as rate
    from agg q
  ),
  translated as (
    select p.*, case when p.rate is null then null else round(p.local * p.rate)::bigint end as translated
    from priced p
  ),
  totals as (
    select coalesce(sum(t.translated), 0) as everything,
      coalesce(sum(t.translated) filter (where t.affiliate is not null), 0) as intercompany,
      coalesce(sum(t.translated) filter (where t.affiliate is null), 0) as remaining
    from translated t
  )
  select jsonb_build_object(
    'groupCode', consolidate_accounting.group_code,
    'presentationCurrency', v_settings.${k("presentationCurrency")},
    'since', consolidate_accounting.since,
    'until', v_until,
    'missingRates', coalesce((select jsonb_agg(distinct jsonb_build_object('base', t.ecur, 'quote', v_settings.${k("presentationCurrency")}, 'rateType', t.rate_type)) from translated t where t.rate is null), '[]'::jsonb),
    'skippedLines', (select count(*) from raw where local_amount is null),
    'lines', coalesce((select jsonb_agg(jsonb_build_object('entity', t.entity, 'currency', t.ecur, 'accountId', t.account_id, 'code', t.code, 'name', t.name,
        'type', t.type, 'affiliate', t.affiliate, 'rateType', t.rate_type, 'rate', t.rate::text, 'local', t.local::text, 'translated', t.translated::text)
        order by t.entity, t.code, t.affiliate nulls first) from translated t where t.rate is not null), '[]'::jsonb),
    'eliminated', coalesce((select jsonb_agg(jsonb_build_object('entity', t.entity, 'affiliate', t.affiliate, 'accountId', t.account_id, 'code', t.code, 'name', t.name,
        'type', t.type, 'translated', t.translated::text) order by t.code, t.entity, t.affiliate) from translated t where t.rate is not null and t.affiliate is not null), '[]'::jsonb),
    'pairs', coalesce((select jsonb_agg(jsonb_build_object('entities', jsonb_build_array(p.a, p.b), 'residual', p.net::text) order by p.a, p.b)
      from (select least(t.entity, t.affiliate) as a, greatest(t.entity, t.affiliate) as b, sum(t.translated) as net
        from translated t where t.rate is not null and t.affiliate is not null group by 1, 2) p), '[]'::jsonb),
    'consolidated', coalesce((select jsonb_agg(jsonb_build_object('accountId', c.account_id, 'code', c.code, 'name', c.name, 'type', c.type, 'amount', c.amount::text) order by c.code)
      from (select t.account_id, t.code, t.name, t.type, sum(t.translated) as amount from translated t
        where t.rate is not null and t.affiliate is null group by t.account_id, t.code, t.name, t.type having sum(t.translated) <> 0) c), '[]'::jsonb),
    'translationDifference', jsonb_build_object(
      'accountId', v_settings.${k("translationAccount")},
      'amount', (-(select everything from totals))::text,
      'entities', coalesce((select jsonb_agg(jsonb_build_object('entity', e2.entity, 'amount', (-e2.sum)::text) order by e2.entity)
        from (select t.entity, sum(t.translated) as sum from translated t where t.rate is not null group by t.entity having sum(t.translated) <> 0) e2), '[]'::jsonb)),
    'eliminationResidual', (select intercompany from totals)::text,
    'translationAccountAmount', (-(select remaining from totals))::text
  ) into v_result;
  v_missing := v_result -> 'missingRates';
  if jsonb_array_length(v_missing) > 0 then
    ${sql.notFound("ACCOUNTING_CONSOLIDATION_RATE", "a consolidation rate is missing; see the base, quote and type of the missing rates")}
  end if;
  return v_result;
end;
$$;
${userGrant(`${fn("consolidate_accounting")}(${idType}, text, date, date)`)}
`;
}

/** The consolidation functions the TypeScript side calls. */
export const consolidationContract = [
  {
    name: "setup_accounting_consolidation",
    args: ["{id}", "text", "uuid", "jsonb"],
    returns: "jsonb",
  },
  { name: "get_accounting_consolidation", args: ["{id}"], returns: "jsonb" },
  {
    name: "upsert_accounting_entity",
    args: ["{id}", "text", "text", "text", "uuid"],
    returns: "jsonb",
  },
  { name: "list_accounting_entities", args: ["{id}"], returns: "jsonb" },
  {
    name: "set_accounting_interentity_accounts",
    args: ["{id}", "text", "text", "uuid", "uuid"],
    returns: "jsonb",
  },
  {
    name: "list_accounting_interentity_accounts",
    args: ["{id}"],
    returns: "jsonb",
  },
  {
    name: "post_interentity",
    args: [
      "{id}",
      "uuid",
      "date",
      "text",
      "text",
      "bigint",
      "text",
      "uuid",
      "uuid",
      "text",
      "text",
    ],
    returns: "jsonb",
  },
  {
    name: "list_accounting_interentity_links",
    args: ["{id}", "text"],
    returns: "jsonb",
  },
  {
    name: "set_accounting_consolidation_rate",
    args: ["{id}", "text", "text", "date", "text", "numeric"],
    returns: "jsonb",
  },
  {
    name: "list_accounting_consolidation_rates",
    args: ["{id}", "date", "date"],
    returns: "jsonb",
  },
  {
    name: "upsert_accounting_consolidation_group",
    args: ["{id}", "text", "text", "jsonb"],
    returns: "jsonb",
  },
  {
    name: "list_accounting_consolidation_groups",
    args: ["{id}"],
    returns: "jsonb",
  },
  {
    name: "consolidate_accounting",
    args: ["{id}", "text", "date", "date"],
    returns: "jsonb",
  },
] as const;
