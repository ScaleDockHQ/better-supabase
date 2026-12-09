import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { OrdersNames } from "./orders-shared.ts";

import { fail, userGrant } from "../shared.ts";
import { purchaseOrderWrites } from "./inventory-purchase-lines.ts";
import { locationsOf } from "./inventory-stock.ts";
import { linked } from "./manufacturing-sql.ts";
import { columns } from "./orders-shared.ts";
import { OPERATIONS } from "./permissions-model.ts";
import { creditLimitSql, userPartySql } from "./procurement-sql.ts";

/** What an order's credit check reads, as SQL expressions. */
export interface OrderCreditCheck {
  /** The order's customer, a user id, or `null`. */
  readonly customer: string;
  /** The contacts party (id as text) the order is for, or `null`. */
  readonly party: string;
  readonly tenant: string;
  readonly currency: string;
  /** What the order adds to the open amount. */
  readonly amount: string;
  /** Holds when the order may go over the limit. */
  readonly override: string;
  /** An order the open amount leaves out: the draft being confirmed. */
  readonly exclude?: string;
}

/**
 * The credit check of an order: what its customer owes on open orders plus
 * `amount` against the credit limit contacts keeps on the party the order is
 * for, or else on the customer's person. Empty without contacts' credit
 * columns. Appends a soft block's warning to `v_warnings`.
 */
export function orderCreditSql(
  ctx: BlockSqlContext,
  check: OrderCreditCheck,
): string {
  const person = userPartySql(ctx, check.customer, check.tenant);
  const parties = ctx.has("orders", "partyId");
  const named = parties && check.party !== "null";

  const party = named
    ? person === undefined
      ? check.party
      : `coalesce(${check.party}, ${person})`
    : person;

  if (party === undefined) {
    return "";
  }

  const o = columns(ctx, "orders");

  const whose = parties
    ? `(x.${o("customer")} = ${check.customer} or x.${o("partyId")} = ${party})`
    : `x.${o("customer")} = ${check.customer}`;

  return creditLimitSql(ctx, {
    party,
    tenant: check.tenant,
    currency: check.currency,
    amount: check.amount,
    open: `select coalesce(sum(greatest(x.${o("total")} - x.${o("paidTotal")}, 0)), 0) from ${ctx.table("orders")} x
      where ${whose} and x.${o("tenant")} = ${check.tenant} and x.${o("currency")} = ${check.currency}${check.exclude === undefined ? "" : ` and x.${o("id")} <> ${check.exclude}`}
        and ${ctx.is("orders", "status", `x.${o("status")}`, ["cancelled", "refunded"], true)}`,
    override: check.override,
    hint: "ORDER_CREDIT_LIMIT_EXCEEDED",
    what: "the order",
    warnings: "v_warnings",
  });
}

/**
 * `result` (jsonb) with the warnings a soft credit block appended to
 * `v_warnings`, when `credit` checks anything.
 */
export function withCreditWarnings(credit: string, result: string): string {
  return credit === ""
    ? result
    : `${result}
    || case when v_warnings is null then '{}'::jsonb else jsonb_build_object('warnings', v_warnings) end`;
}

const overrideCredit = (ctx: BlockSqlContext): string =>
  ctx.permission("overrideCredit", OPERATIONS["orders.overrideCredit"]);

/**
 * The credit check of `place_order`: the cart's user is the buyer, checked
 * against their contacts person, and passes when they hold
 * orders.override_credit.
 */
export function cartCreditSql(ctx: BlockSqlContext): string {
  return orderCreditSql(ctx, {
    customer: "v_cart.owner",
    party: "null",
    tenant: "v_cart.tenant",
    currency: "v_cart.currency",
    amount: "v_total",
    override: ctx.scope.canUser(
      "v_cart.owner",
      "v_cart.tenant",
      overrideCredit(ctx),
    ),
  });
}

/**
 * The credit check of an order staff enter or confirm: the order's party, or
 * else its customer's person, and a caller who holds orders.override_credit (or
 * the service role) passes.
 */
export function staffCreditSql(
  ctx: BlockSqlContext,
  check: Omit<OrderCreditCheck, "override">,
): string {
  return orderCreditSql(ctx, {
    ...check,
    override: `auth.role() = 'service_role' or ${ctx.scope.can(check.tenant, overrideCredit(ctx))}`,
  });
}

const dropShips = (ctx: BlockSqlContext): boolean => {
  const inventory = linked(ctx, "inventory");

  return inventory !== undefined && purchaseOrderWrites(inventory);
};

/**
 * `purchase_order_from_order`: a draft purchase order of the inventory block
 * that ships an order's lines straight from the supplier to the customer.
 */
export function dropShipFunctions(
  ctx: BlockSqlContext,
  names: OrdersNames,
): string {
  const inventory = linked(ctx, "inventory");

  if (inventory === undefined || !dropShips(ctx)) {
    return "";
  }

  const { fn } = names;
  const o = columns(ctx, "orders");
  const ol = columns(ctx, "orderLines");

  const po = (column: string): string =>
    inventory.col("purchaseOrders", column);

  const it = (column: string): string => inventory.col("items", column);
  const loc = locationsOf(inventory);

  const items = inventory.hasTable("items")
    ? inventory.table("items")
    : undefined;

  const lineLocation = ctx.has("orderLines", "location")
    ? `(select l.${ol("location")} from ${ctx.table("orderLines")} l where l.${ol("order")} = v_order.id and l.${ol("location")} is not null limit 1)`
    : "null::uuid";

  const unitCost =
    items === undefined
      ? "0"
      : `coalesce((select round(y.${it("averageCost")})::bigint from ${items} y where y.${it("variant")} = l.${ol("variant")} and y.${it("currency")} = v_order.currency), 0)`;

  const marks = [
    inventory.has("purchaseOrders", "shipTo")
      ? `${po("shipTo")} = v_order.ship_to`
      : "",
    inventory.has("purchaseOrders", "originType")
      ? `${po("originType")} = 'order'`
      : "",
    inventory.has("purchaseOrders", "originId")
      ? `${po("originId")} = v_order.id::text`
      : "",
  ].filter((mark) => mark !== "");

  const mark =
    marks.length === 0
      ? ""
      : `
  update ${inventory.table("purchaseOrders")} x set ${marks.join(", ")}
  where x.${po("id")} = (v_purchase ->> 'id')::uuid;`;

  return `
-- A draft purchase order for an order's lines, shipped by the supplier
-- straight to the order's shipping address (drop ship): the supplier is a
-- config.recordTypes record (a contacts company by default), the location the
-- one the order's lines were reserved at or the first active one, the unit
-- cost the variant's average cost in the order's currency (0 without one;
-- edit the draft before placing it). Needs inventory.purchase.
create or replace function ${fn("purchase_order_from_order")}(order_id uuid, supplier_id text, supplier_type text default 'company', location uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order record;
  v_location uuid := purchase_order_from_order.location;
  v_lines jsonb;
  v_purchase jsonb;
begin
  select x.${o("id")} as id, x.${o("tenant")} as tenant, x.${o("currency")} as currency, x.${o("shippingAddress")} as ship_to
  into v_order from ${ctx.table("orders")} x where x.${o("id")} = purchase_order_from_order.order_id;
  if not found or not (auth.role() = 'service_role' or ${ctx.scope.can("v_order.tenant", names.read)}) then
    ${fail("ORDERS_ORDER_NOT_FOUND", "order not found", "P0002")}
  end if;
  if purchase_order_from_order.supplier_id is null then
    ${fail("INVENTORY_SUPPLIER_INVALID", "a drop-ship purchase order names its supplier", "22023")}
  end if;
  v_location := coalesce(v_location, ${lineLocation}, (select y.${loc.col("id")} from ${loc.table} y
    where y.${loc.col("tenant")} = v_order.tenant and ${loc.active("y")} order by y.${loc.col("code")} limit 1));
  select jsonb_agg(jsonb_build_object('variantId', g.variant, 'quantity', g.quantity::text, 'unitCost', g.unit_cost::text)) into v_lines
  from (
    select l.${ol("variant")} as variant, sum(l.${ol("quantity")}) as quantity, max(${unitCost}) as unit_cost
    from ${ctx.table("orderLines")} l where l.${ol("order")} = v_order.id and l.${ol("variant")} is not null
    group by 1
  ) g;
  if v_lines is null then
    ${fail("ORDERS_CART_EMPTY", "the order has no catalog lines to buy", "55000")}
  end if;
  v_purchase := ${inventory.fn("upsert_purchase_order")}(v_order.tenant, null, v_location, purchase_order_from_order.supplier_type,
    purchase_order_from_order.supplier_id, v_order.currency, null, v_lines, 'Drop ship');${mark}
  return v_purchase || jsonb_build_object('orderId', v_order.id, 'shipTo', v_order.ship_to);
end;
$$;
${userGrant(`${fn("purchase_order_from_order")}(uuid, text, text, uuid)`)}
`;
}

export function dropShipContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return dropShips(ctx)
    ? [
        {
          name: "purchase_order_from_order",
          args: ["uuid", "text", "text", "uuid"],
          returns: "jsonb",
        },
      ]
    : [];
}
