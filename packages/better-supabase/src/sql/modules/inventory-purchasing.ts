import type { BlockSqlContext } from "../context.ts";
import type { InventoryNames } from "./inventory-stock.ts";

import { lineRateValue } from "../line-items-sql.ts";
import { fail, userGrant } from "../shared.ts";
import { movementLots } from "./inventory-ledger.ts";
import { receiptSql } from "./inventory-procurement.ts";
import {
  closedStatus,
  linesCheck,
  linesVariantCheck,
  overReceipt,
  purchaseOrderWrites,
  repeatVariants,
  UNIT_COST,
} from "./inventory-purchase-lines.ts";
import {
  columns,
  guard,
  locationsOf,
  moveStock,
  recordAccess,
} from "./inventory-stock.ts";
import { linked } from "./manufacturing-sql.ts";
import { dropShipReceipts } from "./orders-procurement.ts";
import { supplierBlockedSql } from "./procurement-sql.ts";

export function transferFunctions(
  ctx: BlockSqlContext,
  names: InventoryNames,
): string {
  if (!ctx.hasTable("transfers") || !ctx.hasTable("transferLines")) {
    return "";
  }

  const { fn } = names;
  const transfers = ctx.table("transfers");
  const lines = ctx.table("transferLines");
  const locations = locationsOf(ctx).table;
  const t = columns(ctx, "transfers");
  const tl = columns(ctx, "transferLines");
  const l = locationsOf(ctx).col;

  const load = (
    name: string,
  ): string => `select x.${t("tenant")} as tenant, x.${t("from")} as from_location, x.${t("to")} as to_location, ${ctx.label("transfers", "status", `x.${t("status")}`)} as status
  into v_row from ${transfers} x where x.${t("id")} = ${name}.transfer for update;
  if not found then
    ${fail("INVENTORY_TRANSFER_NOT_FOUND", "transfer not found", "P0002")}
  end if;
  ${recordAccess(names, names.manage, "v_row.tenant", fail("INVENTORY_TRANSFER_NOT_FOUND", "transfer not found", "P0002"))}`;

  const s = columns(ctx, "serials");

  // Takes each line out of the source and records the lots it took, so the
  // stock arrives in the same lots with the same serial numbers.
  const shipLines = (name: string): string => `for v_line in
    select x.${tl("variant")} as variant, x.${tl("quantity")} as quantity, x.${tl("detail")} as detail
    from ${lines} x where x.${tl("transfer")} = ${name}.transfer
  loop
    v_movement := ${moveStock(ctx, { tenant: "v_row.tenant", variant: "v_line.variant", location: "v_row.from_location", quantity: "-v_line.quantity", reason: "'transfer_out'", referenceType: "'transfer'", referenceId: `${name}.transfer::text`, detail: "v_line.detail" })};
    update ${lines} x set ${tl("detail")} = jsonb_strip_nulls(jsonb_build_object('serials', v_line.detail -> 'serials',
      'parts', ${movementLots(ctx, "v_movement")}))
    where x.${tl("transfer")} = ${name}.transfer and x.${tl("variant")} = v_line.variant;
  end loop;`;

  // Puts the lots a shipped transfer took into a location.
  const replayLines = (name: string, location: string): string => `for v_line in
    select x.${tl("variant")} as variant, x.${tl("quantity")} as quantity, x.${tl("detail")} as detail
    from ${lines} x where x.${tl("transfer")} = ${name}.transfer
  loop
    for v_part in
      select nullif(p ->> 'lotId', '')::uuid as lot, (p ->> 'quantity')::numeric as quantity
      from jsonb_array_elements(coalesce(v_line.detail -> 'parts', jsonb_build_array(jsonb_build_object('quantity', v_line.quantity)))) p
    loop
      perform ${moveStock(ctx, {
        tenant: "v_row.tenant",
        variant: "v_line.variant",
        location,
        quantity: "v_part.quantity",
        reason: "'transfer_in'",
        referenceType: "'transfer'",
        referenceId: `${name}.transfer::text`,
        detail: `jsonb_strip_nulls(jsonb_build_object('lotId', v_part.lot, 'serials', (select jsonb_agg(z.${s("serial")}) from ${ctx.table("serials")} z
          where z.${s("variant")} = v_line.variant and z.${s("serial")} in (select jsonb_array_elements_text(v_line.detail -> 'serials'))
            and z.${s("lot")} is not distinct from v_part.lot)))`,
      })};
    end loop;
  end loop;`;

  const event = (type: string, name: string, status: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.tenant, 'id', ${name}.transfer, 'from', v_row.from_location, 'to', v_row.to_location, 'status', ${status})`,
      subject: `'stock-transfers/' || ${name}.transfer::text`,
      tenant: "v_row.tenant",
      audit: false,
    });

  const statusError = fail(
    "INVENTORY_TRANSFER_STATUS",
    "the transfer can't do this in its current status",
    "55000",
  );

  return `
-- Drafts a transfer of stock between two locations of one organization.
-- lines: [{ "variantId": uuid, "quantity": n, "detail"?: { binId, lotId,
-- serials } }]; detail picks the stock to take, as for move_stock.
create or replace function ${fn("create_transfer")}(tenant ${ctx.idType}, from_location uuid, to_location uuid, lines jsonb, note text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  ${guard(names.scope, names.manage, "create_transfer.tenant")}
  if create_transfer.from_location is not distinct from create_transfer.to_location then
    ${fail("INVENTORY_TRANSFER_SAME_LOCATION", "a transfer needs two different locations", "22023")}
  end if;
  if (select count(*) from ${locations} x where x.${l("id")} in (create_transfer.from_location, create_transfer.to_location) and x.${l("tenant")} = create_transfer.tenant) <> 2 then
    ${fail("INVENTORY_LOCATION_NOT_FOUND", "location not found in this organization", "P0002")}
  end if;
  ${linesCheck("create_transfer.lines", "variantId")}
  ${linesVariantCheck(ctx, "create_transfer.lines", "create_transfer.tenant")}
  insert into ${transfers} (${t("tenant")}, ${t("from")}, ${t("to")}, ${t("note")})
  values (create_transfer.tenant, create_transfer.from_location, create_transfer.to_location, create_transfer.note)
  returning ${t("id")} into v_id;
  insert into ${lines} (${tl("tenant")}, ${tl("transfer")}, ${tl("variant")}, ${tl("quantity")}, ${tl("detail")})
  select create_transfer.tenant, v_id, (e ->> 'variantId')::uuid, (e ->> 'quantity')::numeric,
    case when jsonb_typeof(e -> 'detail') = 'object' then e -> 'detail' end
  from jsonb_array_elements(create_transfer.lines) e;
  return jsonb_build_object('id', v_id, 'status', 'draft');
end;
$$;
${userGrant(`${fn("create_transfer")}(${ctx.idType}, uuid, uuid, jsonb, text)`)}

-- Takes a draft transfer's stock out of its source location.
create or replace function ${fn("ship_transfer")}(transfer uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_line record;
  v_movement uuid;
begin
  ${load("ship_transfer")}
  if v_row.status <> 'draft' then
    ${statusError}
  end if;
  ${shipLines("ship_transfer")}
  update ${transfers} x set ${t("status")} = ${ctx.value("transfers", "status", "in_transit")}, ${t("shippedAt")} = now() where x.${t("id")} = ship_transfer.transfer;
  ${event("transfer.shipped", "ship_transfer", "'in_transit'")}
  return true;
end;
$$;
${userGrant(`${fn("ship_transfer")}(uuid)`)}

-- Puts an in-transit transfer's stock into its destination.
create or replace function ${fn("receive_transfer")}(transfer uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_line record;
  v_part record;
begin
  ${load("receive_transfer")}
  if v_row.status <> 'in_transit' then
    ${statusError}
  end if;
  ${replayLines("receive_transfer", "v_row.to_location")}
  update ${transfers} x set ${t("status")} = ${ctx.value("transfers", "status", "received")}, ${t("receivedAt")} = now() where x.${t("id")} = receive_transfer.transfer;
  ${event("transfer.received", "receive_transfer", "'received'")}
  return true;
end;
$$;
${userGrant(`${fn("receive_transfer")}(uuid)`)}

-- Cancels a draft or in-transit transfer; in-transit stock goes back to the source.
create or replace function ${fn("cancel_transfer")}(transfer uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_line record;
  v_part record;
begin
  ${load("cancel_transfer")}
  if v_row.status not in ('draft', 'in_transit') then
    ${statusError}
  end if;
  if v_row.status = 'in_transit' then
    ${replayLines("cancel_transfer", "v_row.from_location")}
  end if;
  update ${transfers} x set ${t("status")} = ${ctx.value("transfers", "status", "cancelled")} where x.${t("id")} = cancel_transfer.transfer;
  ${event("transfer.cancelled", "cancel_transfer", "'cancelled'")}
  return true;
end;
$$;
${userGrant(`${fn("cancel_transfer")}(uuid)`)}
`;
}

export function purchaseOrderFunctions(
  ctx: BlockSqlContext,
  names: InventoryNames,
): string {
  if (!purchaseOrderWrites(ctx)) {
    return "";
  }

  const { fn } = names;
  const orders = ctx.table("purchaseOrders");
  const lines = ctx.table("purchaseOrderLines");
  const levels = ctx.table("levels");
  const locations = locationsOf(ctx).table;
  const po = columns(ctx, "purchaseOrders");
  const pl = columns(ctx, "purchaseOrderLines");
  const lv = columns(ctx, "levels");
  const l = locationsOf(ctx).col;
  const currencyUnits = ctx.of("catalog").fn("currency_minor_units");
  const receipt = receiptSql(ctx);

  // A supplier that names a contacts party marked blocked gets no order.
  const blocked = (id: string, tenant: string): string =>
    supplierBlockedSql(ctx, id, tenant);

  // A drop-ship purchase order made from a sales order: the supplier ships to
  // the customer, so its receipts fulfill the order and move no stock.
  const dropShip =
    linked(ctx, "orders") !== undefined && dropShipReceipts(ctx)
      ? {
          field: `,
    x.${po("originType")} is not distinct from 'order' and x.${po("originId")} is not null as drop_ship`,
          receive: ctx.of("orders").fn("receive_drop_ship"),
        }
      : undefined;

  const load = (
    name: string,
  ): string => `select x.${po("tenant")} as tenant, x.${po("location")} as location, ${ctx.label("purchaseOrders", "status", `x.${po("status")}`)} as status,
    x.${po("supplierType")} as supplier_type, x.${po("supplierId")} as supplier_id, x.${po("currency")} as currency${dropShip?.field ?? ""}
  into v_row from ${orders} x where x.${po("id")} = ${name}.purchase_order for update;
  if not found then
    ${fail("INVENTORY_PURCHASE_ORDER_NOT_FOUND", "purchase order not found", "P0002")}
  end if;
  ${recordAccess(names, names.purchase, "v_row.tenant", fail("INVENTORY_PURCHASE_ORDER_NOT_FOUND", "purchase order not found", "P0002"))}`;

  const event = (type: string, name: string, status: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.tenant, 'id', ${name}.purchase_order, 'locationId', v_row.location, 'status', ${status}, 'supplierType', v_row.supplier_type, 'supplierId', v_row.supplier_id)`,
      subject: `'purchase-orders/' || ${name}.purchase_order::text`,
      tenant: "v_row.tenant",
      audit: false,
    });

  const saved = (type: string): string =>
    ctx.record({
      type,
      payload:
        "jsonb_build_object('organizationId', upsert_purchase_order.tenant, 'id', v_id, 'locationId', upsert_purchase_order.location, 'status', 'draft', 'supplierType', upsert_purchase_order.supplier_type, 'supplierId', upsert_purchase_order.supplier_id)",
      subject: "'purchase-orders/' || v_id::text",
      tenant: "upsert_purchase_order.tenant",
      audit: false,
    });

  // Empty when neither an outbox nor the audit module keeps it.
  const savedEvent =
    saved("purchase_order.created") === ""
      ? ""
      : `
  if upsert_purchase_order.purchase_order is null then
    ${saved("purchase_order.created")}
  else
    ${saved("purchase_order.updated")}
  end if;`;

  // Units a line gave up before they were received, when the table keeps them.
  const canceledOn = ctx.has("purchaseOrderLines", "quantityCanceled");

  const canceled = (alias: string): string =>
    canceledOn ? ` - ${alias}.${pl("quantityCanceled")}` : "";

  // With options.overReceipt a line can hold more than it owes, so what is
  // still owed counts no lower than 0.
  const tolerance = overReceipt(ctx);

  const owedOf = (expression: string): string =>
    tolerance === undefined ? expression : `greatest(${expression}, 0)`;

  const numbered = ctx.has("purchaseOrders", "number");

  // Tax lines exist when the line carries a rate and the table is there.
  const taxLines =
    ctx.hasTable("purchaseOrderTaxLines") &&
    ctx.has("purchaseOrderLines", "taxRateBps");

  const pt = columns(ctx, "purchaseOrderTaxLines");
  const taxTable = taxLines ? ctx.table("purchaseOrderTaxLines") : "";

  const codeOn =
    taxLines &&
    ctx.has("purchaseOrderTaxLines", "taxCode") &&
    ctx.has("purchaseOrderLines", "taxCode");

  // Each line's net is its rounded quantity times cost and its tax that net at
  // the line's rate, rounded; the tax lines add those up per code and rate.
  const rebuildTaxLines = taxLines
    ? `
  delete from ${taxTable} x where x.${pt("order")} = v_id;
  insert into ${taxTable} (${pt("tenant")}, ${pt("order")}${codeOn ? `, ${pt("taxCode")}` : ""}, ${pt("taxRateBps")}, ${pt("net")}, ${pt("tax")}, ${pt("gross")})
  select upsert_purchase_order.tenant, v_id${codeOn ? `, g.code` : ""}, g.rate, sum(g.net), sum(g.tax), sum(g.net + g.tax)
  from (
    select ${codeOn ? `nullif(trim(e ->> 'taxCode'), '') as code, ` : ""}coalesce((e ->> 'taxRateBps')::integer, 0) as rate,
      round((e ->> 'quantity')::numeric * (e ->> 'unitCost')::bigint)::bigint as net,
      round((e ->> 'quantity')::numeric * (e ->> 'unitCost')::bigint * coalesce((e ->> 'taxRateBps')::integer, 0) / 10000.0)::bigint as tax
    from jsonb_array_elements(upsert_purchase_order.lines) e
  ) g
  where g.rate > 0
  group by ${codeOn ? "g.code, " : ""}g.rate;`
    : "";

  const taxReader = taxLines
    ? `
-- The tax of a purchase order per code and rate, with the order's currency.
-- Amounts are text in minor units.
create or replace function ${fn("purchase_order_tax_lines")}(purchase_order uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row record;
begin
  select x.${po("tenant")} as tenant, x.${po("currency")} as currency into v_row
  from ${orders} x where x.${po("id")} = purchase_order_tax_lines.purchase_order;
  if not found or not (auth.role() = 'service_role' or ${ctx.scope.can("v_row.tenant", names.read)}) then
    ${fail("INVENTORY_PURCHASE_ORDER_NOT_FOUND", "purchase order not found", "P0002")}
  end if;
  return jsonb_build_object('currency', v_row.currency::text, 'lines', coalesce((
    select jsonb_agg(jsonb_build_object(${codeOn ? `'taxCode', z.${pt("taxCode")}, ` : ""}'taxRateBps', z.${pt("taxRateBps")},
      'net', z.${pt("net")}::text, 'tax', z.${pt("tax")}::text, 'gross', z.${pt("gross")}::text) order by z.${pt("taxRateBps")}${codeOn ? `, z.${pt("taxCode")}` : ""})
    from ${taxTable} z where z.${pt("order")} = purchase_order_tax_lines.purchase_order), '[]'::jsonb));
end;
$$;
${userGrant(`${fn("purchase_order_tax_lines")}(uuid)`)}
`
    : "";

  const statusError = fail(
    "INVENTORY_PURCHASE_ORDER_STATUS",
    "the purchase order can't do this in its current status",
    "55000",
  );

  return `
-- Creates a draft purchase order (purchase_order null) or replaces a draft's
-- fields and lines. lines: [{ "variantId": uuid, "quantity": n, "unitCost": "minor units"
-- }], and per line "taxRateBps" and "taxCode" when the order keeps tax lines.
-- supplier_type and supplier_id name a config.recordTypes record, or are both null.
${numbered ? `drop function if exists ${fn("upsert_purchase_order")}(${ctx.idType}, uuid, uuid, text, text, text, timestamptz, jsonb, text);\n` : ""}create or replace function ${fn("upsert_purchase_order")}(tenant ${ctx.idType}, purchase_order uuid, location uuid, supplier_type text, supplier_id text, currency text, expected_at timestamptz, lines jsonb, note text${numbered ? ", number text default null" : ""})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := upsert_purchase_order.purchase_order;${numbered ? "\n  v_number text := nullif(btrim(upsert_purchase_order.number), '');" : ""}
begin
  ${guard(names.scope, names.purchase, "upsert_purchase_order.tenant")}
  if not exists (select 1 from ${locations} x where x.${l("id")} = upsert_purchase_order.location and x.${l("tenant")} = upsert_purchase_order.tenant) then
    ${fail("INVENTORY_LOCATION_NOT_FOUND", "location not found in this organization", "P0002")}
  end if;
  if (upsert_purchase_order.supplier_type is null) <> (upsert_purchase_order.supplier_id is null) then
    ${fail("INVENTORY_SUPPLIER_INVALID", "supplier_type and supplier_id go together", "22023")}
  end if;${blocked("upsert_purchase_order.supplier_id", "upsert_purchase_order.tenant")}
${
  numbered
    ? `  if v_number is not null and length(v_number) > 50 then
    ${fail("INVENTORY_PURCHASE_ORDER_NUMBER_INVALID", "a purchase order number is up to 50 characters", "22023")}
  end if;
`
    : ""
}  if upsert_purchase_order.currency is null or ${currencyUnits}(upsert_purchase_order.currency) is null then
    ${fail("INVENTORY_CURRENCY_INVALID", "the currency must be an ISO 4217 code", "22023")}
  end if;
  ${linesCheck("upsert_purchase_order.lines", "variantId", `\n        or coalesce(e ->> 'unitCost', '') !~ ${UNIT_COST}${taxLines ? `\n        or (e ? 'taxRateBps' and coalesce(e ->> 'taxRateBps', '') !~ '^[0-9]{1,6}$')\n        or (e ? 'taxRateBps' and coalesce(e ->> 'taxRateBps', '0') ~ '^[0-9]{1,6}$' and (e ->> 'taxRateBps')::integer > 100000)` : ""}`, repeatVariants(ctx))}
  ${linesVariantCheck(ctx, "upsert_purchase_order.lines", "upsert_purchase_order.tenant")}
  if v_id is null then
    insert into ${orders} (${po("tenant")}, ${po("location")}, ${po("supplierType")}, ${po("supplierId")}, ${po("currency")}, ${po("expectedAt")}, ${po("note")}${numbered ? `, ${po("number")}` : ""})
    values (upsert_purchase_order.tenant, upsert_purchase_order.location, upsert_purchase_order.supplier_type, upsert_purchase_order.supplier_id,
      upsert_purchase_order.currency, upsert_purchase_order.expected_at, upsert_purchase_order.note${numbered ? ", v_number" : ""})
    returning ${po("id")} into v_id;
  else
    perform 1 from ${orders} x where x.${po("id")} = v_id and x.${po("tenant")} = upsert_purchase_order.tenant for update;
    if not found then
      ${fail("INVENTORY_PURCHASE_ORDER_NOT_FOUND", "purchase order not found", "P0002")}
    end if;
    update ${orders} x set ${po("location")} = upsert_purchase_order.location, ${po("supplierType")} = upsert_purchase_order.supplier_type,
      ${po("supplierId")} = upsert_purchase_order.supplier_id, ${po("currency")} = upsert_purchase_order.currency,
      ${po("expectedAt")} = upsert_purchase_order.expected_at, ${po("note")} = upsert_purchase_order.note,${numbered ? ` ${po("number")} = coalesce(v_number, x.${po("number")}),` : ""} ${po("updatedAt")} = now()
    where x.${po("id")} = v_id and ${ctx.is("purchaseOrders", "status", `x.${po("status")}`, ["draft"])};
    if not found then
      ${fail("INVENTORY_PURCHASE_ORDER_LOCKED", "only a draft purchase order can change", "55000")}
    end if;
    delete from ${lines} x where x.${pl("order")} = v_id;
  end if;
  insert into ${lines} (${pl("tenant")}, ${pl("order")}, ${pl("variant")}, ${pl("quantity")}, ${pl("unitCost")}${taxLines ? `, ${pl("taxRateBps")}${ctx.has("purchaseOrderLines", "taxCode") ? `, ${pl("taxCode")}` : ""}` : ""})
  select upsert_purchase_order.tenant, v_id, (e ->> 'variantId')::uuid, (e ->> 'quantity')::numeric, (e ->> 'unitCost')::bigint${taxLines ? `, ${lineRateValue(ctx, "purchaseOrderLines", "taxRateBps", "(e ->> 'taxRateBps')::integer")}${ctx.has("purchaseOrderLines", "taxCode") ? ", nullif(trim(e ->> 'taxCode'), '')" : ""}` : ""}
  from jsonb_array_elements(upsert_purchase_order.lines) e;${taxLines ? rebuildTaxLines : ""}${savedEvent}
  return jsonb_build_object('id', v_id, 'status', 'draft'${numbered ? `, 'number', (select x.${po("number")} from ${orders} x where x.${po("id")} = v_id)` : ""});${
    numbered
      ? `
exception when unique_violation then
  ${fail("INVENTORY_PURCHASE_ORDER_NUMBER_TAKEN", "another purchase order has this number", "23505")}`
      : ""
  }
end;
$$;
${userGrant(`${fn("upsert_purchase_order")}(${ctx.idType}, uuid, uuid, text, text, text, timestamptz, jsonb, text${numbered ? ", text" : ""})`)}
${taxReader}
-- Sends a draft purchase order: its quantities count as incoming at its location.
-- An order without a number gets the next one: one more than the organization's
-- highest all-digit number, under a transaction lock.
-- @bsb-human-only
create or replace function ${fn("place_purchase_order")}(purchase_order uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;${numbered ? "\n  v_number text;" : ""}
begin
  ${load("place_purchase_order")}
  if v_row.status <> 'draft' then
    ${statusError}
  end if;${blocked("v_row.supplier_id", "v_row.tenant")}${
    numbered
      ? `
  select x.${po("number")} into v_number from ${orders} x where x.${po("id")} = place_purchase_order.purchase_order;
  if v_number is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row.tenant::text || ':inventory:purchase_order', 0));
    select (coalesce(max(case when y.${po("number")} ~ '^[0-9]{1,15}$' then y.${po("number")}::bigint end), 0) + 1)::text into v_number
    from ${orders} y where y.${po("tenant")} = v_row.tenant;
  end if;`
      : ""
  }
  insert into ${levels} as x (${lv("tenant")}, ${lv("variant")}, ${lv("location")}, ${lv("incoming")})
  select v_row.tenant, y.${pl("variant")}, v_row.location, sum(y.${pl("quantity")})
  from ${lines} y where y.${pl("order")} = place_purchase_order.purchase_order
  group by y.${pl("variant")}
  on conflict (${lv("variant")}, ${lv("location")}) do update
    set ${lv("incoming")} = x.${lv("incoming")} + excluded.${lv("incoming")}, ${lv("updatedAt")} = now();
  update ${orders} x set ${po("status")} = ${ctx.value("purchaseOrders", "status", "ordered")}, ${po("placedAt")} = now(),${numbered ? ` ${po("number")} = v_number,` : ""} ${po("updatedAt")} = now()
  where x.${po("id")} = place_purchase_order.purchase_order;
  ${event("purchase_order.placed", "place_purchase_order", "'ordered'")}
  return true;
end;
$$;
${userGrant(`${fn("place_purchase_order")}(uuid)`)}

-- Receives some or all of a placed order's lines into stock.
-- lines: [{ "lineId": uuid, "quantity": n, "lot"?: { code, expiresOn },
-- "lotId"?, "binId"?, "serials"?, "country"?, "netMassKg"? }]; the line's unit cost feeds the
-- variant's weighted average cost. Lines left short stay on
-- backorder until a later receipt or a cancel. Returns the new status and
-- the quantity still on backorder${receipt.result === "" ? "" : ", plus receiptId: the goods receipt of\n-- this delivery"}.
create or replace function ${fn("receive_purchase_order")}(purchase_order uuid, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_line record;
  v_backordered numeric;
  v_status text;${receipt.declare}
begin
  ${load("receive_purchase_order")}
  if v_row.status not in ('ordered', 'partially_received') then
    ${statusError}
  end if;
  ${linesCheck("receive_purchase_order.lines", "lineId")}${receipt.start}
  for v_line in
    select y.${pl("id")} as id, y.${pl("variant")} as variant, y.${pl("quantity")}${canceled("y")} as ordered,
      y.${pl("received")} as received, (e ->> 'quantity')::numeric as quantity, y.${pl("unitCost")} as unit_cost,
      jsonb_strip_nulls(jsonb_build_object('lot', e -> 'lot', 'lotId', e -> 'lotId', 'binId', e -> 'binId', 'serials', e -> 'serials', 'country', e -> 'country', 'netMassKg', e -> 'netMassKg')) as detail
    from jsonb_array_elements(receive_purchase_order.lines) e
    left join ${lines} y on y.${pl("id")} = (e ->> 'lineId')::uuid and y.${pl("order")} = receive_purchase_order.purchase_order
  loop
    if v_line.id is null then
      ${fail("INVENTORY_LINE_NOT_FOUND", "a line isn't on this purchase order", "P0002")}
    end if;
${
  tolerance === Number.POSITIVE_INFINITY
    ? ""
    : `    if v_line.received + v_line.quantity > ${tolerance === undefined ? "v_line.ordered" : `v_line.ordered + v_line.ordered * ${tolerance} / 100.0`} then
      ${tolerance === undefined ? fail("INVENTORY_OVER_RECEIPT", "a line would receive more than was ordered", "22023") : fail("INVENTORY_OVER_RECEIPT", "a line would receive more than the over-receipt tolerance allows", "22023")}
    end if;
`
}    update ${lines} y set ${pl("received")} = y.${pl("received")} + v_line.quantity where y.${pl("id")} = v_line.id;
    update ${levels} x set ${lv("incoming")} = greatest(x.${lv("incoming")} - ${tolerance === undefined ? "v_line.quantity" : "least(v_line.quantity, greatest(v_line.ordered - v_line.received, 0))"}, 0), ${lv("updatedAt")} = now()
    where x.${lv("variant")} = v_line.variant and x.${lv("location")} = v_row.location;
    ${(() => {
      const move = `perform ${moveStock(ctx, { tenant: "v_row.tenant", variant: "v_line.variant", location: "v_row.location", quantity: "v_line.quantity", reason: "'receipt'", referenceType: "'purchase_order'", referenceId: "receive_purchase_order.purchase_order::text", detail: "v_line.detail || jsonb_build_object('unitCost', v_line.unit_cost::text, 'currency', v_row.currency::text)" })};`;

      return dropShip === undefined
        ? move
        : `if v_row.drop_ship then
      perform ${dropShip.receive}(receive_purchase_order.purchase_order, v_line.variant, v_line.quantity);
    else
      ${move}
    end if;`;
    })()}${receipt.line}
  end loop;
  select coalesce(sum(${owedOf(`y.${pl("quantity")}${canceled("y")} - y.${pl("received")}`)}), 0) into v_backordered
  from ${lines} y where y.${pl("order")} = receive_purchase_order.purchase_order;
  v_status := case when v_backordered = 0 then 'received' else 'partially_received' end;
  update ${orders} x set ${po("status")} = ${ctx.cast("purchaseOrders", "status", "v_status")}, ${po("updatedAt")} = now()
  where x.${po("id")} = receive_purchase_order.purchase_order;
  ${event("purchase_order.received", "receive_purchase_order", "v_status")}${receipt.finish}
  return jsonb_build_object('status', v_status, 'backordered', v_backordered${receipt.result});
end;
$$;
${userGrant(`${fn("receive_purchase_order")}(uuid, jsonb)`)}


${
  canceledOn
    ? `
-- Gives up part of what is still owed on some lines of a placed order, for a
-- supplier that can't deliver it all. lines: [{ "lineId": uuid, "quantity": n }];
-- each quantity is at most what the line still owes. The units stop counting as
-- incoming. An order with nothing left owed becomes received, or cancelled when
-- nothing was received. Returns the new status and the quantity still on
-- backorder.
create or replace function ${fn("cancel_purchase_order_quantity")}(purchase_order uuid, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_line record;
  v_backordered numeric;
  v_received numeric;
  v_status text;
begin
  ${load("cancel_purchase_order_quantity")}
  if v_row.status not in ('ordered', 'partially_received') then
    ${statusError}
  end if;
  ${linesCheck("cancel_purchase_order_quantity.lines", "lineId")}
  for v_line in
    select y.${pl("id")} as id, y.${pl("variant")} as variant,
      y.${pl("quantity")} - y.${pl("quantityCanceled")} - y.${pl("received")} as owed, (e ->> 'quantity')::numeric as quantity
    from jsonb_array_elements(cancel_purchase_order_quantity.lines) e
    left join ${lines} y on y.${pl("id")} = (e ->> 'lineId')::uuid and y.${pl("order")} = cancel_purchase_order_quantity.purchase_order
  loop
    if v_line.id is null then
      ${fail("INVENTORY_LINE_NOT_FOUND", "a line isn't on this purchase order", "P0002")}
    end if;
    if v_line.quantity > v_line.owed then
      ${fail("INVENTORY_OVER_CANCEL", "a line would cancel more than it still owes", "22023")}
    end if;
    update ${lines} y set ${pl("quantityCanceled")} = y.${pl("quantityCanceled")} + v_line.quantity where y.${pl("id")} = v_line.id;
    update ${levels} x set ${lv("incoming")} = greatest(x.${lv("incoming")} - v_line.quantity, 0), ${lv("updatedAt")} = now()
    where x.${lv("variant")} = v_line.variant and x.${lv("location")} = v_row.location;
  end loop;
  select coalesce(sum(${owedOf(`y.${pl("quantity")} - y.${pl("quantityCanceled")} - y.${pl("received")}`)}), 0), coalesce(sum(y.${pl("received")}), 0)
  into v_backordered, v_received from ${lines} y where y.${pl("order")} = cancel_purchase_order_quantity.purchase_order;
  v_status := case when v_backordered > 0 then v_row.status when v_received > 0 then 'received' else 'cancelled' end;
  update ${orders} x set ${po("status")} = ${ctx.cast("purchaseOrders", "status", "v_status")}, ${po("updatedAt")} = now()
  where x.${po("id")} = cancel_purchase_order_quantity.purchase_order;
  ${event("purchase_order.line_cancelled", "cancel_purchase_order_quantity", "v_status")}
  return jsonb_build_object('status', v_status, 'backordered', v_backordered);
end;
$$;
${userGrant(`${fn("cancel_purchase_order_quantity")}(uuid, jsonb)`)}
`
    : ""
}
-- Cancels a purchase order that isn't fully received; what's still on
-- backorder stops counting as incoming.
create or replace function ${fn("cancel_purchase_order")}(purchase_order uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
begin
  ${load("cancel_purchase_order")}
  if v_row.status not in ('draft', 'ordered', 'partially_received') then
    ${statusError}
  end if;
  if v_row.status <> 'draft' then
    update ${levels} x set ${lv("incoming")} = greatest(x.${lv("incoming")} - y.owed, 0), ${lv("updatedAt")} = now()
    from (select z.${pl("variant")} as variant, sum(${owedOf(`z.${pl("quantity")}${canceled("z")} - z.${pl("received")}`)}) as owed
      from ${lines} z where z.${pl("order")} = cancel_purchase_order.purchase_order group by z.${pl("variant")}) y
    where x.${lv("variant")} = y.variant and x.${lv("location")} = v_row.location;
  end if;
  update ${orders} x set ${po("status")} = ${ctx.value("purchaseOrders", "status", "cancelled")}, ${po("updatedAt")} = now()
  where x.${po("id")} = cancel_purchase_order.purchase_order;
  ${event("purchase_order.cancelled", "cancel_purchase_order", "'cancelled'")}
  return true;
end;
$$;
${userGrant(`${fn("cancel_purchase_order")}(uuid)`)}
${
  closedStatus(ctx)
    ? `
-- Closes a placed purchase order short (options.closedStatus): the supplier
-- sends nothing more, so what is still on backorder stops counting as
-- incoming. What was received stays. A received order can be closed too.
create or replace function ${fn("close_purchase_order")}(purchase_order uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
begin
  ${load("close_purchase_order")}
  if v_row.status not in ('ordered', 'partially_received', 'received') then
    ${statusError}
  end if;
  update ${levels} x set ${lv("incoming")} = greatest(x.${lv("incoming")} - y.owed, 0), ${lv("updatedAt")} = now()
  from (select z.${pl("variant")} as variant, sum(greatest(z.${pl("quantity")}${canceled("z")} - z.${pl("received")}, 0)) as owed
    from ${lines} z where z.${pl("order")} = close_purchase_order.purchase_order group by z.${pl("variant")}) y
  where x.${lv("variant")} = y.variant and x.${lv("location")} = v_row.location and y.owed > 0;
  update ${orders} x set ${po("status")} = ${ctx.value("purchaseOrders", "status", "closed")}, ${po("updatedAt")} = now()
  where x.${po("id")} = close_purchase_order.purchase_order;
  ${event("purchase_order.closed", "close_purchase_order", "'closed'")}
  return true;
end;
$$;
${userGrant(`${fn("close_purchase_order")}(uuid)`)}
`
    : ""
}`;
}
