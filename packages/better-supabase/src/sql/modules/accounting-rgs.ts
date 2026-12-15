import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { userGrant } from "../shared.ts";
import { accountingSql } from "./accounting-shared.ts";
import { lockModuleTable } from "./over-app.ts";

/** The shape of an RGS code: `B` or `W` and 2 to 29 letters. */
const RGS_CODE_PATTERN = "^[BW][A-Za-z]{2,29}$";

const name = (ctx: BlockSqlContext, logical: string, suffix: string): string =>
  sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

const readPolicy = (
  ctx: BlockSqlContext,
  logical: string,
  tenant: string,
): string => `${lockModuleTable(ctx, logical, { read: true })}
${renderPolicy(
  makePolicy({
    table: ctx.table(logical),
    name: name(ctx, logical, "read"),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(tenant, accountingSql(ctx).read),
  }),
  { target: ctx.table(logical) },
)}`;

/**
 * The RGS mapping table: one RGS code per account. A mapping goes when its
 * account goes.
 */
export function rgsTables(ctx: BlockSqlContext): string {
  const mappings = ctx.table("rgsMappings");
  const accounts = ctx.table("accounts");
  const m = (column: string): string => ctx.col("rgsMappings", column);
  const a = (column: string): string => ctx.col("accounts", column);

  return `
-- The Dutch reference chart of accounts (RGS) code of each account, for the
-- annual accounts and the tax filings. An account has at most one code; a code
-- can sit on several accounts.
create table if not exists ${mappings} (
  ${m("tenant")} ${ctx.idType} not null,
  ${m("account")} uuid not null references ${accounts} (${a("id")}) on delete cascade,
  ${m("rgsCode")} text not null check (${m("rgsCode")} ~ '${RGS_CODE_PATTERN}'),
  ${m("createdAt")} timestamptz not null default now(),
  ${m("updatedAt")} timestamptz not null default now(),
  primary key (${m("tenant")}, ${m("account")})
);
create index if not exists ${name(ctx, "rgsMappings", "code_idx")} on ${mappings} (${m("tenant")}, ${m("rgsCode")});
create index if not exists ${name(ctx, "rgsMappings", "account_idx")} on ${mappings} (${m("account")});${
    ctx.owns("rgsMappings")
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("rgsMappings").name}_account_key`)} on ${mappings} (${m("tenant")}, ${m("account")});`
  }
${readPolicy(ctx, "rgsMappings", m("tenant"))}
`;
}

/** Sets, clears and lists the RGS codes of accounts. */
export function rgsFunctions(ctx: BlockSqlContext): string {
  const mappings = ctx.table("rgsMappings");
  const accounts = ctx.table("accounts");
  const m = (column: string): string => ctx.col("rgsMappings", column);
  const a = (column: string): string => ctx.col("accounts", column);
  const fn = (value: string): string => ctx.fn(value);
  const idType = ctx.idType;
  const sql = accountingSql(ctx);

  const listJson = (tenant: string): string => `coalesce((
    select jsonb_agg(jsonb_build_object('organizationId', x.${m("tenant")}, 'accountId', x.${m("account")}, 'accountCode', y.${a("code")}, 'accountName', y.${a("name")}, 'rgsCode', x.${m("rgsCode")}, 'createdAt', x.${m("createdAt")}, 'updatedAt', x.${m("updatedAt")}) order by y.${a("code")})
    from ${mappings} x join ${accounts} y on y.${a("id")} = x.${m("account")}
    where x.${m("tenant")} = ${tenant}
  ), '[]'::jsonb)`;

  return `
-- Sets or clears the RGS code of accounts in one call. mappings is an array of
-- { accountId or accountCode, rgsCode }; a null rgsCode clears the account's
-- code. The call is all or nothing, and returns every mapping.
create or replace function ${fn("set_accounting_rgs_mappings")}(tenant ${idType}, mappings jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb;
  v_account uuid;
  v_code text;
begin
  if not ${sql.allowed("set_accounting_rgs_mappings.tenant", sql.manage)} then
    ${sql.forbidden("ACCOUNTING_RGS", "not allowed to manage the RGS mapping")}
  end if;
  if set_accounting_rgs_mappings.mappings is null or jsonb_typeof(set_accounting_rgs_mappings.mappings) <> 'array' then
    ${sql.invalid("ACCOUNTING_RGS", "mappings is an array of accounts with an RGS code")}
  end if;
  if jsonb_array_length(set_accounting_rgs_mappings.mappings) > 5000 then
    ${sql.invalid("ACCOUNTING_RGS", "at most 5000 mappings per call")}
  end if;
  for v_item in select value from jsonb_array_elements(set_accounting_rgs_mappings.mappings) loop
    if jsonb_typeof(v_item) <> 'object' then
      ${sql.invalid("ACCOUNTING_RGS", "each mapping is an object")}
    end if;
    v_code := nullif(trim(v_item ->> 'rgsCode'), '');
    if v_code is not null and v_code !~ '${RGS_CODE_PATTERN}' then
      ${sql.invalid("ACCOUNTING_RGS", "an RGS code starts with B or W and has 2 to 29 letters")}
    end if;
    select y.${a("id")} into v_account from ${accounts} y
    where y.${a("tenant")} = set_accounting_rgs_mappings.tenant
      and ((v_item ->> 'accountId' is not null and y.${a("id")} = (v_item ->> 'accountId')::uuid)
        or (v_item ->> 'accountId' is null and v_item ->> 'accountCode' is not null and y.${a("code")} = v_item ->> 'accountCode'));
    if v_account is null then
      ${sql.notFound("ACCOUNTING_ACCOUNT", "account not found")}
    end if;
    if v_code is null then
      delete from ${mappings} y where y.${m("tenant")} = set_accounting_rgs_mappings.tenant and y.${m("account")} = v_account;
    else
      insert into ${mappings} (${m("tenant")}, ${m("account")}, ${m("rgsCode")})
      values (set_accounting_rgs_mappings.tenant, v_account, v_code)
      on conflict (${m("tenant")}, ${m("account")}) do update set ${m("rgsCode")} = excluded.${m("rgsCode")}, ${m("updatedAt")} = now();
    end if;
  end loop;
  return ${listJson("set_accounting_rgs_mappings.tenant")};
end;
$$;
${userGrant(`${fn("set_accounting_rgs_mappings")}(${idType}, jsonb)`)}

-- Every mapping of the organization, by account code.
create or replace function ${fn("list_accounting_rgs_mappings")}(tenant ${idType})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${listJson("list_accounting_rgs_mappings.tenant")}
$$;
${userGrant(`${fn("list_accounting_rgs_mappings")}(${idType})`)}
`;
}
