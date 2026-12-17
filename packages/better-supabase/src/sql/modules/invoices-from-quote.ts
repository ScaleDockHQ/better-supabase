import type { BlockSqlContext } from "../context.ts";
import type { InvoiceNames } from "./invoices-names.ts";

import { sqlString } from "../../core/template.ts";
import { tryColumnType } from "../column-type.ts";
import { isDocumentType, storedType } from "../document-type.ts";
import { carriedLineValues } from "../line-items-carried-sql.ts";
import { discountOn } from "../line-items-pricing-sql.ts";
import {
  countedLine,
  declared,
  fixedTax,
  lineAmount,
  lineColumn,
  lineDiscount,
  lineExtraColumns,
} from "../line-items-sql.ts";
import { flowLinesOf } from "../links.ts";
import { fail, userGrant } from "../shared.ts";
import { linked } from "./banking-sql.ts";
import { quoteParty, quotePartyType } from "./quotes-kit.ts";
import { continuingLine } from "./quotes-line-terms.ts";
import { quoteVariantGuard } from "./quotes-variants.ts";

/** The sales line columns a quote's lines hand to the invoice. */
const SALES_KEYS: readonly string[] = [
  "discountAmount",
  "taxCodeId",
  "unitCost",
  "costSource",
  "locationId",
  "binId",
  "billingParty",
  "billingPartyId",
  "billingAccountId",
];

/** The invoice helpers `invoice_from_quote` shares with the other functions. */
export interface InvoiceKit {
  readonly has: (logical: string) => boolean;
  readonly row: (alias: string) => string;
  readonly refuse: (
    supported: boolean,
    given: string,
    thing: string,
    what: string,
  ) => string;
  readonly st: (
    value: string,
    labels: readonly string[],
    negate?: boolean,
  ) => string;
  readonly kd: (
    value: string,
    labels: readonly string[],
    negate?: boolean,
  ) => string;
  readonly origin: "pair" | "fixed" | undefined;
  readonly company: boolean;
  readonly contact: boolean;
}

/**
 * `invoice_from_quote`: a deposit invoice for a share or an amount of an
 * accepted quote, or the final invoice less the deposits issued. Empty without
 * the quotes module.
 */
export function invoiceFromQuote(
  ctx: BlockSqlContext,
  n: InvoiceNames,
  k: InvoiceKit,
): string {
  const quotes = ctx.installed("quotes") ? ctx.of("quotes") : undefined;

  if (quotes === undefined) {
    return "";
  }

  const { fn, t } = n;
  const i = (column: string): string => n.c("invoices", column);
  const { has, row, refuse, st, kd, origin, company, contact } = k;
  const q = (column: string): string => quotes.col("quotes", column);
  const ql = (column: string): string => quotes.col("lines", column);
  const quoteType = storedType(quotes, "quotes", "quote");

  // The final invoice takes the quote's lines in full; a deposit takes none.
  const linesOn = origin !== undefined && flowLinesOf(ctx, quotes);
  const kind = n.depositKind;
  const bpsDeposits = kind !== undefined || has("depositBps");
  const amountDeposits = kind !== undefined || has("depositAmount");

  // How a deposit invoice is told from the final one: its kind
  // (options.depositKind), else its deposit columns.
  const markers = ["depositBps", "depositAmount"].filter(has);

  const deposits = kind !== undefined || markers.length > 0;

  const isDeposit = (alias: string): string =>
    kind === undefined
      ? markers
          .map((column) => `${alias}.${i(column)} is not null`)
          .join(" or ")
      : `${alias}.${i("kind")}::text = ${sqlString(kind)}`;

  const notDeposit = (alias: string): string =>
    kind === undefined
      ? markers.map((column) => `${alias}.${i(column)} is null and `).join("")
      : `${alias}.${i("kind")}::text <> ${sqlString(kind)} and `;

  const originIs = (alias: string): string =>
    `${origin === "pair" ? `${isDocumentType(`${alias}.${i("originType")}`, quoteType)} and ` : ""}${alias}.${i("originId")}::text = v_quote.${q("id")}::text`;

  const inclusive =
    has("pricesIncludeTax") && quotes.has("quotes", "pricesIncludeTax")
      ? `v_quote.${q("pricesIncludeTax")}`
      : "false";

  // What a deposit is a share of: the amount the prices are given in.
  const base = (alias: string): string =>
    `case when ${inclusive} then ${alias}.${q("total")} else ${alias}.${q("subtotal")} end`;

  const blendedRate = `case when v_quote.${q("subtotal")} = 0 then 0 else round(v_quote.${q("taxTotal")} * 10000.0 / v_quote.${q("subtotal")})::integer end`;

  const taxLines = quotes.hasTable("taxLines")
    ? (column: string): string => quotes.col("taxLines", column)
    : undefined;

  // The line and header extra columns both tables have, by name.
  const invoiceLineExtras = new Set(n.lineExtras.map((extra) => extra.name));

  const lineFields = lineExtraColumns(quotes).filter((extra) =>
    invoiceLineExtras.has(extra.name),
  );

  const copiedField = (name: string, ident: string): string => {
    const map = Object.entries(n.quoteLineValues[name] ?? {});

    const text =
      map.length === 0
        ? `x.${ident}::text`
        : `case x.${ident}::text ${map.map(([from, to]) => `when ${sqlString(from)} then ${sqlString(to)}`).join(" ")} else x.${ident}::text end`;

    const value = map.length === 0 ? `x.${ident}` : text;

    return `case when x.${ident} is null or ${tryColumnType(t("lines"), name, text)} is not null then jsonb_build_object(${sqlString(name)}, ${value}) else '{}'::jsonb end`;
  };

  const carried = carriedLineValues(quotes, "lines", "x", {
    has: (column) => declared(ctx, "lines", column),
    table: t("lines"),
    extras: n.lineExtras,
    values: n.quoteLineValues,
  });

  const copiedFields = [
    ...lineFields.map((extra) => copiedField(extra.name, extra.ident)),
    ...carried.fields,
  ];

  const lineFieldsSql =
    copiedFields.length === 0 ? "" : `, 'fields', ${copiedFields.join(" || ")}`;

  const lineKeysSql = carried.keys.map((key) => ` || ${key}`).join("");

  const depositFields =
    Object.keys(n.depositLine.fields).length === 0
      ? ""
      : `, 'fields', ${sqlString(JSON.stringify(n.depositLine.fields))}::jsonb`;

  const depositDescription = `coalesce(nullif(trim(invoice_from_quote.deposit_description), ''), ${sqlString(n.depositLine.description)})`;

  const product = declared(quotes, "lines", "productType")
    ? `case when ${lineColumn(quotes, "lines", "x", "productType")} is null then null else jsonb_build_object('type', ${lineColumn(quotes, "lines", "x", "productType")}, 'id', ${lineColumn(quotes, "lines", "x", "productId")}) end`
    : declared(quotes, "lines", "productId") &&
        !declared(ctx, "lines", "productType")
      ? `case when x.${ql("productId")} is null then null else jsonb_build_object('type', null, 'id', x.${ql("productId")}::text) end`
      : "null";

  const invoiceExtras = new Set(n.extras.map((extra) => extra.name));

  const headerFields = quotes
    .extraColumns("quotes", ["lines", "token", "fields"])
    .filter((extra) => invoiceExtras.has(extra.name));

  const headerFieldsSql =
    headerFields.length === 0
      ? ""
      : ` || jsonb_build_object(${headerFields.map((extra) => `${sqlString(extra.name)}, v_quote.${extra.ident}`).join(", ")})`;

  // The document discount as one line per tax rate, its share of
  // each, so the invoice counts the tax the quote counted.
  const discountLines =
    taxLines !== undefined && quotes.has("taxLines", "discount")
      ? `
    select v_lines || coalesce(jsonb_agg(jsonb_build_object('description', 'Discount', 'quantity', 1, 'unitAmount', (-x.${taxLines("discount")})::text,
        'taxRateBps', x.${taxLines("taxRateBps")}, 'taxCode', ${quotes.has("taxLines", "taxCode") ? `x.${taxLines("taxCode")}` : "null"}) order by x.${taxLines("taxRateBps")}), '[]'::jsonb)
      into v_lines
    from ${quotes.table("taxLines")} x where x.${taxLines("parent")} = v_quote.${q("id")} and x.${taxLines("discount")} <> 0;`
      : "";

  // The quote's document discount kept on the invoice's header, when
  // the invoices table has a column for each part the quote has.
  const quoteDiscounts = ["discountBps", "discountAmount"].filter((column) =>
    quotes.has("quotes", column),
  );

  const headerDiscount = quoteDiscounts.length > 0 && quoteDiscounts.every(has);

  // With a fixed tax column, a deduction keeps the tax its deposit charged and
  // a deposit invoice charges exactly the amount asked for.
  const fixed = fixedTax(ctx, "lines", "x") !== undefined;

  const live = (alias: string): string =>
    `${has("archivedAt") ? `${alias}.${i("archivedAt")} is null and ` : ""}not (${alias}.${i("total")} > 0 and ${alias}.${i("creditedTotal")} >= ${alias}.${i("total")})`;

  const issuedDeposits = (alias: string): string =>
    `${originIs(alias)} and ${isDeposit(alias) === "" ? "false" : `(${isDeposit(alias)})`} and ${st(`${alias}.${i("status")}`, ["draft", "void"], true)} and ${live(alias)}`;

  // With the block's totals and deposits to deduct, a header discount
  // would also take its share off the deductions, so the discount
  // stays as lines then.
  const discount = headerDiscount
    ? `
    if ${n.appTotals || !deposits || fixed ? "true" : `not exists (select 1 from ${t("invoices")} d where ${issuedDeposits("d")})`} then
      v_header := jsonb_build_object(${quoteDiscounts.map((column) => `${sqlString(column)}, v_quote.${q(column)}${column === "discountAmount" ? "::text" : ""}`).join(", ")});
    else${discountLines === "" ? "\n      null;" : discountLines.replaceAll("\n", "\n  ")}
    end if;`
    : discountLines;

  const tax = linked(ctx, "tax");

  // The taxable amount and tax per rate of invoice `id`, times `sign`, as the
  // invoice itself counts them: its tax lines once issued with the tax block,
  // otherwise the block's breakdown of its lines (invoice_totals_by_rate), the
  // one its totals come from. So a deduction is the deposit's own breakdown.
  const perRate = (id: string, sign: string): string => {
    const counted = `select (g ->> 'rate')::integer as rate, ${sign} * sum((g ->> 'net')::bigint) as net, ${sign} * sum((g ->> 'tax')::bigint) as tax
        from jsonb_array_elements(${fn("invoice_totals_by_rate")}(${id}) -> 'groups') g
        group by 1`;

    if (tax === undefined) {
      return counted;
    }

    const tl = (column: string): string => tax.col("invoiceTaxLines", column);
    const stored = `from ${tax.table("invoiceTaxLines")} tl where tl.${tl("parent")} = ${id}`;

    return `select tl.${tl("taxRateBps")} as rate, ${sign} * sum(tl.${tl("net")}) as net, ${sign} * sum(tl.${tl("tax")}) as tax
        ${stored}
        group by 1
        union all
        select w.rate, w.net, w.tax from (${counted}) w where not exists (select 1 ${stored})`;
  };

  // With the app's totals, the block can't count them the app's way (a VAT
  // regime, its own rounding), so a deduction adds up to the subtotal and tax
  // the invoice stores, split over its rates in proportion to its breakdown,
  // each rate taking the rounding of the ones before it.
  const split = n.appTotals && has("subtotal") && has("taxTotal");

  const rates = (id: string, sign: string): string => {
    if (!split) {
      return perRate(id, sign);
    }

    const part = (
      total: string,
      weight: string,
      running: string,
      all: string,
    ): string =>
      `case when s.${all} <> 0 then round(h.${total} * s.${running} / s.${all}) - round(h.${total} * (s.${running} - s.${weight}) / s.${all}) when s.last then h.${total} else 0 end`;

    return `select s.rate, ${sign} * ${part("net", "net", "net_run", "nets")} as net, ${sign} * ${part("tax", "weight", "tax_run", "taxes")} as tax
        from (
          select w.rate, w.net, w.weight, sum(w.net) over (order by w.rate) as net_run, sum(w.net) over () as nets,
            sum(w.weight) over (order by w.rate) as tax_run, sum(w.weight) over () as taxes,
            row_number() over (order by w.rate desc) = 1 as last
          from (select v.rate, v.net::numeric as net, (case when sum(v.tax) over () <> 0 then v.tax else v.net end)::numeric as weight
            from (${perRate(id, "1")}) v) w
        ) s
        cross join (select x.${i("subtotal")} as net, x.${i("taxTotal")} as tax from ${t("invoices")} x where x.${i("id")} = ${id}) h`;
  };

  const issuedOn = has("issuedOn")
    ? `to_char(d.${i("issuedOn")}, 'YYYY-MM-DD')`
    : "null::text";

  // One line per deposit and rate, its taxable amount and tax less those of
  // its credit notes, priced as the final invoice prices. With a fixed tax
  // column the line keeps the deposit's tax, and a rate the deductions take
  // below zero is refused; without one the final invoice counts the tax again.
  const deductions = `
    with deposits as (
      select d.${i("id")} as id, d.${i("identifier")} as identifier, ${issuedOn} as issued
      from ${t("invoices")} d where ${issuedDeposits("d")}
    ), amounts as (
      select e.id as deposit, y.rate, sum(y.net)::bigint as net, sum(y.tax)::bigint as tax
      from deposits e
      cross join lateral (
        ${rates("e.id", "1")}
        union all
        select k.rate, k.net, k.tax
        from ${t("invoices")} c
        cross join lateral (${rates(`c.${i("id")}`, "-1")}) k
        where c.${i("original")} = e.id and ${kd(`c.${i("kind")}`, ["credit_note"])} and ${st(`c.${i("status")}`, ["draft", "void"], true)}
      ) y
      group by 1, 2
    )
    select v_lines || coalesce(jsonb_agg(jsonb_build_object('description', replace(replace(${depositDescription}, '{identifier}', coalesce(e.identifier, '')), '{date}', coalesce(e.issued, '')), 'quantity', 1,
        'unitAmount', (-(case when ${inclusive} then a.net + a.tax else a.net end))::text, 'taxRateBps', a.rate${fixed ? ", 'fixedTax', (-a.tax)::text" : ""}${depositFields}) order by e.identifier, a.rate), '[]'::jsonb)
      into v_lines
    from amounts a join deposits e on e.id = a.deposit
    where a.net <> 0 or a.tax <> 0;${
      fixed
        ? `
    if exists (
      with x as (
        select coalesce((l.value ->> 'taxRateBps')::integer, 0) as rate, l.value ->> 'fixedTax' is not null as fixed,
          round(coalesce((l.value ->> 'quantity')::numeric, 1) * (l.value ->> 'unitAmount')::bigint) as amount,
          coalesce((l.value ->> 'discountBps')::integer, 0) as bps, coalesce((l.value ->> 'discountAmount')::bigint, 0) as off
        from jsonb_array_elements(v_lines) l
      ), y as (
        select x.rate, x.fixed, x.amount - ${discountOn("x.amount", "x.bps", "x.off")} as net from x
      ), g as (
        select y.rate, coalesce(sum(y.net) filter (where not y.fixed), 0) as base, coalesce(sum(y.net) filter (where y.fixed), 0) as deducted from y group by 1
      ), s as (
        select sum(g.base) as total from g
      )
      select 1 from g, s
      where g.base + g.deducted - case when s.total > 0 then least(s.total, round(s.total * ${headerDiscount ? "coalesce((v_header ->> 'discountBps')::integer, 0)" : "0"} / 10000.0) + ${headerDiscount ? "coalesce((v_header ->> 'discountAmount')::bigint, 0)" : "0"}) * g.base / s.total else 0 end < 0
    ) then
      ${fail("INVOICE_DEPOSIT_EXCEEDS_RATE", "the deposits deducted exceed what the quote charges at a tax rate", "22023")}
    end if;`
        : ""
    }`;

  // What the quote charges per tax rate, the weights a deposit is split by.
  const weights =
    taxLines !== undefined && quotes.has("taxLines", "gross")
      ? `select x.${taxLines("taxRateBps")} as rate, sum(x.${taxLines("gross")})::numeric as weight
          from ${quotes.table("taxLines")} x where x.${taxLines("parent")} = v_quote.${q("id")} group by 1`
      : `select ${lineColumn(quotes, "lines", "x", "taxRateBps")} as rate, sum((${lineAmount(quotes, "lines", "x")} - ${lineDiscount(quotes, "lines", "x", lineAmount(quotes, "lines", "x"), declared(quotes, "lines", "discountBps") ? lineColumn(quotes, "lines", "x", "discountBps") : null)}) * case when ${inclusive} then 1 else 10000.0 + ${lineColumn(quotes, "lines", "x", "taxRateBps")} end)::numeric as weight
          from ${quotes.table("lines")} x where x.${ql("parent")} = v_quote.${q("id")} and ${countedLine(quotes, "lines", "x")} and ${continuingLine(quotes, "x")} group by 1`;

  // A deposit of `gross`, tax included, split over the quote's tax rates in
  // proportion by the largest remainder, so the parts add up to it exactly.
  // Each part's tax is counted out of it and kept as its fixed tax.
  const depositParts = (description: string, gross: string): string => `
    with w as (
      select r.rate, r.weight from (${weights}) r where r.weight > 0
    ), e as (
      select w.rate, ${gross}::numeric * w.weight / sum(w.weight) over () as exact from w
    ), f as (
      select e.rate, floor(e.exact)::bigint as part, e.exact - floor(e.exact) as rest from e
    ), r as (
      select f.rate, f.part + case when row_number() over (order by f.rest desc, f.rate) <= ${gross} - sum(f.part) over () then 1 else 0 end as gross from f
    ), p as (
      select r.rate, r.gross, round(r.gross * r.rate / (10000.0 + r.rate))::bigint as tax from r
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'description', ${description},
      'quantity', 1,
      'unitAmount', (case when ${inclusive} then p.gross else p.gross - p.tax end)::text,
      'taxRateBps', p.rate, 'fixedTax', p.tax::text${depositFields}) order by p.rate), '[]'::jsonb)
      into v_lines
    from p where p.gross <> 0;
    if jsonb_array_length(v_lines) = 0 then
      v_lines := jsonb_build_array(jsonb_build_object('description', ${description}, 'quantity', 1, 'unitAmount', (${gross})::text, 'taxRateBps', 0${depositFields}));
    end if;`;

  const party = (kind: "company" | "contact"): string =>
    (kind === "company" ? company : contact) &&
    quoteParty(quotes, kind) !== undefined
      ? `case when v_quote.${q(`${kind}Id`)} is null then null else jsonb_build_object('type', ${quotePartyType(quotes, kind, "v_quote.")}, 'id', v_quote.${q(`${kind}Id`)}) end`
      : "null";

  const create = `${fn("create_invoice")}(v_quote.${q("tenant")}, jsonb_build_object(
    'title', v_quote.${q("title")}, 'currency', v_quote.${q("currency")}, 'depositBps', ${has("depositBps") ? "invoice_from_quote.deposit_bps" : "null"},${has("depositAmount") ? " 'depositAmount', invoice_from_quote.deposit_amount::text," : ""}${has("pricesIncludeTax") ? ` 'pricesIncludeTax', ${inclusive},` : ""}
    'company', ${party("company")},
    'contact', ${party("contact")},
    'origin', jsonb_build_object('type', ${sqlString(quoteType.type)}, 'id', v_quote.${q("id")}::text)${linesOn ? " || case when v_taken is null then '{}'::jsonb else jsonb_build_object('lines', v_taken) end" : ""})${headerDiscount ? " || v_header" : ""}${headerFieldsSql}, v_lines)`;

  const amountLine = amountDeposits
    ? fixed
      ? `
  elsif invoice_from_quote.deposit_amount is not null then${depositParts(`'Deposit of ' || v_quote.${q("identifier")}`, "invoice_from_quote.deposit_amount")}`
      : `
  elsif invoice_from_quote.deposit_amount is not null then
    v_lines := jsonb_build_array(jsonb_build_object(
      'description', 'Deposit of ' || v_quote.${q("identifier")},
      'quantity', 1,
      'unitAmount', (case when ${inclusive} or v_quote.${q("total")} = 0 then invoice_from_quote.deposit_amount
        else round(invoice_from_quote.deposit_amount::numeric * v_quote.${q("subtotal")} / v_quote.${q("total")})::bigint end)::text,
      'taxRateBps', ${blendedRate}${depositFields}));`
    : "";

  const taken = linesOn
    ? `
    select jsonb_agg(jsonb_build_object('sourceLineId', x.${ql("id")}, 'quantity', x.${ql("quantity")}) order by x.${ql("position")}) into v_taken
    from ${quotes.table("lines")} x where x.${ql("parent")} = v_quote.${q("id")} and ${countedLine(quotes, "lines", "x")} and ${continuingLine(quotes, "x")} and x.${ql("quantity")} > 0;`
    : "";

  const body = (): string => `
  if invoice_from_quote.deposit_bps is null${amountDeposits ? " and invoice_from_quote.deposit_amount is null" : ""} then
    select * into v_row from ${t("invoices")} x
    where ${originIs("x")}
      and ${notDeposit("x")}${st(`x.${i("status")}`, ["void"], true)} and ${kd(`x.${i("kind")}`, ["invoice"])} and ${live("x")}
    limit 1;
    if v_row.${i("id")} is not null then
      return ${row("v_row")};
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('description', x.${ql("description")}, 'quantity', x.${ql("quantity")}${declared(quotes, "lines", "periods") ? ` * coalesce(x.${ql("periods")}, 1)` : ""}, 'unitAmount', x.${ql("unitAmount")}::text,
        'discountBps', ${lineColumn(quotes, "lines", "x", "discountBps")}, 'taxRateBps', ${lineColumn(quotes, "lines", "x", "taxRateBps")}, 'taxCode', ${lineColumn(quotes, "lines", "x", "taxCode")},
        ${SALES_KEYS.map((key) => `${sqlString(key)}, ${lineColumn(quotes, "lines", "x", key)}`).join(", ")},
        'product', ${product}${lineFieldsSql}
      )${lineKeysSql} order by x.${ql("position")}), '[]'::jsonb) into v_lines
    from ${quotes.table("lines")} x where x.${ql("parent")} = v_quote.${q("id")} and ${countedLine(quotes, "lines", "x")} and ${continuingLine(quotes, "x")};${taken}${discount}${deposits ? deductions : ""}${amountLine}
  else${
    fixed
      ? depositParts(
          `'Deposit ' || (invoice_from_quote.deposit_bps / 100.0)::text || '% of ' || v_quote.${q("identifier")}`,
          `round(v_quote.${q("total")}::numeric * invoice_from_quote.deposit_bps / 10000)::bigint`,
        )
      : `
    v_lines := jsonb_build_array(jsonb_build_object(
      'description', 'Deposit ' || (invoice_from_quote.deposit_bps / 100.0)::text || '% of ' || v_quote.${q("identifier")},
      'quantity', 1,
      'unitAmount', round(${base("v_quote")}::numeric * invoice_from_quote.deposit_bps / 10000)::bigint::text,
      'taxRateBps', ${blendedRate}${depositFields}));`
  }
  end if;
  v_row := null;${
    kind === undefined
      ? `
  return ${create};`
      : `
  v_made := ${create};
  if invoice_from_quote.deposit_bps is not null or invoice_from_quote.deposit_amount is not null then
    update ${t("invoices")} x set ${i("kind")} = ${ctx.cast("invoices", "kind", sqlString(kind))} where x.${i("id")} = (v_made ->> 'id')::uuid;
    return (select ${row("x")} from ${t("invoices")} x where x.${i("id")} = (v_made ->> 'id')::uuid);
  end if;
  return v_made;`
  }`;

  return `
-- An invoice from an accepted quote. With deposit_bps (2000 for 20%) it is
-- a deposit invoice for that share of the quote${amountDeposits ? ", and with deposit_amount\n-- one for that amount, tax included" : ""}; without, the full invoice,
-- which subtracts the deposits already issued, one line per deposit and tax
-- rate described by deposit_description ({identifier} is the deposit's,
-- {date} its issue date), and is made once per quote. A deduction is the
-- deposit's own breakdown per rate, less its credit notes: its tax lines, else
-- what invoice_totals_by_rate counts${split ? ", scaled to the subtotal and tax\n-- the deposit stores (the app keeps the totals)" : ""}.${headerDiscount ? "\n-- The quote's document discount stays on the invoice's header." : ""}${
    fixed
      ? `
-- A deposit is split over the quote's tax rates with its tax fixed, so it
-- charges the amount asked for. A deduction keeps the tax the deposit charged
-- as its fixed tax and stays out of the document discount.
-- INVOICE_DEPOSIT_EXCEEDS_RATE when the deductions exceed a rate's amount.`
      : ""
  }
drop function if exists ${fn("invoice_from_quote")}(uuid, integer);
drop function if exists ${fn("invoice_from_quote")}(uuid, integer, bigint);
create or replace function ${fn("invoice_from_quote")}(quote uuid, deposit_bps integer, deposit_amount bigint default null, deposit_description text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quote ${quotes.table("quotes")};
  v_row ${t("invoices")};
  v_lines jsonb;${linesOn ? "\n  v_taken jsonb;" : ""}${headerDiscount ? "\n  v_header jsonb := '{}'::jsonb;" : ""}${kind === undefined ? "" : "\n  v_made jsonb;"}
begin
  select * into v_quote from ${quotes.table("quotes")} x where x.${q("id")} = invoice_from_quote.quote;
  if v_quote.${q("id")} is null or not (${n.service} or ${ctx.scope.can(`v_quote.${q("tenant")}`, n.create)}) then
    ${fail("INVOICE_ORIGIN_NOT_FOUND", "no such quote you can invoice", "P0002")}
  end if;
  if ${quotes.is("quotes", "status", `v_quote.${q("status")}`, ["accepted"], true)} then
    ${fail("INVOICE_QUOTE_NOT_ACCEPTED", "only an accepted quote is invoiced", "55000")}
  end if;${quoteVariantGuard(quotes, "v_quote", quotes.table("quotes"))}
  if invoice_from_quote.deposit_bps is not null and (invoice_from_quote.deposit_bps <= 0 or invoice_from_quote.deposit_bps >= 10000) then
    ${fail("INVOICE_DEPOSIT_INVALID", "a deposit is between 0 and 100 percent", "22023")}
  end if;
  if invoice_from_quote.deposit_bps is not null and invoice_from_quote.deposit_amount is not null then
    ${fail("INVOICE_DEPOSIT_INVALID", "a deposit is a share (deposit_bps) or an amount (deposit_amount), not both", "22023")}
  end if;
  if invoice_from_quote.deposit_amount is not null and (invoice_from_quote.deposit_amount <= 0 or invoice_from_quote.deposit_amount > v_quote.${q("total")}) then
    ${fail("INVOICE_DEPOSIT_INVALID", "a deposit amount is positive and at most the quote's total", "22023")}
  end if;${refuse(bpsDeposits, "invoice_from_quote.deposit_bps", "DEPOSIT", "deposit column")}${refuse(amountDeposits, "invoice_from_quote.deposit_amount", "DEPOSIT", "deposit amount column")}${
    origin === undefined
      ? `
  ${fail("INVOICE_ORIGIN_UNSUPPORTED", "this invoices table has no origin columns, so a quote can't be invoiced once", "22023")}`
      : body()
  }
end;
$$;
${userGrant(`${fn("invoice_from_quote")}(uuid, integer, bigint, text)`)}
`;
}
