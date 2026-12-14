import type { BlockSqlContext } from "../context.ts";
import type { QuoteNames } from "./quotes-functions.ts";
import type { QuoteKit } from "./quotes-kit.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { fail, userGrant } from "../shared.ts";
import { lockModuleTable } from "./over-app.ts";

/** How a line is billed once the quote continues. */
const BILLING_METHODS: readonly string[] = [
  "fixed",
  "time_and_materials",
  "subscription",
];

/** The most tiers a tiered price can have. */
const MAX_TIERS = 50;

/**
 * Whether the quotes module keeps line groups and per-line terms: both tables
 * exist (an app's own quotes tables without them keep the plain lines).
 */
export function lineTermsOn(ctx: BlockSqlContext): boolean {
  return ctx.hasTable("lineGroups") && ctx.hasTable("lineTerms");
}

/**
 * The condition that keeps a quote line in the order or invoice made from its
 * quote: true unless the user left it out when choosing what continues.
 */
export function continuingLine(quotes: BlockSqlContext, alias: string): string {
  if (!lineTermsOn(quotes)) {
    return "true";
  }

  return `not exists (select 1 from ${quotes.table("lineTerms")} ct where ct.${quotes.col("lineTerms", "line")} = ${alias}.${quotes.col("lines", "id")} and not ct.${quotes.col("lineTerms", "continues")})`;
}

const list = (values: readonly string[]): string =>
  values.map((value) => sqlString(value)).join(", ");

/** The line group and line terms tables with their read policies. */
export function lineTermTables(ctx: BlockSqlContext, n: QuoteNames): string {
  if (!lineTermsOn(ctx)) {
    return "";
  }

  const { t, c } = n;
  const g = (column: string): string => c("lineGroups", column);
  const m = (column: string): string => c("lineTerms", column);

  const name = (table: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(table).name}_${suffix}`);

  const readable = (table: string, parent: string): string =>
    renderPolicy(
      makePolicy({
        table: t(table),
        name: ctx.naming.rename(`${ctx.tableName(table).name}_read`),
        command: "select",
        roles: ["authenticated"],
        using: `exists (select 1 from ${t("quotes")} q where q.${c("quotes", "id")} = ${parent})`,
      }),
      { target: t(table) },
    );

  return `
-- Groups of quote lines. A group with hide_detail shows the customer one line
-- with the group's total and none of the lines in it.
create table if not exists ${t("lineGroups")} (
  ${g("id")} uuid primary key default gen_random_uuid(),
  ${g("tenant")} ${ctx.idType} not null,
  ${g("quote")} uuid not null references ${t("quotes")} (${c("quotes", "id")}) on delete cascade,
  ${g("key")} text not null check (${g("key")} ~ '^[a-z0-9][a-z0-9_-]{0,62}$'),
  ${g("title")} text not null check (length(${g("title")}) between 1 and 200),
  ${g("hideDetail")} boolean not null default false,
  ${g("position")} integer not null default 0,
  unique (${g("quote")}, ${g("key")})
);
create index if not exists ${name("lineGroups", "tenant_idx")} on ${t("lineGroups")} (${g("tenant")}, ${g("quote")});${
    ctx.owns("lineGroups")
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("lineGroups").name}_key_key`)} on ${t("lineGroups")} (${g("quote")}, ${g("key")});`
  }
${lockModuleTable(ctx, "lineGroups", { read: true })}
${readable("lineGroups", g("quote"))}

-- What a quote line adds: its group, how it is billed once the quote
-- continues, a tiered or cost-plus price that set its unit amount, and
-- whether it continues to the order or invoice.
create table if not exists ${t("lineTerms")} (
  ${m("line")} uuid primary key${ctx.owns("lines") ? ` references ${t("lines")} (${c("lines", "id")}) on delete cascade` : ""},
  ${m("tenant")} ${ctx.idType} not null,
  ${m("groupKey")} text,
  ${m("billingMethod")} text not null default 'fixed' check (${m("billingMethod")} in (${list(BILLING_METHODS)})),
  ${m("pricing")} jsonb check (${m("pricing")} is null or jsonb_typeof(${m("pricing")}) = 'object'),
  ${m("continues")} boolean not null default true
);
create index if not exists ${name("lineTerms", "tenant_idx")} on ${t("lineTerms")} (${m("tenant")});${
    ctx.owns("lineTerms")
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("lineTerms").name}_line_key`)} on ${t("lineTerms")} (${m("line")});`
  }
${lockModuleTable(ctx, "lineTerms", { read: true })}
${renderPolicy(
  makePolicy({
    table: t("lineTerms"),
    name: ctx.naming.rename(`${ctx.tableName("lineTerms").name}_read`),
    command: "select",
    roles: ["authenticated"],
    using: `exists (select 1 from ${t("lines")} ql join ${t("quotes")} q on q.${c("quotes", "id")} = ql.${c("lines", "parent")} where ql.${c("lines", "id")} = ${m("line")})`,
  }),
  { target: t("lineTerms") },
)}
`;
}

/**
 * The price functions and the group, terms and continuation functions of quote
 * lines. `quote_line_price` turns a tiered or cost-plus description into the
 * line's unit amount in minor units: tiers are `{ mode: 'volume' | 'graduated',
 * tiers: [{ upTo, unitAmount }] }` (the last `upTo` is null) and cost plus is
 * `{ kind: 'cost_plus', cost, markupBps }`.
 */
export function lineTermFunctions(
  ctx: BlockSqlContext,
  n: QuoteNames,
  k: QuoteKit,
): string {
  if (!lineTermsOn(ctx)) {
    return "";
  }

  const { fn, t, c } = n;
  const { q, editable, lineHas } = k;
  const g = (column: string): string => c("lineGroups", column);
  const m = (column: string): string => c("lineTerms", column);
  const l = (column: string): string => c("lines", column);

  const invalid = (message: string): string =>
    fail("QUOTE_LINE_TERMS_INVALID", message, "22023");

  const discount = lineHas("discountBps") ? `ql.${l("discountBps")}` : "0";

  // The net of a line: quantity times unit amount, less the percentage.
  const net = `round(ql.${l("quantity")} * ql.${l("unitAmount")} * (10000 - ${discount}) / 10000.0)`;

  const notFound = fail(
    "QUOTE_NOT_FOUND",
    "no such quote you can edit",
    "P0002",
  );

  return `
-- A tiered or cost-plus price as the unit amount of quantity units, in minor
-- units. volume: the unit amount of the tier the quantity falls in.
-- graduated: each tier prices its own slice and the unit amount is the
-- average, rounded. cost_plus: cost plus markupBps (100 is 1%), rounded.
create or replace function ${fn("quote_line_price")}(pricing jsonb, quantity numeric)
returns bigint
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_tier jsonb;
  v_lower numeric := 0;
  v_upper numeric;
  v_total numeric := 0;
  v_count integer;
begin
  if jsonb_typeof(quote_line_price.pricing) is distinct from 'object' or quote_line_price.quantity is null or quote_line_price.quantity <= 0 then
    ${invalid("pricing is an object and the quantity is positive")}
  end if;
  if quote_line_price.pricing ->> 'kind' = 'cost_plus' then
    if coalesce(quote_line_price.pricing ->> 'cost', '') !~ '^[0-9]{1,18}$' or coalesce(quote_line_price.pricing ->> 'markupBps', '') !~ '^[0-9]{1,6}$' then
      ${invalid("cost_plus pricing takes cost in minor units and markupBps")}
    end if;
    return round((quote_line_price.pricing ->> 'cost')::numeric * (10000 + (quote_line_price.pricing ->> 'markupBps')::numeric) / 10000.0)::bigint;
  end if;
  if quote_line_price.pricing ->> 'kind' is distinct from 'tiered'
    or quote_line_price.pricing ->> 'mode' not in ('volume', 'graduated')
    or jsonb_typeof(quote_line_price.pricing -> 'tiers') is distinct from 'array' then
    ${invalid("pricing is cost_plus or tiered with a mode and tiers")}
  end if;
  v_count := jsonb_array_length(quote_line_price.pricing -> 'tiers');
  if v_count not between 1 and ${String(MAX_TIERS)} then
    ${invalid(`a tiered price has 1 to ${String(MAX_TIERS)} tiers`)}
  end if;
  for v_tier in select e.value from jsonb_array_elements(quote_line_price.pricing -> 'tiers') with ordinality e (value, position) order by e.position loop
    if coalesce(v_tier ->> 'unitAmount', '') !~ '^[0-9]{1,18}$' then
      ${invalid("each tier has a unitAmount in minor units")}
    end if;
    v_upper := case when jsonb_typeof(v_tier -> 'upTo') = 'number' then (v_tier ->> 'upTo')::numeric end;
    if v_upper is not null and v_upper <= v_lower then
      ${invalid("tiers go up: each upTo is above the one before")}
    end if;
    if v_upper is null and (v_tier is distinct from (quote_line_price.pricing -> 'tiers' -> (v_count - 1))) then
      ${invalid("only the last tier has no upTo")}
    end if;
    if quote_line_price.pricing ->> 'mode' = 'volume' then
      if v_upper is null or quote_line_price.quantity <= v_upper then
        return (v_tier ->> 'unitAmount')::bigint;
      end if;
    else
      v_total := v_total + (v_tier ->> 'unitAmount')::numeric * (least(quote_line_price.quantity, coalesce(v_upper, quote_line_price.quantity)) - least(quote_line_price.quantity, v_lower));
      if v_upper is null or quote_line_price.quantity <= v_upper then
        return round(v_total / quote_line_price.quantity)::bigint;
      end if;
    end if;
    v_lower := v_upper;
  end loop;
  ${invalid("the last tier has no upTo")}
end;
$$;
${userGrant(`${fn("quote_line_price")}(jsonb, numeric)`)}

-- Sets the groups of a quote: a list of { key, title, hideDetail }. A group
-- missing from the list is deleted and its lines lose the group.
create or replace function ${fn("set_quote_line_groups")}(quote uuid, groups jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("quotes")};
  v_item jsonb;
  v_position integer := 0;
begin
  select * into v_row from ${t("quotes")} x where x.${q("id")} = set_quote_line_groups.quote and ${editable("x")} for update;
  if v_row.${q("id")} is null then
    ${notFound}
  end if;
  if not ${k.open("v_row")} then
    ${fail("QUOTE_NOT_OPEN", "this quote can't change in its status", "55000")}
  end if;
  if jsonb_typeof(set_quote_line_groups.groups) is distinct from 'array' then
    ${invalid("groups is a list of { key, title, hideDetail }")}
  end if;
  update ${t("lineTerms")} tt set ${m("groupKey")} = null
    where tt.${m("groupKey")} is not null and tt.${m("line")} in (
      select ql.${l("id")} from ${t("lines")} ql where ql.${l("parent")} = v_row.${q("id")}
    ) and tt.${m("groupKey")} <> all (coalesce((select array_agg(e.value ->> 'key') from jsonb_array_elements(set_quote_line_groups.groups) e), array[]::text[]));
  delete from ${t("lineGroups")} gr where gr.${g("quote")} = v_row.${q("id")}
    and gr.${g("key")} <> all (coalesce((select array_agg(e.value ->> 'key') from jsonb_array_elements(set_quote_line_groups.groups) e), array[]::text[]));
  for v_item in select e.value from jsonb_array_elements(set_quote_line_groups.groups) e loop
    if coalesce(v_item ->> 'key', '') !~ '^[a-z0-9][a-z0-9_-]{0,62}$' or nullif(trim(v_item ->> 'title'), '') is null then
      ${invalid("each group has a key of lowercase letters, digits, - and _ and a title")}
    end if;
    insert into ${t("lineGroups")} (${g("tenant")}, ${g("quote")}, ${g("key")}, ${g("title")}, ${g("hideDetail")}, ${g("position")})
    values (v_row.${q("tenant")}, v_row.${q("id")}, v_item ->> 'key', trim(v_item ->> 'title'), coalesce((v_item ->> 'hideDetail')::boolean, false), v_position)
    on conflict (${g("quote")}, ${g("key")}) do update set ${g("title")} = excluded.${g("title")}, ${g("hideDetail")} = excluded.${g("hideDetail")}, ${g("position")} = excluded.${g("position")};
    v_position := v_position + 1;
  end loop;
  return coalesce((select jsonb_agg(jsonb_build_object('key', gr.${g("key")}, 'title', gr.${g("title")}, 'hideDetail', gr.${g("hideDetail")}) order by gr.${g("position")}) from ${t("lineGroups")} gr where gr.${g("quote")} = v_row.${q("id")}), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("set_quote_line_groups")}(uuid, jsonb)`)}

-- Sets the terms of quote lines, a list of { position, group, billingMethod,
-- pricing, continue }; a key left out keeps its value. A pricing object
-- (tiered or cost_plus, see quote_line_price) sets the line's unit amount from
-- its quantity, so the totals follow; pricing null clears the description and
-- keeps the amount. Set the terms after set_quote_lines, which replaces lines.
create or replace function ${fn("set_quote_line_terms")}(quote uuid, terms jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("quotes")};
  v_term jsonb;
  v_line uuid;
  v_quantity numeric;
  v_count integer := 0;
begin
  select * into v_row from ${t("quotes")} x where x.${q("id")} = set_quote_line_terms.quote and ${editable("x")} for update;
  if v_row.${q("id")} is null then
    ${notFound}
  end if;
  if not ${k.open("v_row")} then
    ${fail("QUOTE_NOT_OPEN", "this quote can't change in its status", "55000")}
  end if;
  if jsonb_typeof(set_quote_line_terms.terms) is distinct from 'array' then
    ${invalid("terms is a list of { position, group, billingMethod, pricing, continue }")}
  end if;
  for v_term in select e.value from jsonb_array_elements(set_quote_line_terms.terms) e loop
    select ql.${l("id")}, ql.${l("quantity")} into v_line, v_quantity from ${t("lines")} ql
      where ql.${l("parent")} = v_row.${q("id")} and ql.${l("position")} = (v_term ->> 'position')::integer;
    if v_line is null then
      ${invalid("no line at that position")}
    end if;
    if v_term ? 'billingMethod' and v_term ->> 'billingMethod' not in (${list(BILLING_METHODS)}) then
      ${invalid(`billingMethod is ${BILLING_METHODS.join(", ")}`)}
    end if;
    if v_term ->> 'group' is not null and not exists (select 1 from ${t("lineGroups")} gr where gr.${g("quote")} = v_row.${q("id")} and gr.${g("key")} = v_term ->> 'group') then
      ${invalid("the group isn't one of the quote's groups; set the groups first")}
    end if;
    if v_term ? 'pricing' and jsonb_typeof(v_term -> 'pricing') = 'object' then
      perform ${fn("quote_line_price")}(v_term -> 'pricing', v_quantity);
    end if;
    insert into ${t("lineTerms")} (${m("line")}, ${m("tenant")}, ${m("groupKey")}, ${m("billingMethod")}, ${m("pricing")}, ${m("continues")})
    values (v_line, v_row.${q("tenant")}, nullif(v_term ->> 'group', ''), coalesce(v_term ->> 'billingMethod', 'fixed'),
      case when jsonb_typeof(v_term -> 'pricing') = 'object' then v_term -> 'pricing' end, coalesce((v_term ->> 'continue')::boolean, true))
    on conflict (${m("line")}) do update set
      ${m("groupKey")} = case when v_term ? 'group' then excluded.${m("groupKey")} else ${t("lineTerms")}.${m("groupKey")} end,
      ${m("billingMethod")} = case when v_term ? 'billingMethod' then excluded.${m("billingMethod")} else ${t("lineTerms")}.${m("billingMethod")} end,
      ${m("pricing")} = case when v_term ? 'pricing' then excluded.${m("pricing")} else ${t("lineTerms")}.${m("pricing")} end,
      ${m("continues")} = case when v_term ? 'continue' then excluded.${m("continues")} else ${t("lineTerms")}.${m("continues")} end;
    if v_term ? 'pricing' and jsonb_typeof(v_term -> 'pricing') = 'object' then
      update ${t("lines")} ql set ${l("unitAmount")} = ${fn("quote_line_price")}(v_term -> 'pricing', v_quantity)
        where ql.${l("id")} = v_line;
    end if;
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('updated', v_count);
end;
$$;
${userGrant(`${fn("set_quote_line_terms")}(uuid, jsonb)`)}

-- The lines a customer sees: lines of a group with hide_detail collapse into
-- one line named after the group, quantity 1, with the group's net total.
-- lines is a quote's line list (as the quote reads return it), matched to the
-- terms by position. Without hidden groups the list is returned as it is.
create or replace function ${fn("quote_hide_group_detail")}(quote uuid, lines jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with src as (
    select e.value, e.ordinality, gr.${g("key")} as group_key, gr.${g("title")} as title, gr.${g("position")} as group_position
    from jsonb_array_elements(quote_hide_group_detail.lines) with ordinality e
    left join ${t("lines")} ql on ql.${l("parent")} = quote_hide_group_detail.quote and ql.${l("position")} = (e.value ->> 'position')::integer
    left join ${t("lineTerms")} tt on tt.${m("line")} = ql.${l("id")}
    left join ${t("lineGroups")} gr on gr.${g("quote")} = quote_hide_group_detail.quote and gr.${g("key")} = tt.${m("groupKey")} and gr.${g("hideDetail")}
  ), shown as (
    select s.ordinality, s.value from src s where s.group_key is null
    union all
    select min(s.ordinality), jsonb_build_object('position', min((s.value ->> 'position')::integer), 'description', min(s.title), 'quantity', 1,
      'unitAmount', sum(round((s.value ->> 'quantity')::numeric * (s.value ->> 'unitAmount')::numeric * (10000 - coalesce((s.value ->> 'discountBps')::numeric, 0)) / 10000.0))::bigint::text,
      'discountBps', 0, 'taxRateBps', case when count(distinct coalesce(s.value ->> 'taxRateBps', '0')) = 1 then min(coalesce((s.value ->> 'taxRateBps')::integer, 0)) end,
      'group', s.group_key)
    from src s where s.group_key is not null group by s.group_key
  )
  select coalesce(jsonb_agg(x.value order by x.ordinality), '[]'::jsonb) from shown x;
$$;
revoke execute on function ${fn("quote_hide_group_detail")}(uuid, jsonb) from public, anon, authenticated;

-- The terms of a quote's lines and its groups, for staff who can read it.
create or replace function ${fn("get_quote_line_terms")}(quote uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${t("quotes")};
begin
  select * into v_row from ${t("quotes")} x where x.${q("id")} = get_quote_line_terms.quote and ${editable("x", n.read)};
  if v_row.${q("id")} is null then
    ${fail("QUOTE_NOT_FOUND", "no such quote you can read", "P0002")}
  end if;
  return jsonb_build_object(
    'groups', coalesce((select jsonb_agg(jsonb_build_object('key', gr.${g("key")}, 'title', gr.${g("title")}, 'hideDetail', gr.${g("hideDetail")}) order by gr.${g("position")}) from ${t("lineGroups")} gr where gr.${g("quote")} = v_row.${q("id")}), '[]'::jsonb),
    'lines', coalesce((select jsonb_agg(jsonb_build_object('position', ql.${l("position")}, 'group', tt.${m("groupKey")}, 'billingMethod', coalesce(tt.${m("billingMethod")}, 'fixed'), 'pricing', tt.${m("pricing")}, 'continue', coalesce(tt.${m("continues")}, true), 'net', ${net}::text) order by ql.${l("position")})
      from ${t("lines")} ql left join ${t("lineTerms")} tt on tt.${m("line")} = ql.${l("id")} where ql.${l("parent")} = v_row.${q("id")}), '[]'::jsonb));
end;
$$;
${userGrant(`${fn("get_quote_line_terms")}(uuid)`)}

-- After acceptance, the staff member picks which lines continue to an order
-- or an invoice: positions lists them, every other line stops. The quote must
-- be accepted. The lines still open to a choice are those quote_continuing_lines returns.
create or replace function ${fn("choose_quote_continuation")}(quote uuid, positions jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("quotes")};
begin
  select * into v_row from ${t("quotes")} x where x.${q("id")} = choose_quote_continuation.quote and ${editable("x")} for update;
  if v_row.${q("id")} is null then
    ${notFound}
  end if;
  if ${k.st(`v_row.${q("status")}`, ["accepted"], true)} then
    ${fail("QUOTE_NOT_ACCEPTED", "choose what continues once the quote is accepted", "55000")}
  end if;
  if jsonb_typeof(choose_quote_continuation.positions) is distinct from 'array' or exists (
    select 1 from jsonb_array_elements(choose_quote_continuation.positions) e
    where jsonb_typeof(e.value) <> 'number' or not exists (
      select 1 from ${t("lines")} ql where ql.${l("parent")} = v_row.${q("id")} and ql.${l("position")} = (e.value #>> '{}')::integer
    )
  ) then
    ${invalid("positions lists positions of the quote's lines")}
  end if;
  insert into ${t("lineTerms")} (${m("line")}, ${m("tenant")}, ${m("continues")})
  select ql.${l("id")}, v_row.${q("tenant")}, ql.${l("position")} in (select (e.value #>> '{}')::integer from jsonb_array_elements(choose_quote_continuation.positions) e)
  from ${t("lines")} ql where ql.${l("parent")} = v_row.${q("id")}
  on conflict (${m("line")}) do update set ${m("continues")} = excluded.${m("continues")};
  return ${fn("quote_continuing_lines")}(v_row.${q("id")});
end;
$$;
${userGrant(`${fn("choose_quote_continuation")}(uuid, jsonb)`)}

-- The lines that continue to an order or an invoice: those not stopped by
-- choose_quote_continuation (all of them before a choice), with their billing
-- method, in position order.
create or replace function ${fn("quote_continuing_lines")}(quote uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${t("quotes")};
begin
  select * into v_row from ${t("quotes")} x where x.${q("id")} = quote_continuing_lines.quote and ${editable("x", n.read)};
  if v_row.${q("id")} is null then
    ${fail("QUOTE_NOT_FOUND", "no such quote you can read", "P0002")}
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('position', ql.${l("position")}, 'description', ql.${l("description")}, 'quantity', ql.${l("quantity")}, 'unitAmount', ql.${l("unitAmount")}::text, 'billingMethod', coalesce(tt.${m("billingMethod")}, 'fixed')) order by ql.${l("position")})
    from ${t("lines")} ql left join ${t("lineTerms")} tt on tt.${m("line")} = ql.${l("id")}
    where ql.${l("parent")} = v_row.${q("id")} and coalesce(tt.${m("continues")}, true)), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("quote_continuing_lines")}(uuid)`)}
`;
}
