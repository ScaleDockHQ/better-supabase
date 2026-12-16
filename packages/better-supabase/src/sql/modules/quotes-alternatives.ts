import type { BlockSqlContext } from "../context.ts";
import type { QuoteNames } from "./quotes-functions.ts";
import type { QuoteKit } from "./quotes-kit.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { documentType } from "../document-type.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { fail, transitionReasonSql, userGrant } from "../shared.ts";
import { lockModuleTable } from "./over-app.ts";

/** The most quotes one deal can offer as alternatives. */
const MAX_ALTERNATIVES = 10;

/** Whether the quotes module keeps sets of alternative quotes per deal. */
export function alternativesOn(ctx: BlockSqlContext): boolean {
  return ctx.hasTable("alternativeSets") && ctx.hasTable("alternatives");
}

/** The tables of alternative quotes and their read policies. */
export function alternativeTables(ctx: BlockSqlContext, n: QuoteNames): string {
  if (!alternativesOn(ctx)) {
    return "";
  }

  const { t, c } = n;
  const s = (column: string): string => c("alternativeSets", column);
  const a = (column: string): string => c("alternatives", column);

  const name = (table: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(table).name}_${suffix}`);

  return `
-- Alternative quotes for one deal: the customer takes one, and accepting it
-- closes the others and wins the deal.
create table if not exists ${t("alternativeSets")} (
  ${s("id")} uuid primary key default gen_random_uuid(),
  ${s("tenant")} ${ctx.idType} not null,
  ${s("deal")} uuid not null,
  ${s("acceptedQuote")} uuid,
  ${s("createdAt")} timestamptz not null default now(),
  unique (${s("tenant")}, ${s("deal")})
);
create index if not exists ${name("alternativeSets", "deal_idx")} on ${t("alternativeSets")} (${s("deal")});
${lockModuleTable(ctx, "alternativeSets", { read: true })}
${renderPolicy(
  makePolicy({
    table: t("alternativeSets"),
    name: ctx.naming.rename(`${ctx.tableName("alternativeSets").name}_read`),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(s("tenant"), n.read),
  }),
  { target: t("alternativeSets") },
)}

create table if not exists ${t("alternatives")} (
  ${a("quote")} uuid primary key references ${t("quotes")} (${c("quotes", "id")}) on delete cascade,
  ${a("tenant")} ${ctx.idType} not null,
  ${a("set")} uuid not null references ${t("alternativeSets")} (${s("id")}) on delete cascade,
  ${a("label")} text check (${a("label")} is null or length(${a("label")}) between 1 and 120)
);
create index if not exists ${name("alternatives", "set_idx")} on ${t("alternatives")} (${a("set")});
create index if not exists ${name("alternatives", "tenant_idx")} on ${t("alternatives")} (${a("tenant")});
${lockModuleTable(ctx, "alternatives", { read: true })}
${renderPolicy(
  makePolicy({
    table: t("alternatives"),
    name: ctx.naming.rename(`${ctx.tableName("alternatives").name}_read`),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(a("tenant"), n.read),
  }),
  { target: t("alternatives") },
)}
`;
}

/**
 * `create_quote_alternatives`, `get_quote_alternatives` and the internal
 * `close_quote_alternatives` that the acceptance of a quote calls.
 */
export function alternativeFunctions(
  ctx: BlockSqlContext,
  n: QuoteNames,
  k: QuoteKit,
): string {
  if (!alternativesOn(ctx)) {
    return "";
  }

  const { fn, t, c } = n;
  const { q, editable, st, sv, record, has } = k;
  const s = (column: string): string => c("alternativeSets", column);
  const a = (column: string): string => c("alternatives", column);

  const deals =
    ctx.installed("deals") && ctx.of("deals").mode !== "custom"
      ? ctx.of("deals")
      : undefined;

  const dealCheck =
    deals === undefined
      ? ""
      : `
  if not exists (select 1 from ${deals.table("deals")} d where d.${deals.col("deals", "id")} = create_quote_alternatives.deal and d.${deals.col("deals", "tenant")} = create_quote_alternatives.tenant) then
    ${fail("QUOTE_ORIGIN_NOT_FOUND", "no such deal in this organization", "P0002")}
  end if;`;

  const win =
    deals === undefined
      ? ""
      : `
  perform ${deals.fn("mark_deal_won")}(v_set.${s("deal")}, 'Quote accepted: ' || v_row.${q("identifier")});`;

  const dealType =
    deals === undefined ? "deal" : documentType(deals, "deals", "deal");

  const origin =
    has("originType") && has("originId")
      ? `, ${q("originType")} = coalesce(x.${q("originType")}, ${sqlString(dealType)}), ${q("originId")} = coalesce(x.${q("originId")}, create_quote_alternatives.deal::text)`
      : "";

  const json = `jsonb_build_object('id', v_set.${s("id")}, 'deal', v_set.${s("deal")}, 'acceptedQuote', v_set.${s("acceptedQuote")}, 'quotes', coalesce((
    select jsonb_agg(jsonb_build_object('quote', al.${a("quote")}, 'label', al.${a("label")}, 'status', ${ctx.label("quotes", "status", `x.${q("status")}`)}, 'total', x.${q("total")}::text) order by x.${q("createdAt")})
    from ${t("alternatives")} al join ${t("quotes")} x on x.${q("id")} = al.${a("quote")} where al.${a("set")} = v_set.${s("id")}), '[]'::jsonb))`;

  return `
-- Offers several quotes for one deal as alternatives: quotes is a list of
-- { quote, label } of at least two quotes in the organization that you can
-- edit and that are in no set. One set per deal. Accepting one of them
-- withdraws the others and wins the deal.
create or replace function ${fn("create_quote_alternatives")}(tenant ${ctx.idType}, deal uuid, quotes jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_set ${t("alternativeSets")};
  v_item jsonb;
begin
  if jsonb_typeof(create_quote_alternatives.quotes) is distinct from 'array'
    or jsonb_array_length(create_quote_alternatives.quotes) not between 2 and ${String(MAX_ALTERNATIVES)} then
    ${fail("QUOTE_ALTERNATIVES_INVALID", `quotes is a list of 2 to ${String(MAX_ALTERNATIVES)} { quote, label }`, "22023")}
  end if;
  if (select count(distinct e.value ->> 'quote') from jsonb_array_elements(create_quote_alternatives.quotes) e) <> jsonb_array_length(create_quote_alternatives.quotes) then
    ${fail("QUOTE_ALTERNATIVES_INVALID", "name each quote once", "22023")}
  end if;${dealCheck}
  if exists (select 1 from ${t("alternativeSets")} z where z.${s("tenant")} = create_quote_alternatives.tenant and z.${s("deal")} = create_quote_alternatives.deal) then
    ${fail("QUOTE_ALTERNATIVES_EXIST", "this deal already has a set of alternative quotes", "23505")}
  end if;
  for v_item in select e.value from jsonb_array_elements(create_quote_alternatives.quotes) e loop
    if not exists (
      select 1 from ${t("quotes")} x
      where x.${q("id")} = (v_item ->> 'quote')::uuid and x.${q("tenant")} = create_quote_alternatives.tenant and ${editable("x")}
    ) then
      ${fail("QUOTE_NOT_FOUND", "no such quote you can edit", "P0002")}
    end if;
    if exists (select 1 from ${t("alternatives")} al where al.${a("quote")} = (v_item ->> 'quote')::uuid) then
      ${fail("QUOTE_ALTERNATIVES_EXIST", "a quote is already one of a set of alternatives", "23505")}
    end if;
  end loop;
  insert into ${t("alternativeSets")} (${s("tenant")}, ${s("deal")}) values (create_quote_alternatives.tenant, create_quote_alternatives.deal)
    returning * into v_set;
  for v_item in select e.value from jsonb_array_elements(create_quote_alternatives.quotes) e loop
    insert into ${t("alternatives")} (${a("quote")}, ${a("tenant")}, ${a("set")}, ${a("label")})
    values ((v_item ->> 'quote')::uuid, v_set.${s("tenant")}, v_set.${s("id")}, nullif(trim(v_item ->> 'label'), ''));${
      origin === ""
        ? ""
        : `
    update ${t("quotes")} x set ${origin.slice(2)} where x.${q("id")} = (v_item ->> 'quote')::uuid;`
    }
  end loop;
  select * into v_set from ${t("alternativeSets")} z where z.${s("id")} = v_set.${s("id")};
  return ${json};
end;
$$;
${userGrant(`${fn("create_quote_alternatives")}(${ctx.idType}, uuid, jsonb)`)}

-- The set of alternative quotes of a deal, or null.
create or replace function ${fn("get_quote_alternatives")}(tenant ${ctx.idType}, deal uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_set ${t("alternativeSets")};
begin
  select * into v_set from ${t("alternativeSets")} z
    where z.${s("tenant")} = get_quote_alternatives.tenant and z.${s("deal")} = get_quote_alternatives.deal
      and (${n.service} or ${ctx.scope.can(`z.${s("tenant")}`, n.read)});
  if v_set.${s("id")} is null then
    return null;
  end if;
  return ${json};
end;
$$;
${userGrant(`${fn("get_quote_alternatives")}(${ctx.idType}, uuid)`)}

-- Called when a quote is accepted: if it is one of a set of alternatives, the
-- set takes it as the accepted quote, every other open quote of the set is
-- withdrawn (recording quote.withdrawn) and the deal is won. Only functions of
-- this schema call it.
create or replace function ${fn("close_quote_alternatives")}(quote uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_set ${t("alternativeSets")};
  v_row ${t("quotes")};
begin
  select z.* into v_set from ${t("alternativeSets")} z
    join ${t("alternatives")} al on al.${a("set")} = z.${s("id")}
    where al.${a("quote")} = close_quote_alternatives.quote for update of z;
  if v_set.${s("id")} is null then
    return;
  end if;
  select * into v_row from ${t("quotes")} x where x.${q("id")} = close_quote_alternatives.quote;
  update ${t("alternativeSets")} z set ${s("acceptedQuote")} = v_row.${q("id")} where z.${s("id")} = v_set.${s("id")};
  for v_row in
    select x.* from ${t("quotes")} x join ${t("alternatives")} al on al.${a("quote")} = x.${q("id")}
    where al.${a("set")} = v_set.${s("id")} and x.${q("id")} <> close_quote_alternatives.quote
      and not ${st(`x.${q("status")}`, ["draft", "changes_requested", "sent", "viewed"], true)}
    order by x.${q("createdAt")}
    for update of x
  loop
    ${transitionReasonSql("'Another alternative was accepted'")}
    update ${t("quotes")} x set ${q("status")} = ${sv("withdrawn")}, ${q("updatedAt")} = now()
      where x.${q("id")} = v_row.${q("id")}
      returning * into v_row;
    ${transitionReasonSql()}
    ${record("quote.withdrawn", "v_row", `, 'revision', v_row.${q("revision")}`)}
  end loop;
  select * into v_row from ${t("quotes")} x where x.${q("id")} = close_quote_alternatives.quote;${win}
end;
$$;
revoke execute on function ${fn("close_quote_alternatives")}(uuid) from public, anon, authenticated;
`;
}
