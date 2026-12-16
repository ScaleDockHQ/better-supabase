import type { BlockSqlContext } from "../context.ts";
import type { OrdersNames } from "./orders-shared.ts";

import { sqlString } from "../../core/template.ts";
import { tryColumnType } from "../column-type.ts";
import { documentType, storedType } from "../document-type.ts";
import { carriedLineValues } from "../line-items-carried-sql.ts";
import {
  countedLine,
  declared,
  lineColumn,
  lineDiscount,
  lineExtraColumns,
} from "../line-items-sql.ts";
import { flowLinesOf, flowLink } from "../links.ts";
import { fail, insertExtraColumns, userGrant } from "../shared.ts";
import { variantTracked } from "./catalog-tracking.ts";
import {
  LINE_TYPES,
  externalOrderReturn,
  lineExtrasOf,
  quantityRule,
  quantityScale,
  quantityValid,
  staffOrderChecks,
  staffOrderInsert,
} from "./orders-fields.ts";
import { staffCreditSql, withCreditWarnings } from "./orders-procurement.ts";
import {
  asService,
  assignNumber,
  columns,
  guard,
  orderTemplatesOn,
  orderFields,
  orderPayload,
} from "./orders-shared.ts";
import { continuingLine } from "./quotes-line-terms.ts";
import { quoteVariantGuard } from "./quotes-variants.ts";

/** The document type an order's stock allocations carry. */
const DOCUMENT = "'order'";

/** Whether orders keep where a document order came from. */
function hasOrigin(ctx: BlockSqlContext): boolean {
  return ctx.has("orders", "originType") && ctx.has("orders", "originId");
}

/**
 * PL/pgSQL that allocates each tracked line of order `v_order` at the best
 * location (or `location`), keeping what isn't available on backorder. Declares
 * nothing; the function declares `v_line`, `v_allocation` and `v_claims`.
 */
export function allocateLines(ctx: BlockSqlContext, location: string): string {
  if (!ctx.installed("inventory")) {
    return "";
  }

  const inventory = ctx.of("inventory");
  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");
  const ol = columns(ctx, "orderLines");

  return `
  for v_line in
    select x.${ol("id")} as id, x.${ol("variant")} as variant, x.${ol("quantity")} as quantity, cv.${v("allowBackorder")} as backorder
    from ${ctx.table("orderLines")} x join ${catalog.table("variants")} cv on cv.${v("id")} = x.${ol("variant")}
    where x.${ol("order")} = v_order.id and ${variantTracked(catalog, "cv")}
    order by x.${ol("position")}
  loop
    ${asService(`v_allocation := ${inventory.fn("allocate_stock")}(v_order.tenant, v_line.variant, ${location}, v_line.quantity::numeric, ${DOCUMENT}, v_order.id::text, v_line.id::text, v_line.backorder);`)}
    update ${ctx.table("orderLines")} x set ${ol("location")} = (v_allocation ->> 'locationId')::uuid,
      ${ol("backordered")} = (v_allocation ->> 'backordered')::numeric > 0
    where x.${ol("id")} = v_line.id;
  end loop;`;
}

/**
 * PL/pgSQL that takes the stock of fulfillment `v_fulfillment` out through its
 * lines' allocations, with each fulfillment line's lot and serial detail. Lines
 * without an allocation (orders placed from a cart) took their stock at
 * payment.
 */
export function shipAllocations(ctx: BlockSqlContext): string {
  if (!ctx.installed("inventory")) {
    return "";
  }

  const inventory = ctx.of("inventory");
  const a = columns(inventory, "allocations");
  const fl = columns(ctx, "fulfillmentLines");

  const detail = ctx.has("fulfillmentLines", "detail")
    ? `z.${fl("detail")}`
    : "null::jsonb";

  return `
  for v_line in
    select y.${a("id")} as allocation, z.${fl("quantity")} as quantity, ${detail} as detail
    from ${ctx.table("fulfillmentLines")} z
    join ${inventory.table("allocations")} y on y.${a("tenant")} = v_order.tenant and y.${a("documentType")} = ${DOCUMENT}
      and y.${a("documentId")} = v_order.id::text and y.${a("line")} = z.${fl("line")}::text and y.${a("status")} = 'open'
    where z.${fl("fulfillment")} = v_fulfillment.id
  loop
    ${asService(`perform ${inventory.fn("fulfill_allocation")}(v_line.allocation, v_line.quantity::numeric, v_line.detail);`)}
  end loop;`;
}

/** PL/pgSQL that releases the open stock allocations of order `v_order`. */
export function releaseAllocations(ctx: BlockSqlContext): string {
  if (!ctx.installed("inventory")) {
    return "";
  }

  return `
  ${asService(`perform ${ctx.of("inventory").fn("release_allocations")}(v_order.tenant, ${DOCUMENT}, v_order.id::text);`)}`;
}

/**
 * Orders made from documents rather than carts: from lines staff enter and from
 * an accepted quote. They start confirmed, without a payment window, and hold
 * their stock through allocations with backorders (ADR 0127).
 */
export function documentFunctions(
  ctx: BlockSqlContext,
  names: OrdersNames,
): string {
  const { fn } = names;
  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");
  const p = columns(catalog, "products");
  const orders = ctx.table("orders");
  const o = columns(ctx, "orders");
  const ol = columns(ctx, "orderLines");
  const origin = hasOrigin(ctx);
  const email = ctx.has("orders", "email");
  const billing = ctx.has("orders", "billingAddress");
  const staff = staffOrderInsert(ctx);

  const line = (logical: string, value: string): readonly string[] =>
    ctx.has("orderLines", logical)
      ? [`, ${ol(logical)}`, `, ${value}`]
      : ["", ""];

  const lineFields = [
    line("unit", "nullif(e.l ->> 'unit', '')"),
    line("description", "nullif(e.l ->> 'description', '')"),
    line("lineType", "coalesce(nullif(e.l ->> 'lineType', ''), 'item')"),
  ];

  const extras = insertExtraColumns(
    ctx.table("orderLines"),
    lineExtrasOf(ctx),
    "coalesce(e.l -> 'fields', '{}'::jsonb)",
  );

  const lineInsert = {
    columns: `${lineFields.map(([c]) => c).join("")}${extras.columns}`,
    values: `${lineFields.map(([, v]) => v).join("")}${extras.values}`,
  };

  const kind = catalog.has("products", "kind")
    ? `cp.${p("kind")}`
    : "'physical'::text";

  const title = catalog.has("variants", "title")
    ? `concat_ws(' / ', cp.${p("title")}, nullif(cv.${v("title")}, ''))`
    : `cp.${p("title")}`;

  const amount = (value: string): string =>
    `case when coalesce(${value}, '') ~ '^[0-9]{1,18}$' then (${value})::bigint end`;

  const placed = ctx.record({
    type: "order.placed",
    payload: orderPayload("v_order", [
      ["number", "v_order.number"],
      ["customerId", "v_order.customer"],
      ["currency", "v_order.currency"],
      ["subtotal", "(p_attrs ->> 'subtotal')"],
      ["discountTotal", "(p_attrs ->> 'discountTotal')"],
      ["shippingTotal", "(p_attrs ->> 'shippingTotal')"],
      ["taxTotal", "(p_attrs ->> 'taxTotal')"],
      ["total", "v_order.total::text"],
      [
        "units",
        `(select coalesce(sum(l.${ol("quantity")}), 0)::text from ${ctx.table("orderLines")} l where l.${ol("order")} = v_order.id)`,
      ],
    ]),
    subject: "'orders/' || v_order.id::text",
    tenant: "v_order.tenant",
    audit: false,
    ...(orderTemplatesOn(ctx)
      ? { live: `v_order.${ctx.colName("orders", "template")} is null` }
      : {}),
  });

  const drafted = ctx.record({
    type: "order.drafted",
    payload: orderPayload("v_order", [
      ["number", "v_order.number"],
      ["customerId", "v_order.customer"],
      ["currency", "v_order.currency"],
      ["total", "v_order.total::text"],
      [
        "units",
        `(select coalesce(sum(l.${ol("quantity")}), 0)::text from ${ctx.table("orderLines")} l where l.${ol("order")} = v_order.id)`,
      ],
    ]),
    subject: "'orders/' || v_order.id::text",
    tenant: "v_order.tenant",
    audit: false,
    ...(orderTemplatesOn(ctx)
      ? { live: `v_order.${ctx.colName("orders", "template")} is null` }
      : {}),
  });

  const fromQuote = ctx.installed("quotes")
    ? quoteFunction(ctx, names)
    : noQuoteFunction(names);

  const credit = staffCreditSql(ctx, {
    customer: "nullif(p_attrs ->> 'customerId', '')::uuid",
    party: ctx.has("orders", "partyId")
      ? "nullif(p_attrs #>> '{party,id}', '')"
      : "null",
    tenant: "p_tenant",
    currency: "(p_attrs ->> 'currency')",
    amount: "(p_attrs ->> 'total')::bigint",
  });

  // A draft holds nothing and an order template places nothing, so neither
  // counts against the customer's credit until it becomes an order.
  const creditCheck =
    credit === ""
      ? ""
      : `
  if not coalesce((p_attrs ->> 'draft')::boolean, false)${orderTemplatesOn(ctx) ? " and nullif(p_attrs ->> 'templateId', '') is null" : ""} then${credit.replaceAll("\n", "\n  ")}
  end if;`;

  return `
-- Inserts a confirmed order with computed lines and totals, allocates its
-- stock and records order.placed. With p_attrs.draft the order is a draft:
-- it holds no stock and records order.drafted until confirm_draft_order.
-- p_attrs carries the totals as text and an optional origin; an order with the same origin is returned instead.
-- origin.lines are the source's lines the order takes, by position.
-- Internal: order_from_lines and order_from_quote check first.
create or replace function ${fn("order_from_document")}(p_tenant ${ctx.idType}, p_attrs jsonb, p_lines jsonb, p_location uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order record;
  v_line record;
  v_allocation jsonb;
  v_seq bigint;
  v_number text;
  v_id uuid;
  v_claims text;${credit === "" ? "" : "\n  v_warnings jsonb;"}
begin
  ${
    origin
      ? `if p_attrs -> 'origin' is not null then
    select x.${o("id")} into v_id from ${orders} x
    where x.${o("tenant")} = p_tenant and x.${o("originType")} in (p_attrs #>> '{origin,type}', coalesce(p_attrs #>> '{origin,was}', p_attrs #>> '{origin,type}')) and x.${o("originId")} = p_attrs #>> '{origin,id}'
      and ${ctx.is("orders", "status", `x.${o("status")}`, ["cancelled"], true)}
    limit 1;
    if v_id is not null then
      return ${fn("order_json")}(v_id) || jsonb_build_object('created', false);
    end if;
  end if;`
      : `if p_attrs -> 'origin' is not null then
    ${fail("ORDERS_ORIGIN_UNSUPPORTED", "this orders table has no origin columns, so a document can't be ordered once", "22023")}
  end if;`
  }${externalOrderReturn(ctx, names)}${creditCheck}
  ${assignNumber(ctx, "order", "p_tenant", { seq: "v_seq", number: "v_number" }, orderTemplatesOn(ctx) ? "nullif(p_attrs ->> 'templateId', '') is null" : undefined)}
  insert into ${orders} (${o("tenant")}, ${o("number")}, ${o("sequence")}, ${o("customer")}, ${email ? `${o("email")}, ` : ""}${o("status")}, ${o("currency")},
    ${o("subtotal")}, ${o("discountTotal")}, ${o("shippingTotal")}, ${o("taxTotal")}, ${o("total")}, ${o("taxInclusive")},
    ${o("shippingAddress")}${billing ? `, ${o("billingAddress")}` : ""}${origin ? `, ${o("originType")}, ${o("originId")}` : ""}${orderTemplatesOn(ctx) ? `, ${o("template")}${ctx.has("orders", "sourceTemplate") ? `, ${o("sourceTemplate")}` : ""}` : ""}${staff.columns})
  values (p_tenant, v_number, v_seq, nullif(p_attrs ->> 'customerId', '')::uuid, ${email ? "lower(nullif(trim(p_attrs ->> 'email'), '')), " : ""}case when coalesce((p_attrs ->> 'draft')::boolean, false) then ${ctx.value("orders", "status", "draft")} else ${ctx.value("orders", "status", "confirmed")} end, p_attrs ->> 'currency',
    (p_attrs ->> 'subtotal')::bigint, (p_attrs ->> 'discountTotal')::bigint, (p_attrs ->> 'shippingTotal')::bigint,
    (p_attrs ->> 'taxTotal')::bigint, (p_attrs ->> 'total')::bigint, coalesce((p_attrs ->> 'taxInclusive')::boolean, false),
    p_attrs -> 'shippingAddress'${billing ? ", p_attrs -> 'billingAddress'" : ""}${origin ? ", p_attrs #>> '{origin,type}', p_attrs #>> '{origin,id}'" : ""}${orderTemplatesOn(ctx) ? `, nullif(p_attrs ->> 'templateId', '')::uuid${ctx.has("orders", "sourceTemplate") ? ", nullif(p_attrs ->> 'sourceTemplateId', '')::uuid" : ""}` : ""}${staff.values})
  returning ${o("id")} into v_id;
  insert into ${ctx.table("orderLines")} (${ol("tenant")}, ${ol("order")}, ${ol("position")}, ${ol("variant")}, ${ol("product")}, ${ol("sku")}, ${ol("title")},
    ${ol("quantity")}, ${ol("unitAmount")}, ${ol("subtotal")}, ${ol("discount")}, ${ol("tax")}, ${ol("total")}, ${ol("requiresShipping")}${lineInsert.columns})
  select p_tenant, v_id, e.n, nullif(e.l ->> 'variantId', '')::uuid, nullif(e.l ->> 'productId', '')::uuid, e.l ->> 'sku', e.l ->> 'title',
    (e.l ->> 'quantity')::numeric, (e.l ->> 'unitAmount')::bigint, (e.l ->> 'subtotal')::bigint, (e.l ->> 'discount')::bigint,
    (e.l ->> 'tax')::bigint, (e.l ->> 'total')::bigint, (e.l ->> 'requiresShipping')::boolean${lineInsert.values}
  from jsonb_array_elements(p_lines) with ordinality as e(l, n);${
    origin
      ? `
  if p_attrs -> 'origin' is not null then
    ${flowLink(ctx, {
      tenant: "p_tenant",
      from: {
        type: "p_attrs #>> '{origin,type}'",
        id: "p_attrs #>> '{origin,id}'",
      },
      to: {
        type: sqlString(documentType(ctx, "orders", "order")),
        id: "v_id::text",
      },
      lines: `(select jsonb_agg(g.value || jsonb_build_object('targetLineId', y.${ol("id")}))
        from jsonb_array_elements(coalesce(p_attrs #> '{origin,lines}', '[]'::jsonb)) g(value)
        join ${ctx.table("orderLines")} y on y.${ol("order")} = v_id and y.${ol("position")} = (g.value ->> 'position')::integer)`,
      relation: true,
    })}
  end if;`
      : ""
  }
  select ${orderFields(ctx, "x")} into v_order from ${orders} x where x.${o("id")} = v_id;${orderTemplatesOn(ctx) ? `\n  if nullif(p_attrs ->> 'templateId', '') is null and not coalesce((p_attrs ->> 'draft')::boolean, false) then\n    ${allocateLines(ctx, "p_location")}\n  end if;` : `\n  if not coalesce((p_attrs ->> 'draft')::boolean, false) then${allocateLines(ctx, "p_location")}\n  end if;`}
  if coalesce((p_attrs ->> 'draft')::boolean, false) then
    ${drafted}
  else
    ${placed}
  end if;
  return ${withCreditWarnings(credit, `${fn("order_json")}(v_id) || jsonb_build_object('created', true)`)};
end;
$$;
revoke execute on function ${fn("order_from_document")}(${ctx.idType}, jsonb, jsonb, uuid) from public, anon, authenticated;

-- A confirmed order from lines staff enter, for sales that don't go through
-- a cart: phone, B2B and wholesale orders. lines: [{ variantId?, title?,
-- sku?, quantity, unitAmount?, discount?, tax? }]; a catalog line without a
-- unitAmount takes the variant's price. attrs: { currency, customerId?,
-- email?, shippingAddress?, billingAddress?, shippingTotal?, taxInclusive?,
-- locationId?, origin? { type, id } }. Amounts are minor units as text.
create or replace function ${fn("order_from_lines")}(tenant ${ctx.idType}, lines jsonb, attrs jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_attrs jsonb := coalesce(order_from_lines.attrs, '{}'::jsonb);
  v_currency text := v_attrs ->> 'currency';
  v_inclusive boolean := coalesce((v_attrs ->> 'taxInclusive')::boolean, false);
  v_shipping bigint := coalesce(${amount("v_attrs ->> 'shippingTotal'")}, 0);
  v_item record;
  v_lines jsonb := '[]';
  v_unit bigint;
  v_rule jsonb;
  v_disc bigint;
  v_subtotal bigint := 0;
  v_discount bigint := 0;
  v_tax bigint := 0;
  v_order_discount bigint;
begin
  ${guard(names.scope, names.manage, "order_from_lines.tenant")}
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    ${fail("ORDERS_CURRENCY_INVALID", "attrs.currency is an ISO 4217 code", "22023")}
  end if;
  if jsonb_typeof(order_from_lines.lines) is distinct from 'array' or jsonb_array_length(order_from_lines.lines) = 0 then
    ${fail("ORDERS_LINES_INVALID", "lines is a non-empty list", "22023")}
  end if;
  if (v_attrs ? 'shippingTotal' and ${amount("v_attrs ->> 'shippingTotal'")} is null) then
    ${fail("ORDERS_AMOUNT_INVALID", "amounts are minor units of zero or more", "22023")}
  end if;${staffOrderChecks(ctx)}
  v_order_discount := coalesce(${amount("v_attrs ->> 'orderDiscount'")}, 0);
  for v_item in
    select e as raw, nullif(e ->> 'variantId', '')::uuid as variant, e ->> 'quantity' as quantity,
      cv.${v("id")} as found, cv.${v("tenant")} as variant_tenant, cv.${v("sku")} as sku, ${title} as title, cp.${p("id")} as product, ${kind} as kind
    from jsonb_array_elements(order_from_lines.lines) e
    left join ${catalog.table("variants")} cv on cv.${v("id")} = nullif(e ->> 'variantId', '')::uuid
    left join ${catalog.table("products")} cp on cp.${p("id")} = cv.${v("product")}
  loop
    if not ${quantityValid(ctx, "v_item.quantity")} then
      ${fail("ORDERS_QUANTITY_INVALID", quantityRule(ctx), "22023")}
    end if;
    if coalesce(v_item.raw ->> 'lineType', 'item') not in (${LINE_TYPES.map(sqlString).join(", ")}) then
      ${fail("ORDERS_LINES_INVALID", `a line's lineType is one of ${LINE_TYPES.join(", ")}`, "22023")}
    end if;
    if v_item.variant is not null and (v_item.found is null or v_item.variant_tenant <> order_from_lines.tenant) then
      ${fail("ORDERS_VARIANT_NOT_FOUND", "a line's variant isn't in this organization", "P0002")}
    end if;
    if v_item.variant is null and coalesce(v_item.raw ->> 'title', '') = '' then
      ${fail("ORDERS_LINES_INVALID", "a line without a variant needs a title", "22023")}
    end if;
    if (v_item.raw ? 'unitAmount' and ${amount("v_item.raw ->> 'unitAmount'")} is null)
      or (v_item.raw ? 'discount' and ${amount("v_item.raw ->> 'discount'")} is null)
      or (v_item.raw ? 'tax' and ${amount("v_item.raw ->> 'tax'")} is null) then
      ${fail("ORDERS_AMOUNT_INVALID", "amounts are minor units of zero or more", "22023")}
    end if;
    v_rule := null;
    ${
      ctx.flag("discountMatrix", false) && catalog.hasTable("discountRules")
        ? `if v_item.variant is not null then
      v_rule := ${catalog.fn("resolve_line_discount")}(order_from_lines.tenant, nullif(v_attrs ->> 'customerId', ''), v_item.variant, v_item.quantity::numeric, current_date, v_currency);
    end if;`
        : ""
    }
    v_unit := coalesce(${amount("v_item.raw ->> 'unitAmount'")}, (v_rule ->> 'fixedPrice')::bigint,
      case when v_item.variant is not null then (${catalog.fn("variant_price")}(v_item.variant, v_currency, null, null) ->> 'amount')::bigint end);
    if v_unit is null then
      ${fail("ORDERS_LINE_UNPRICED", "a line has no unitAmount and its variant no price in this currency", "22023")}
    end if;
    v_disc := coalesce(${amount("v_item.raw ->> 'discount'")},
      case when v_rule is not null and not v_item.raw ? 'discount' then round(round(v_unit * v_item.quantity::numeric)::bigint * (v_rule ->> 'discountBps')::integer / 10000.0)::bigint end, 0);
    if v_disc > round(v_unit * v_item.quantity::numeric)::bigint then
      ${fail("ORDERS_AMOUNT_INVALID", "a line's discount is more than its subtotal", "22023")}
    end if;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'variantId', v_item.variant, 'productId', v_item.product,
      'sku', coalesce(v_item.raw ->> 'sku', v_item.sku, ''), 'title', coalesce(nullif(v_item.raw ->> 'title', ''), v_item.title),
      'quantity', v_item.quantity, 'unitAmount', v_unit::text, 'subtotal', (round(v_unit * v_item.quantity::numeric)::bigint)::text,
      'discount', v_disc::text, 'tax', coalesce(${amount("v_item.raw ->> 'tax'")}, 0)::text,
      'total', (round(v_unit * v_item.quantity::numeric)::bigint - v_disc)::text,
      'requiresShipping', case when v_item.variant is null then coalesce((v_item.raw ->> 'requiresShipping')::boolean, false) else v_item.kind = 'physical' end)
      || jsonb_strip_nulls(jsonb_build_object('unit', v_item.raw -> 'unit', 'description', v_item.raw -> 'description',
        'lineType', v_item.raw -> 'lineType', 'fields', v_item.raw -> 'fields')));
    v_subtotal := v_subtotal + round(v_unit * v_item.quantity::numeric)::bigint;
    v_discount := v_discount + v_disc;
    v_tax := v_tax + coalesce(${amount("v_item.raw ->> 'tax'")}, 0);
  end loop;
  if v_order_discount > v_subtotal - v_discount then
    ${fail("ORDERS_AMOUNT_INVALID", "attrs.orderDiscount is more than the lines' net subtotal", "22023")}
  end if;
  v_discount := v_discount + v_order_discount;
  return ${fn("order_from_document")}(order_from_lines.tenant, v_attrs || jsonb_build_object(
    'subtotal', v_subtotal::text, 'discountTotal', v_discount::text, 'shippingTotal', v_shipping::text, 'taxTotal', v_tax::text,
    'total', (v_subtotal - v_discount + v_shipping + case when v_inclusive then 0 else v_tax end)::text),
    v_lines, nullif(v_attrs ->> 'locationId', '')::uuid);
end;
$$;
${userGrant(`${fn("order_from_lines")}(${ctx.idType}, jsonb, jsonb)`)}
${fromQuote}`;
}

/**
 * `order_from_quote` without the quotes block: the client always calls it, so
 * it exists and refuses.
 */
function noQuoteFunction(names: OrdersNames): string {
  const { fn } = names;

  return `
create or replace function ${fn("order_from_quote")}(quote uuid, attrs jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  ${fail("ORDERS_QUOTES_MISSING", "install the quotes block to order a quote", "22023")}
end;
$$;
${userGrant(`${fn("order_from_quote")}(uuid, jsonb)`)}
`;
}

/**
 * `order_from_quote`: the order of an accepted quote, once per quote. Each
 * counted line becomes an order line; a line whose product is a catalog variant
 * ships and holds its stock. The order takes the quote's totals.
 */
function quoteFunction(ctx: BlockSqlContext, names: OrdersNames): string {
  const { fn } = names;
  const quotes = ctx.of("quotes");
  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");
  const p = columns(catalog, "products");
  const q = (column: string): string => quotes.col("quotes", column);
  const ql = (column: string): string => quotes.col("lines", column);

  const line = (column: string): string =>
    lineColumn(quotes, "lines", "x", column);

  const inclusive = quotes.has("quotes", "pricesIncludeTax")
    ? `v_quote.${q("pricesIncludeTax")}`
    : "false";

  const kind = catalog.has("products", "kind")
    ? `cp.${p("kind")}`
    : "'physical'::text";

  const orderLines = ctx.table("orderLines");
  const orderExtras = lineExtrasOf(ctx);
  const orderExtraNames = new Set(orderExtras.map((extra) => extra.name));

  const shared = lineExtraColumns(quotes)
    .filter((extra) => orderExtraNames.has(extra.name))
    .map(
      (extra) =>
        `case when x.${extra.ident} is null or ${tryColumnType(orderLines, extra.name, `x.${extra.ident}::text`)} is not null then jsonb_build_object(${sqlString(extra.name)}, x.${extra.ident}) else '{}'::jsonb end`,
    );

  const carried = carriedLineValues(quotes, "lines", "x", {
    has: (column) => declared(ctx, "orderLines", column),
    table: orderLines,
    extras: orderExtras,
  });

  const fields = [...shared, ...carried.fields];

  const lineFields =
    fields.length === 0 ? "" : `, 'fields', ${fields.join(" || ")}`;

  const lineKeys = carried.keys.map((key) => ` || ${key}`).join("");

  const discount = lineDiscount(
    quotes,
    "lines",
    "x",
    `round(x.${ql("quantity")} * x.${ql("unitAmount")})`,
    line("discountBps"),
  );

  const quoteType = storedType(quotes, "quotes", "quote");
  const linesOn = hasOrigin(ctx) && flowLinesOf(ctx, quotes);
  const variantType = sqlString(catalog.naming.rename("product_variant"));
  const isVariant = `${line("productType")}::text = ${variantType} and ${line("productId")} ~* '^[0-9a-f-]{36}$'`;

  return `
-- The confirmed order of an accepted quote, made once per quote: ordering it
-- again returns the same order. attrs takes customerId, email, the
-- addresses and locationId, as for order_from_lines.
create or replace function ${fn("order_from_quote")}(quote uuid, attrs jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quote record;
  v_lines jsonb;${linesOn ? "\n  v_taken jsonb;" : ""}
  v_attrs jsonb := coalesce(order_from_quote.attrs, '{}'::jsonb);
begin
  select * into v_quote from ${quotes.table("quotes")} x where x.${q("id")} = order_from_quote.quote;
  if v_quote.${q("id")} is null or not (auth.role() = 'service_role' or ${ctx.scope.can(`v_quote.${q("tenant")}`, names.manage)}) then
    ${fail("ORDERS_QUOTE_NOT_FOUND", "no such quote you can order", "P0002")}
  end if;
  if ${quotes.is("quotes", "status", `v_quote.${q("status")}`, ["accepted"], true)} then
    ${fail("ORDERS_QUOTE_NOT_ACCEPTED", "only an accepted quote becomes an order", "55000")}
  end if;${staffOrderChecks(ctx)}
  if v_attrs ? 'orderDiscount' then
    ${fail("ORDERS_FIELD_UNSUPPORTED", "an order from a quote takes the quote's discounts, not attrs.orderDiscount", "22023")}
  end if;${quoteVariantGuard(quotes, "v_quote", quotes.table("quotes"))}
  if exists (select 1 from ${quotes.table("lines")} x where x.${ql("parent")} = v_quote.${q("id")} and ${countedLine(quotes, "lines", "x")} and ${continuingLine(quotes, "x")}
    and x.${ql("quantity")} <> round(x.${ql("quantity")}, ${String(quantityScale(ctx))})) then
    ${fail("ORDERS_QUANTITY_INVALID", `an order line has at most ${String(quantityScale(ctx))} decimals (options.quantityScale); the quote has a line with more`, "22023")}
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'variantId', cv.${v("id")}, 'productId', cp.${p("id")}, 'sku', coalesce(cv.${v("sku")}, ''), 'title', x.${ql("description")},
      'quantity', x.${ql("quantity")}, 'unitAmount', x.${ql("unitAmount")}::text,
      'subtotal', s.subtotal::text, 'discount', s.discount::text,
      'tax', (case when ${inclusive} then (s.subtotal - s.discount) - round((s.subtotal - s.discount) * 10000.0 / (10000 + s.rate))
        else round((s.subtotal - s.discount) * s.rate / 10000.0) end)::bigint::text,
      'total', (s.subtotal - s.discount)::text,
      'requiresShipping', coalesce(${kind} = 'physical', false)${lineFields})${lineKeys} order by x.${ql("position")}, x.${ql("id")}), '[]'::jsonb)
  into v_lines
  from ${quotes.table("lines")} x
  cross join lateral (select round(x.${ql("quantity")} * x.${ql("unitAmount")})::bigint as subtotal,
    ${discount}::bigint as discount,
    ${line("taxRateBps")} as rate) s
  left join ${catalog.table("variants")} cv on ${isVariant} and cv.${v("id")} = ${line("productId")}::uuid and cv.${v("tenant")} = v_quote.${q("tenant")}
  left join ${catalog.table("products")} cp on cp.${p("id")} = cv.${v("product")}
  where x.${ql("parent")} = v_quote.${q("id")} and ${countedLine(quotes, "lines", "x")} and ${continuingLine(quotes, "x")} and x.${ql("quantity")} > 0;
${
  linesOn
    ? `
  select jsonb_agg(jsonb_build_object('sourceLineId', y.id, 'quantity', y.quantity, 'position', y.n)) into v_taken
  from (
    select x.${ql("id")} as id, x.${ql("quantity")} as quantity, row_number() over (order by x.${ql("position")}, x.${ql("id")}) as n
    from ${quotes.table("lines")} x
    where x.${ql("parent")} = v_quote.${q("id")} and ${countedLine(quotes, "lines", "x")} and ${continuingLine(quotes, "x")} and x.${ql("quantity")} > 0
  ) y;`
    : ""
}
  if jsonb_array_length(v_lines) = 0 then
    ${fail("ORDERS_LINES_INVALID", "the quote has no lines to order", "55000")}
  end if;${
    quotes.flag("holds", false)
      ? `
  perform ${quotes.fn("release_quote_holds")}(v_quote.${q("id")});`
      : ""
  }
  return ${fn("order_from_document")}(v_quote.${q("tenant")}, v_attrs || jsonb_build_object(
    'currency', v_quote.${q("currency")}, 'taxInclusive', ${inclusive},
    'subtotal', v_quote.${q(quotes.has("quotes", "listTotal") ? "listTotal" : "subtotal")}::text, 'discountTotal', ${quotes.has("quotes", "discountTotal") ? `v_quote.${q("discountTotal")}::text` : "'0'"}, 'shippingTotal', '0',
    'taxTotal', v_quote.${q("taxTotal")}::text, 'total', v_quote.${q("total")}::text,
    'origin', jsonb_build_object('type', ${sqlString(quoteType.type)}${quoteType.type === quoteType.was ? "" : `, 'was', ${sqlString(quoteType.was)}`}, 'id', v_quote.${q("id")}::text${linesOn ? ", 'lines', v_taken" : ""})${ctx.has("orders", "quote") ? `, 'quoteId', v_quote.${q("id")}` : ""}),
    v_lines, nullif(v_attrs ->> 'locationId', '')::uuid);
end;
$$;
${userGrant(`${fn("order_from_quote")}(uuid, jsonb)`)}
`;
}
