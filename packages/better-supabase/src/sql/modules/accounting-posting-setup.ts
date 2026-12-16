import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { requireTouched } from "../record-guard.ts";
import { fail, userGrant } from "../shared.ts";
import { accountingSql, sqlList } from "./accounting-shared.ts";
import { appUniqueIndex, lockModuleTable } from "./over-app.ts";

/**
 * The kinds of account the posting setup names. A document line asks for one
 * with `postingAccount`, or gets one from its role: `revenue` takes `sales`,
 * `cogs` takes `cogs`, and `expense` on a purchase document takes `purchase`.
 */
const POSTING_ACCOUNT_KINDS = [
  "sales",
  "sales_discount",
  "cogs",
  "purchase",
] as const;

/** The longest customer group or product group. */
const GROUP_LENGTH = 100;

/**
 * The posting setup tables: one row per customer group and product group (an
 * empty group is the default for every group) with the accounts a line posts
 * to, and the combinations that fell back to the role's account.
 */
export function postingSetupTables(ctx: BlockSqlContext): string {
  const setup = ctx.table("postingSetup");
  const gaps = ctx.table("postingGaps");
  const accounts = ctx.table("accounts");
  const a = (column: string): string => ctx.col("accounts", column);
  const u = (column: string): string => ctx.col("postingSetup", column);
  const g = (column: string): string => ctx.col("postingGaps", column);
  const { read } = accountingSql(ctx);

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
    using: ctx.scope.check(tenant, read),
  }),
  { target: ctx.table(logical) },
)}`;

  const group = (column: string): string =>
    `${column} text not null default '' check (length(${column}) <= ${GROUP_LENGTH} and ${column} = trim(${column}))`;

  const account = (column: string): string =>
    `${column} uuid references ${accounts} (${a("id")}) on delete restrict`;

  return `
-- The posting setup matrix: for a customer group and a product group, the
-- accounts a document line posts to. An empty group is the default for every
-- group, so a row with both groups empty is the default for the organization.
create table if not exists ${setup} (
  ${u("tenant")} ${ctx.idType} not null,
  ${group(u("customerGroup"))},
  ${group(u("productGroup"))},
  ${account(u("salesAccount"))},
  ${account(u("salesDiscountAccount"))},
  ${account(u("cogsAccount"))},
  ${account(u("purchaseAccount"))},
  ${u("createdAt")} timestamptz not null default now(),
  ${u("updatedAt")} timestamptz not null default now(),
  primary key (${u("tenant")}, ${u("customerGroup")}, ${u("productGroup")})
);${appUniqueIndex(ctx, "postingSetup", ["tenant", "customerGroup", "productGroup"])}
create index if not exists ${name("postingSetup", "sales_account_idx")} on ${setup} (${u("salesAccount")}) where ${u("salesAccount")} is not null;
create index if not exists ${name("postingSetup", "sales_discount_account_idx")} on ${setup} (${u("salesDiscountAccount")}) where ${u("salesDiscountAccount")} is not null;
create index if not exists ${name("postingSetup", "cogs_account_idx")} on ${setup} (${u("cogsAccount")}) where ${u("cogsAccount")} is not null;
create index if not exists ${name("postingSetup", "purchase_account_idx")} on ${setup} (${u("purchaseAccount")}) where ${u("purchaseAccount")} is not null;
${readPolicy("postingSetup", u("tenant"))}

-- The combinations a line asked for that no setup row covered, so the setup
-- page can list them. A row stays until a setup covers its kind.
create table if not exists ${gaps} (
  ${g("tenant")} ${ctx.idType} not null,
  ${group(g("customerGroup"))},
  ${group(g("productGroup"))},
  ${g("kind")} text not null check (${g("kind")} in (${sqlList(POSTING_ACCOUNT_KINDS)})),
  ${g("uses")} bigint not null default 1,
  ${g("firstSeenAt")} timestamptz not null default now(),
  ${g("lastSeenAt")} timestamptz not null default now(),
  primary key (${g("tenant")}, ${g("customerGroup")}, ${g("productGroup")}, ${g("kind")})
);${appUniqueIndex(ctx, "postingGaps", ["tenant", "customerGroup", "productGroup", "kind"])}
${readPolicy("postingGaps", g("tenant"))}
`;
}

/** The JSON shape of a posting setup row, over a row alias. */
function setupJson(ctx: BlockSqlContext, row: string): string {
  const u = (column: string): string => ctx.col("postingSetup", column);

  return `jsonb_build_object('organizationId', ${row}.${u("tenant")}, 'customerGroup', nullif(${row}.${u("customerGroup")}, ''), 'productGroup', nullif(${row}.${u("productGroup")}, ''), 'salesAccountId', ${row}.${u("salesAccount")}, 'salesDiscountAccountId', ${row}.${u("salesDiscountAccount")}, 'cogsAccountId', ${row}.${u("cogsAccount")}, 'purchaseAccountId', ${row}.${u("purchaseAccount")}, 'createdAt', ${row}.${u("createdAt")}, 'updatedAt', ${row}.${u("updatedAt")})`;
}

/**
 * Upserts, deletes and lists setup rows, resolves the account of a kind for a
 * pair of groups, and lists the combinations that fell back.
 */
export function postingSetupFunctions(ctx: BlockSqlContext): string {
  const setup = ctx.table("postingSetup");
  const gaps = ctx.table("postingGaps");
  const accounts = ctx.table("accounts");
  const a = (column: string): string => ctx.col("accounts", column);
  const u = (column: string): string => ctx.col("postingSetup", column);
  const g = (column: string): string => ctx.col("postingGaps", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const sql = accountingSql(ctx);
  const { allowed } = sql;

  const kinds = sqlList(POSTING_ACCOUNT_KINDS);

  const kindColumn = (alias: string): string =>
    `case p_kind when 'sales' then ${alias}.${u("salesAccount")} when 'sales_discount' then ${alias}.${u("salesDiscountAccount")} when 'cogs' then ${alias}.${u("cogsAccount")} when 'purchase' then ${alias}.${u("purchaseAccount")} end`;

  // The account of the kind on a setup row, whatever kind `kind` names.
  const kindOf = (alias: string, kind: string): string =>
    kindColumn(alias).replaceAll("p_kind", kind);

  return `
-- The account a line of this kind posts to: the most specific setup row that
-- names one. A row for the product group beats a row for the customer group
-- only, and both beat the default row. Returns null when no row names an
-- account of the kind, which makes posting fall back to the role's account.
create or replace function ${fn("accounting_posting_account")}(tenant ${idType}, customer_group text, product_group text, kind text)
returns uuid
language sql
stable
security invoker
set search_path = ''
as $$
  select ${kindOf("y", "accounting_posting_account.kind")}
  from ${setup} y
  where y.${u("tenant")} = accounting_posting_account.tenant
    and y.${u("customerGroup")} in ('', coalesce(trim(accounting_posting_account.customer_group), ''))
    and y.${u("productGroup")} in ('', coalesce(trim(accounting_posting_account.product_group), ''))
    and ${kindOf("y", "accounting_posting_account.kind")} is not null
  order by (y.${u("productGroup")} <> '') desc, (y.${u("customerGroup")} <> '') desc
  limit 1
$$;
${userGrant(`${fn("accounting_posting_account")}(${idType}, text, text, text)`)}

-- Saves the accounts for a customer group and a product group (null is the
-- default for every group). Saving a pair again replaces its accounts, and a
-- null account clears that kind. Posted entries keep the accounts they used.
create or replace function ${fn("upsert_accounting_posting_setup")}(tenant ${idType}, customer_group text default null, product_group text default null, sales_account_id uuid default null, sales_discount_account_id uuid default null, cogs_account_id uuid default null, purchase_account_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_customer text := coalesce(trim(upsert_accounting_posting_setup.customer_group), '');
  v_product text := coalesce(trim(upsert_accounting_posting_setup.product_group), '');
  v_row ${setup}%rowtype;
  v_id uuid;
begin
  if not ${allowed("upsert_accounting_posting_setup.tenant", sql.manage)} then
    ${sql.forbidden("ACCOUNTING_POSTING_SETUP", "not allowed to manage the posting setup")}
  end if;
  if length(v_customer) > ${GROUP_LENGTH} or length(v_product) > ${GROUP_LENGTH} then
    ${sql.invalid("ACCOUNTING_POSTING_SETUP", `a group is at most ${GROUP_LENGTH} characters`)}
  end if;
  if upsert_accounting_posting_setup.sales_account_id is null and upsert_accounting_posting_setup.sales_discount_account_id is null
    and upsert_accounting_posting_setup.cogs_account_id is null and upsert_accounting_posting_setup.purchase_account_id is null then
    ${sql.invalid("ACCOUNTING_POSTING_SETUP", "a setup names at least one account; delete the setup to clear it")}
  end if;
  for v_id in select q.id from unnest(array[upsert_accounting_posting_setup.sales_account_id, upsert_accounting_posting_setup.sales_discount_account_id,
    upsert_accounting_posting_setup.cogs_account_id, upsert_accounting_posting_setup.purchase_account_id]) q(id) where q.id is not null loop
    if not exists (
      select 1 from ${accounts} y where y.${a("id")} = v_id
        and y.${a("tenant")} = upsert_accounting_posting_setup.tenant and y.${a("archivedAt")} is null
    ) then
      ${sql.notFound("ACCOUNTING_ACCOUNT", "account not found")}
    end if;
  end loop;
  insert into ${setup} (${u("tenant")}, ${u("customerGroup")}, ${u("productGroup")}, ${u("salesAccount")}, ${u("salesDiscountAccount")}, ${u("cogsAccount")}, ${u("purchaseAccount")})
  values (upsert_accounting_posting_setup.tenant, v_customer, v_product, upsert_accounting_posting_setup.sales_account_id,
    upsert_accounting_posting_setup.sales_discount_account_id, upsert_accounting_posting_setup.cogs_account_id, upsert_accounting_posting_setup.purchase_account_id)
  on conflict (${u("tenant")}, ${u("customerGroup")}, ${u("productGroup")}) do update set
    ${u("salesAccount")} = excluded.${u("salesAccount")}, ${u("salesDiscountAccount")} = excluded.${u("salesDiscountAccount")},
    ${u("cogsAccount")} = excluded.${u("cogsAccount")}, ${u("purchaseAccount")} = excluded.${u("purchaseAccount")}, ${u("updatedAt")} = now()
  returning * into v_row;
  return ${setupJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("upsert_accounting_posting_setup")}(${idType}, text, text, uuid, uuid, uuid, uuid)`)}

-- Deletes the setup of a customer group and a product group (null is the
-- default). Posted entries are not touched.
create or replace function ${fn("delete_accounting_posting_setup")}(tenant ${idType}, customer_group text default null, product_group text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${setup}%rowtype;
begin
  if not ${allowed("delete_accounting_posting_setup.tenant", sql.manage)} then
    ${sql.forbidden("ACCOUNTING_POSTING_SETUP", "not allowed to manage the posting setup")}
  end if;
  ${requireTouched(
    `delete from ${setup} y
  where y.${u("tenant")} = delete_accounting_posting_setup.tenant
    and y.${u("customerGroup")} = coalesce(trim(delete_accounting_posting_setup.customer_group), '')
    and y.${u("productGroup")} = coalesce(trim(delete_accounting_posting_setup.product_group), '')
  returning * into v_row;`,
    sql.notFound("ACCOUNTING_POSTING_SETUP", "posting setup not found"),
  )}
  return ${setupJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("delete_accounting_posting_setup")}(${idType}, text, text)`)}

-- Every setup row of the organization: the default first, then by group.
create or replace function ${fn("list_accounting_posting_setup")}(tenant ${idType})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${setupJson(ctx, "x")} order by x.${u("customerGroup")}, x.${u("productGroup")}), '[]'::jsonb)
  from ${setup} x
  where x.${u("tenant")} = list_accounting_posting_setup.tenant
$$;
${userGrant(`${fn("list_accounting_posting_setup")}(${idType})`)}

-- The combinations in use that no setup row covers yet, most used first.
create or replace function ${fn("list_accounting_posting_gaps")}(tenant ${idType})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('customerGroup', nullif(x.${g("customerGroup")}, ''), 'productGroup', nullif(x.${g("productGroup")}, ''), 'kind', x.${g("kind")}, 'uses', x.${g("uses")}::text, 'firstSeenAt', x.${g("firstSeenAt")}, 'lastSeenAt', x.${g("lastSeenAt")})
    order by x.${g("uses")} desc, x.${g("customerGroup")}, x.${g("productGroup")}, x.${g("kind")}), '[]'::jsonb)
  from ${gaps} x
  where x.${g("tenant")} = list_accounting_posting_gaps.tenant
    and ${fn("accounting_posting_account")}(x.${g("tenant")}, x.${g("customerGroup")}, x.${g("productGroup")}, x.${g("kind")}) is null
$$;
${userGrant(`${fn("list_accounting_posting_gaps")}(${idType})`)}

-- Records that a line asked for a combination no setup row covered. Called by
-- accounting_post_source; the setup page reads what it collects.
create or replace function ${fn("accounting_posting_gap")}(tenant ${idType}, customer_group text, product_group text, kind text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if accounting_posting_gap.kind is null or accounting_posting_gap.kind not in (${kinds}) then
    ${fail("ACCOUNTING_POSTING_SETUP_INVALID", "unknown posting account kind", "22023")}
  end if;
  insert into ${gaps} (${g("tenant")}, ${g("customerGroup")}, ${g("productGroup")}, ${g("kind")})
  values (accounting_posting_gap.tenant, coalesce(trim(accounting_posting_gap.customer_group), ''), coalesce(trim(accounting_posting_gap.product_group), ''), accounting_posting_gap.kind)
  on conflict (${g("tenant")}, ${g("customerGroup")}, ${g("productGroup")}, ${g("kind")}) do update set
    ${g("uses")} = ${gaps}.${g("uses")} + 1, ${g("lastSeenAt")} = now();
end;
$$;
revoke execute on function ${fn("accounting_posting_gap")}(${idType}, text, text, text) from public, anon, authenticated;
`;
}
