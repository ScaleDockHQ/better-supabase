import type { BlockSqlContext } from "../context.ts";
import type { InvoiceNames } from "./invoices-names.ts";

/** The order statuses whose delivered lines can be invoiced. */
const ORDER_STATUSES = ["confirmed", "paid", "fulfilled", "completed"];

const UUID = "'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'";

/** The installed `shipments` block when its shipments name what they deliver. */
export function sourceShipments(
  ctx: BlockSqlContext,
): BlockSqlContext | undefined {
  const ship = ctx.installed("shipments") ? ctx.of("shipments") : undefined;

  return ship !== undefined &&
    ship.has("shipments", "subjectType") &&
    ship.has("shipments", "subjectId")
    ? ship
    : undefined;
}

/** Whether order row `alias` can be invoiced. */
export function orderInvoiceable(ctx: BlockSqlContext, alias: string): string {
  const orders = ctx.of("orders");
  const o = (column: string): string => orders.col("orders", column);
  const has = (column: string): boolean => orders.has("orders", column);

  return `${orders.is("orders", "status", `${alias}.${o("status")}`, ORDER_STATUSES)}${has("invoicedAt") ? ` and ${alias}.${o("invoicedAt")} is null` : ""}${has("isSelected") ? ` and ${alias}.${o("isSelected")}` : ""}`;
}

/**
 * Which orders and shipments a query reads: the ones `refs` lists, or every one
 * of `tenant` that `orders` (a condition on order row `o`) keeps.
 */
export interface SourceScope {
  readonly tenant: string;
  readonly refs?: string;
  readonly orders?: string;
}

/**
 * The quantity each order and shipment has left to invoice, one row for each
 * order line it bills.
 *
 * Fulfillments count per order line and shipments per variant, and both can
 * name the same units. A shipment line with a stock allocation knows its order
 * line, and stock the allocation gave up for something else than a shipment
 * went out with a fulfillment, so those units are different ones. Without that,
 * a line counts the larger of the two, and the difference comes back as a row
 * of quantity 0 with a `reason` and the difference in `avail`. What is billed
 * is held to the line and to all lines of the variant, because a later delivery
 * can move shipped units to another line.
 *
 * With `refs` the sources share what is left, orders first. Without, each
 * source has what it would bill on its own.
 */
export function sourceLinesSql(
  ctx: BlockSqlContext,
  n: InvoiceNames,
  scope: SourceScope,
): string {
  const { t } = n;
  const orders = ctx.of("orders");
  const shipments = sourceShipments(ctx);
  const i = (column: string): string => ctx.col("invoices", column);
  const s = (column: string): string => ctx.col("lineSources", column);
  const o = (column: string): string => orders.col("orders", column);
  const l = (column: string): string => orders.col("orderLines", column);
  const together = scope.refs !== undefined;

  const optional = (
    table: "orders" | "orderLines",
    column: string,
    otherwise: string,
  ): string =>
    orders.has(table, column)
      ? `${table === "orders" ? "o" : "l"}.${orders.col(table, column)}`
      : otherwise;

  // Quantity on a live invoice of the rows of invoice_line_sources `where` keeps.
  const billed = (where: string): string =>
    `coalesce((select sum(z.${s("quantity")}) from ${t("lineSources")} z join ${t("invoices")} zi on zi.${i("id")} = z.${s("invoice")}
        where ${where} and ${ctx.is("invoices", "status", `zi.${i("status")}`, ["void"], true)}), 0)::numeric`;

  const refs = (type: "order" | "shipment"): string =>
    `(select (x.value ->> 'id')::uuid from jsonb_array_elements(${scope.refs ?? "null"}) x where x.value ->> 'type' = '${type}')`;

  const allocated = allocations(ctx, shipments, scope.tenant);

  const h = (column: string): string =>
    shipments === undefined ? "" : `sh.${shipments.col("shipments", column)}`;

  const sl = (column: string): string =>
    shipments === undefined ? "" : `sl.${shipments.col("lines", column)}`;

  const delivered =
    shipments === undefined
      ? ""
      : `${h("subjectType")} = 'order' and ${shipments.is("shipments", "status", h("status"), ["delivered"])}`;

  const listedOrders =
    shipments === undefined
      ? `o.${o("id")} in ${refs("order")}`
      : `o.${o("id")} = any (array(${refs("order")} union
      select case when ${h("subjectId")} ~* ${UUID} then ${h("subjectId")}::uuid end from ${shipments.table("shipments")} sh
      where ${h("id")} in ${refs("shipment")} and ${h("tenant")} = ${scope.tenant} and ${h("subjectType")} = 'order'))`;

  const orderScope = together ? listedOrders : (scope.orders ?? "true");

  // Every delivered line of the orders in scope: a shipment that isn't listed
  // delivered units too.
  const shippedLines =
    shipments === undefined
      ? `select null::uuid as source_id, null::text as ref, null::uuid as source_line, null::uuid as order_id, null::text as item,
      0::numeric as quantity, 0::numeric as left_over, null::uuid as order_line where false`
      : `select ${h("id")} as source_id, coalesce(${h("reference")}, ${h("id")}::text) as ref, ${sl("id")} as source_line, so.id as order_id,
      ${sl("variant")}::text as item, ${sl("quantity")}::numeric as quantity,
      greatest(${sl("quantity")}::numeric - ${billed(`z.${s("source")} = 'shipment' and z.${s("sourceLine")} = ${sl("id")}`)}, 0) as left_over,
      ${allocated === undefined ? "null::uuid" : "al.order_line"} as order_line
    from so
    join ${shipments.table("shipments")} sh on ${h("tenant")} = ${scope.tenant} and ${h("subjectId")} = so.id::text and ${delivered}
    join ${shipments.table("lines")} sl on ${sl("shipment")} = ${h("id")} and ${sl("direction")} = 'outbound'${allocated?.join ?? ""}`;

  const listed = (type: "order" | "shipment", id: string): string =>
    together ? ` and ${id} in ${refs(type)}` : "";

  // `part` keeps the sources apart when each is counted on its own.
  const part = (id: string): string => (together ? "''::text" : `${id}::text`);

  const wanted = together
    ? `
    left join lateral (select x.value -> 'lines' as lines from jsonb_array_elements(${scope.refs}) x
      where x.value ->> 'type' = 'order' and (x.value ->> 'id')::uuid = op.order_id) r0 on true
    left join lateral (select sum((w ->> 'quantity')::numeric) as qty from jsonb_array_elements(r0.lines) w
      where (w ->> 'id')::uuid = op.id) asked on true`
    : "";

  // Units a source has and nothing bills, at most what the variant can't tell.
  const gaps = together
    ? `
  ), rest as (
    select 1 as rank, op.order_id as source_id, null::uuid as source_line, op.order_id, op.item, max(op.gap) as quantity, max(op.gap) as gap, bool_or(op.over) as over
    from op where op.order_id in ${refs("order")} and not exists (
      select 1 from jsonb_array_elements(${scope.refs}) x where x.value ->> 'type' = 'order' and (x.value ->> 'id')::uuid = op.order_id and x.value -> 'lines' is not null)
    group by op.order_id, op.item
    union all
    select 2, sp.source_id, sp.source_line, sp.order_id, sp.item,
      greatest(sp.left_over - coalesce((select sum(x.qty) from taken x where x.source_type = 'shipment' and x.source_line = sp.source_line), 0), 0),
      coalesce(g.gap, sp.quantity), coalesce(g.over, true)
    from sp left join lateral (select max(op.gap) as gap, bool_or(op.over) as over from op where op.order_id = sp.order_id and op.item = sp.item) g on true
    where sp.source_id in ${refs("shipment")}
  ), gaps as (
    select case rest.rank when 1 then 'order' else 'shipment' end as source_type, rest.source_id, rest.over,
      greatest(least(rest.quantity, rest.gap - coalesce(sum(rest.quantity) over (partition by rest.order_id, rest.item
        order by rest.rank, rest.source_id, rest.source_line rows between unbounded preceding and 1 preceding), 0)), 0) as quantity
    from rest`
    : "";

  return `
  with so as materialized (
    select o.${o("id")} as id from ${orders.table("orders")} o
    where o.${o("tenant")} = ${scope.tenant} and ${orderInvoiceable(ctx, "o")} and ${orderScope}
  ), sp as materialized (
    ${shippedLines}
  ), ln as (
    select l.${l("id")} as id, so.id as order_id, coalesce(l.${l("variant")}, l.${l("id")})::text as item, l.${l("position")} as pos,
      l.${l("quantity")}::numeric as ordered, l.${l("returned")}::numeric as returned,
      (case when l.${l("requiresShipping")} then l.${l("fulfilled")} else l.${l("quantity")} end)::numeric as fulfilled,
      ${billed(`z.${s("orderLine")} = l.${l("id")}`)} as done,
      ${allocated === undefined ? "0::numeric" : `coalesce((select sum(sp.quantity) from sp where sp.order_line = l.${l("id")}), 0)`} as shipped,
      ${allocated?.fulfilledStock(`l.${l("id")}`) ?? "0::numeric"} as other_stock
    from so join ${orders.table("orderLines")} l on l.${l("order")} = so.id
  ), base as (
    select ln.*, least(ln.ordered, greatest(ln.fulfilled, ln.shipped + least(ln.fulfilled, ln.other_stock))) as sure,
      coalesce((select sum(sp.quantity) from sp where sp.order_id = ln.order_id and sp.item = ln.item), 0) as item_shipped
    from ln
  ), item as (
    select base.*, sum(base.ordered) over w as item_ordered, sum(base.fulfilled) over w as item_fulfilled, sum(base.sure) over w as item_sure,
      sum(base.returned + base.done) over w as item_gone,
      coalesce(sum(base.ordered - base.sure) over (w order by base.pos, base.id rows between unbounded preceding and 1 preceding), 0) as room_before
    from base window w as (partition by base.order_id, base.item)
  ), op as materialized (
    -- Units no order line is known for go to the lines of the variant in order.
    select item.*, v.units, item.item_shipped > item.item_ordered as over,
      greatest(item.sure + greatest(least(item.ordered - item.sure, v.units - item.item_sure - item.room_before), 0) - item.returned - item.done, 0) as line_open,
      greatest(v.units - item.item_gone, 0) as item_open,
      case when item.item_shipped > item.item_ordered then item.item_shipped - item.item_ordered
        else least(item.item_ordered, item.item_fulfilled + item.item_shipped) - v.units end as gap
    from item cross join lateral (select greatest(item.item_sure, least(item.item_ordered, item.item_shipped)) as units) v
  ), known as (
    select ${part("op.order_id")} as part, 1 as rank, 'order'::text as source_type, op.order_id as source_id, op.id as source_line, null::text as ref, op.order_id, op.item, op.id as order_line,
      op.line_open, op.item_open, ${together ? "asked.qty" : "null::numeric"} as requested, least(op.line_open, op.item_open) as avail
    from op${wanted}
    where ${together ? `op.order_id in ${refs("order")} and (r0.lines is null or asked.qty is not null)` : "true"}
    union all
    select ${part("sp.source_id")}, 2, 'shipment', sp.source_id, sp.source_line, sp.ref, sp.order_id, op.item, op.id, op.line_open, op.item_open, null, sp.left_over
    from sp join op on op.id = sp.order_line where true${listed("shipment", "sp.source_id")}
  ), by_line as (
    select known.*, w.want, coalesce(sum(w.want) over (partition by known.part, known.order_line
      order by known.rank, known.source_id, known.source_line rows between unbounded preceding and 1 preceding), 0) as before
    from known cross join lateral (select least(coalesce(known.requested, known.avail), known.avail) as want) w
  ), by_item as (
    select by_line.*, g.granted, coalesce(sum(g.granted) over (partition by by_line.part, by_line.order_id, by_line.item
      order by by_line.rank, by_line.source_id, by_line.source_line rows between unbounded preceding and 1 preceding), 0) as item_before
    from by_line cross join lateral (select greatest(least(by_line.want, by_line.line_open - by_line.before), 0) as granted) g
  ), first as materialized (
    select by_item.*, greatest(least(by_item.granted, by_item.item_open - by_item.item_before), 0) as qty from by_item
  ), loose as (
    select ${part("sp.source_id")} as part, sp.source_id, sp.source_line, sp.ref, sp.order_id, sp.item, sp.left_over,
      coalesce(sum(sp.left_over) over (partition by ${together ? "" : "sp.source_id, "}sp.order_id, sp.item order by sp.source_id, sp.source_line rows between unbounded preceding and 1 preceding), 0) as lo
    from sp where not exists (select 1 from op where op.id = sp.order_line)${listed("shipment", "sp.source_id")}
  ), room as (
    select p.part, op.order_id, op.item, op.id, op.pos, r.open,
      coalesce(sum(r.open) over (partition by p.part, op.order_id, op.item order by op.pos, op.id rows between unbounded preceding and 1 preceding), 0) as lo,
      op.item_open - coalesce((select sum(first.qty) from first where first.part = p.part and first.order_id = op.order_id and first.item = op.item), 0) as item_left
    from (select distinct loose.part, loose.order_id, loose.item from loose) p
    join op on op.order_id = p.order_id and op.item = p.item
    cross join lateral (select op.line_open - coalesce((select sum(first.qty) from first where first.part = p.part and first.order_line = op.id), 0) as open) r
  ), taken as materialized (
    select first.part, first.rank, first.source_type, first.source_id, first.source_line, first.ref, first.order_line, first.requested, first.avail, first.qty
    from first where first.qty > 0 or first.requested is not null
    union all
    select loose.part, 3, 'shipment', loose.source_id, loose.source_line, loose.ref, room.id, null, loose.left_over, q.qty
    from loose join room on room.part = loose.part and room.order_id = loose.order_id and room.item = loose.item
    cross join lateral (select least(loose.lo + loose.left_over, room.lo + room.open, room.item_left) - greatest(loose.lo, room.lo) as qty) q
    where q.qty > 0${gaps}
  ), billable as (
    select taken.*, coalesce(sum(taken.qty) over (partition by taken.part, taken.order_line
      order by taken.rank, taken.source_id, taken.source_line rows between unbounded preceding and 1 preceding), 0) as earlier
    from taken
  )
  select r.source_type as "sourceType", r.source_id as "sourceId", r.source_line as "sourceLine", r.order_line as "orderLine",
    v.ref, l.${l("position")} as pos, l.${l("title")} || ' (' || v.ref || ')' as description, r.qty, r.avail, r.requested,
    l.${l("unitAmount")} as "unitAmount",
    (round(l.${l("discount")}::numeric * (op.done + r.earlier + r.qty) / op.ordered) - round(l.${l("discount")}::numeric * (op.done + r.earlier) / op.ordered))::bigint as "discountAmount",
    case when v.net > 0 then round(l.${l("tax")} * 10000.0 / v.net)::integer else 0 end as "taxRateBps",
    ${optional("orderLines", "taxCodeId", "null::uuid")} as "taxCodeId", l.${l("variant")} as variant,
    ${optional("orderLines", "billingParty", "'customer'::text")} as "billingParty", ${optional("orderLines", "billingPartyId", "null::text")} as "billingPartyId",
    ${optional("orderLines", "billingAccountId", "null::uuid")} as "billingAccountId", ${optional("orderLines", "unitCost", "null::bigint")} as "unitCost",
    o.${o("currency")}::text as currency, o.${o("taxInclusive")} as "taxInclusive", ${optional("orders", "buyer", "null::jsonb")} as buyer, null::text as reason
  from billable r
  join op on op.id = r.order_line
  join ${orders.table("orderLines")} l on l.${l("id")} = op.id
  join ${orders.table("orders")} o on o.${o("id")} = op.order_id
  cross join lateral (select coalesce(r.ref, o.${o("number")}::text) as ref, case when o.${o("taxInclusive")} then l.${l("total")} - l.${l("tax")} else l.${l("total")} end as net) v${
    together
      ? `
  union all
  select gaps.source_type, gaps.source_id, null, null, null, null, null, 0, sum(gaps.quantity), null, null, null, null, null, null, null, null, null, null, null, null, null,
    case when gaps.over then 'not_ordered' else 'overlap' end
  from gaps where gaps.quantity > 0 group by gaps.source_type, gaps.source_id, gaps.over`
      : ""
  }`;
}

/**
 * How shipment lines reach their order line through the stock allocation of
 * `inventory`, when both keep one.
 */
function allocations(
  ctx: BlockSqlContext,
  shipments: BlockSqlContext | undefined,
  tenant: string,
):
  | {
      readonly join: string;
      /**
       * The stock of an order line that left with something else than a
       * shipment.
       */
      readonly fulfilledStock: (line: string) => string;
    }
  | undefined {
  if (
    shipments === undefined ||
    !shipments.has("lines", "allocation") ||
    !ctx.installed("inventory")
  ) {
    return undefined;
  }

  const inventory = ctx.of("inventory");

  if (inventory.mode === "custom" || !inventory.hasTable("allocations")) {
    return undefined;
  }

  const a = (column: string): string =>
    `al.${inventory.col("allocations", column)}`;

  const table = inventory.table("allocations");
  const ofOrder = `${a("tenant")} = ${tenant} and ${a("documentType")} = 'order' and ${a("documentId")} = so.id::text`;
  const line = (column: string): string => shipments.col("lines", column);
  const ship = (column: string): string => shipments.col("shipments", column);

  return {
    join: `
    left join lateral (select case when ${a("line")} ~* ${UUID} then ${a("line")}::uuid end as order_line from ${table} al
      where ${a("id")} = sl.${line("allocation")} and ${ofOrder}) al on true`,
    fulfilledStock: (id) =>
      `greatest(coalesce((select sum(${a("fulfilled")} - coalesce((select sum(xl.${line("quantity")}) from ${shipments.table("lines")} xl join ${shipments.table("shipments")} xs on xs.${ship("id")} = xl.${line("shipment")}
        where xl.${line("allocation")} = ${a("id")} and xl.${line("direction")} = 'outbound' and ${shipments.is("shipments", "status", `xs.${ship("status")}`, ["draft", "cancelled"], true)}), 0))
        from ${table} al where ${ofOrder} and ${a("line")} = ${id}::text), 0), 0)::numeric`,
  };
}
