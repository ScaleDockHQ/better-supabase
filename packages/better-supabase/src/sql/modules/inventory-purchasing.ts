import type { BlockSqlContext } from "../context.ts";
import type { PURCHASE_ORDER_TIMES } from "./inventory-purchase-lines.ts";
import type { InventoryNames } from "./inventory-stock.ts";

import { sqlString } from "../../core/template.ts";
import { isDocumentType, storedType } from "../document-type.ts";
import { lineRateValue } from "../line-items-sql.ts";
import {
  loadRecord,
  loadRecordUnguarded,
  requireRow,
  requireTouched,
} from "../record-guard.ts";
import {
  extraFieldsArg,
  fail,
  insertExtraColumns,
  serviceGrant,
  updateExtraColumns,
  userGrant,
} from "../shared.ts";
import { movementLots } from "./inventory-ledger.ts";
import { receiptSql } from "./inventory-procurement.ts";
import {
  closedStatus,
  confirmsOverReceipt,
  hasOrderTime,
  linesCheck,
  linesVariantCheck,
  optionalPurchaseLocation,
  orderHas,
  overReceipt,
  purchaseExtras,
  purchaseOrderMode,
  purchaseSupplier,
  purchaseSupplierSql,
  repeatVariants,
  UNIT_COST,
  UUID,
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

  const load = (name: string): string =>
    loadRecord(
      `select x.${t("tenant")} as tenant, x.${t("from")} as from_location, x.${t("to")} as to_location, ${ctx.label("transfers", "status", `x.${t("status")}`)} as status
  into v_row from ${transfers} x where x.${t("id")} = ${name}.transfer for update;`,
      fail("INVENTORY_TRANSFER_NOT_FOUND", "transfer not found", "P0002"),
      recordAccess(
        names,
        names.manage,
        "v_row.tenant",
        fail("INVENTORY_TRANSFER_NOT_FOUND", "transfer not found", "P0002"),
      ),
    );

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
  const mode = purchaseOrderMode(ctx);

  if (mode === undefined) {
    return "";
  }

  // In `unchecked` mode the app's own functions are the only callers: each
  // function has its own name, checks no permission and is the service role's.
  const checked = mode === "checked";

  const named = (name: string): string =>
    checked ? name : `${name}_unchecked`;

  const grant = checked ? userGrant : serviceGrant;
  const human = checked ? "-- @bsb-human-only\n" : "";
  const save = named("upsert_purchase_order");
  const place = named("place_purchase_order");
  const receive = named("receive_purchase_order");
  const cancelQuantity = named("cancel_purchase_order_quantity");
  const cancel = named("cancel_purchase_order");
  const close = named("close_purchase_order");
  const supplier = purchaseSupplierSql(ctx);
  const fixedSupplier = purchaseSupplier(ctx);
  const typed = orderHas(ctx, "supplierType");
  const optionalLocation = optionalPurchaseLocation(ctx);
  const rated = ctx.has("purchaseOrders", "exchangeRate");
  const confirms = confirmsOverReceipt(ctx);
  const orderExtras = purchaseExtras(ctx, "purchaseOrders");
  const lineExtras = purchaseExtras(ctx, "purchaseOrderLines");
  const fieldsArg = extraFieldsArg(orderExtras);

  // The key an action checks: its own when the app names one, else the one
  // key of every purchase order write.
  const key = (action: string): string => {
    const own = ctx.namedKey(action);

    return own === undefined ? names.purchase : sqlString(own);
  };

  // `, "closed_at" = now()` for a time the app maps, kept once it is set.
  const stamp = (
    time: (typeof PURCHASE_ORDER_TIMES)[number],
    when?: string,
  ): string => {
    if (!hasOrderTime(ctx, time)) {
      return "";
    }

    const at = po(time);
    const now = `coalesce(x.${at}, now())`;

    return ` ${at} = ${when === undefined ? now : `case when ${when} then ${now} else x.${at} end`},`;
  };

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
  const receipt = receiptSql(ctx, receive);

  // A supplier that names a contacts party marked blocked gets no order.
  const blocked = (id: string, tenant: string): string =>
    supplierBlockedSql(ctx, id, tenant);

  // A drop-ship purchase order made from a sales order: the supplier ships to
  // the customer, so its receipts fulfill the order and move no stock.
  const dropShip =
    checked && linked(ctx, "orders") !== undefined && dropShipReceipts(ctx)
      ? {
          field: `,
    coalesce(${isDocumentType(`x.${po("originType")}`, storedType(ctx.of("orders"), "orders", "order"))}, false) and x.${po("originId")} is not null as drop_ship`,
          receive: ctx.of("orders").fn("receive_drop_ship"),
        }
      : undefined;

  const missing = fail(
    "INVENTORY_PURCHASE_ORDER_NOT_FOUND",
    "purchase order not found",
    "P0002",
  );

  const load = (name: string, action: string): string =>
    `${loadRecordUnguarded(
      `select x.${po("tenant")} as tenant, x.${po("location")} as location, ${ctx.label("purchaseOrders", "status", `x.${po("status")}`)} as status,
    ${supplier.type("x")} as supplier_type, ${supplier.id("x")} as supplier_id, x.${po("currency")} as currency${rated ? `, x.${po("exchangeRate")} as exchange_rate` : ""}${dropShip?.field ?? ""}
  into v_row from ${orders} x where x.${po("id")} = ${name}.purchase_order for update;`,
      missing,
      "guard in function",
    )}${checked ? `\n  ${recordAccess(names, key(action), "v_row.tenant", missing)}` : ""}`;

  const event = (
    type: string,
    name: string,
    status: string,
    location = "v_row.location",
    keyExpr?: string,
  ): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.tenant, 'id', ${name}.purchase_order, 'locationId', ${location}, 'status', ${status}, 'supplierType', v_row.supplier_type, 'supplierId', v_row.supplier_id)`,
      subject: `'purchase-orders/' || ${name}.purchase_order::text`,
      tenant: "v_row.tenant",
      key:
        keyExpr ??
        `'${type}:' || ${name}.purchase_order::text || ':' || coalesce((${status})::text, '')`,
      row: "v_row",
      audit: false,
    });

  const saved = (type: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${save}.tenant, 'id', v_id, 'locationId', ${save}.location, 'status', 'draft', 'supplierType', ${save}.supplier_type, 'supplierId', ${save}.supplier_id)`,
      subject: "'purchase-orders/' || v_id::text",
      tenant: `${save}.tenant`,
      key: `'${type}:' || v_id::text`,
      audit: false,
    });

  // Empty when neither an outbox nor the audit module keeps it.
  const savedEvent =
    saved("purchase_order.created") === ""
      ? ""
      : `
  if ${save}.purchase_order is null then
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

  // A line's rate and code write whenever the lines table has those columns;
  // summary tax lines exist when the table is there alongside the rate column.
  const lineTaxRate = ctx.has("purchaseOrderLines", "taxRateBps");
  const lineTaxCode = ctx.has("purchaseOrderLines", "taxCode");

  const taxLines = ctx.hasTable("purchaseOrderTaxLines") && lineTaxRate;

  const pt = columns(ctx, "purchaseOrderTaxLines");
  const taxTable = taxLines ? ctx.table("purchaseOrderTaxLines") : "";

  const codeOn =
    taxLines && ctx.has("purchaseOrderTaxLines", "taxCode") && lineTaxCode;

  const lineTaxRateValue = lineTaxRate
    ? (() => {
        const rate = lineRateValue(
          ctx,
          "purchaseOrderLines",
          "taxRateBps",
          "(e ->> 'taxRateBps')::integer",
        );

        return ctx.owns("purchaseOrderLines")
          ? rate
          : `case when e ? 'taxRateBps' then ${rate} else better_supabase.column_default(${sqlString(lines)}, ${sqlString(ctx.colName("purchaseOrderLines", "taxRateBps"))}, (null::${lines}).${pl("taxRateBps")}) end`;
      })()
    : "";

  // A variant costed in another currency than the order's takes the cost at the
  // order's exchange rate, in the minor units of its own currency.
  const it = columns(ctx, "items");

  const costed = rated
    ? `v_cost := v_line.unit_cost;
    v_currency := v_row.currency;
    if v_row.exchange_rate is not null then
      select y.${it("currency")} into v_currency from ${ctx.table("items")} y
      where y.${it("variant")} = v_line.variant and y.${it("costing")} <> 'none' and y.${it("currency")} <> v_row.currency;
      if found then
        v_cost := round(v_line.unit_cost * v_row.exchange_rate * power(10::numeric, ${currencyUnits}(v_currency) - ${currencyUnits}(v_row.currency)), 6);
      else
        v_currency := v_row.currency;
      end if;
    end if;
    `
    : "";

  // Each line's net is its rounded quantity times cost and its tax that net at
  // the line's rate, rounded; the tax lines add those up per code and rate.
  const rebuildTaxLines = taxLines
    ? `
  delete from ${taxTable} x where x.${pt("order")} = v_id;
  insert into ${taxTable} (${pt("tenant")}, ${pt("order")}${codeOn ? `, ${pt("taxCode")}` : ""}, ${pt("taxRateBps")}, ${pt("net")}, ${pt("tax")}, ${pt("gross")})
  select ${save}.tenant, v_id${codeOn ? `, g.code` : ""}, g.rate, sum(g.net), sum(g.tax), sum(g.net + g.tax)
  from (
    select ${codeOn ? `nullif(trim(e ->> 'taxCode'), '') as code, ` : ""}coalesce((e ->> 'taxRateBps')::integer, 0) as rate,
      round((e ->> 'quantity')::numeric * (e ->> 'unitCost')::bigint)::bigint as net,
      round((e ->> 'quantity')::numeric * (e ->> 'unitCost')::bigint * coalesce((e ->> 'taxRateBps')::integer, 0) / 10000.0)::bigint as tax
    from jsonb_array_elements(${save}.lines) e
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

  const baseTypes = `${ctx.idType}, uuid, uuid, text, text, text, timestamptz, jsonb, text`;
  const numberedTypes = `${baseTypes}${numbered ? ", text" : ""}`;
  const ratedTypes = `${numberedTypes}${rated ? ", numeric" : ""}`;
  const saveTypes = `${ratedTypes}${fieldsArg.type}`;

  // The signatures earlier releases and other column mappings created, so a
  // call never matches two overloads.
  const dropOlder = [
    ...new Set([baseTypes, numberedTypes, ratedTypes, `${ratedTypes}, jsonb`]),
  ]
    .filter((types) => types !== saveTypes)
    .map((types) => `drop function if exists ${fn(save)}(${types});\n`)
    .join("");

  const orderFields = insertExtraColumns(orders, orderExtras, "v_fields");

  const lineFields = insertExtraColumns(
    lines,
    lineExtras,
    "coalesce(e -> 'fields', '{}'::jsonb)",
  );

  const supplierType =
    fixedSupplier === undefined
      ? `${save}.supplier_type`
      : `case when ${save}.supplier_id is not null then ${sqlString(fixedSupplier)} end`;

  const saveGuard = (action: string): string =>
    guard(names.scope, key(action), `${save}.tenant`);

  // Creating and replacing a draft can each have a key of their own.
  const splitKeys = key("purchaseCreate") !== key("purchaseUpdate");

  const eitherGuard = splitKeys
    ? `if v_id is null then
    ${saveGuard("purchaseCreate")}
  else
    ${saveGuard("purchaseUpdate")}
  end if;`
    : saveGuard("purchaseCreate");

  const saveAccess = checked ? `\n  ${eitherGuard}` : "";

  const statusError = fail(
    "INVENTORY_PURCHASE_ORDER_STATUS",
    "the purchase order can't do this in its current status",
    "55000",
  );

  return `
-- Creates a draft purchase order (purchase_order null) or replaces a draft's
-- fields and lines. lines: [{ "variantId": uuid, "quantity": n, "unitCost": "minor units"
-- }], and per line "taxRateBps" and "taxCode" when the lines table keeps them.
-- supplier_type and supplier_id name a config.recordTypes record, or are both null.${rated ? "\n-- exchange_rate is what one unit of the order's currency is worth in the\n-- currency the variants are costed in; null keeps the one the draft has." : ""}${lineExtras.length > 0 || orderExtras.length > 0 ? "\n-- fields, on the order and on each line, holds the columns your files add." : ""}
${dropOlder}create or replace function ${fn(save)}(tenant ${ctx.idType}, purchase_order uuid, location uuid, supplier_type text, supplier_id text, currency text, expected_at timestamptz, lines jsonb, note text${numbered ? ", number text default null" : ""}${rated ? ", exchange_rate numeric default null" : ""}${fieldsArg.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := ${save}.purchase_order;${numbered ? `\n  v_number text := nullif(btrim(${save}.number), '');` : ""}${orderExtras.length > 0 ? `\n  v_fields jsonb := coalesce(nullif(${save}.fields, 'null'::jsonb), '{}'::jsonb);` : ""}
begin${saveAccess}
  if ${optionalLocation ? `${save}.location is not null and ` : ""}not exists (select 1 from ${locations} x where x.${l("id")} = ${save}.location and x.${l("tenant")} = ${save}.tenant) then
    ${fail("INVENTORY_LOCATION_NOT_FOUND", "location not found in this organization", "P0002")}
  end if;
  if ${
    fixedSupplier === undefined
      ? `(${save}.supplier_type is null) <> (${save}.supplier_id is null)`
      : `${save}.supplier_type is not null and (${save}.supplier_id is null or ${save}.supplier_type <> ${sqlString(fixedSupplier)})`
  } then
    ${fail("INVENTORY_SUPPLIER_INVALID", fixedSupplier === undefined ? "supplier_type and supplier_id go together" : `supplier_type is ${fixedSupplier} on every purchase order`, "22023")}
  end if;${
    ctx.owns("purchaseOrders")
      ? ""
      : `
  if ${save}.supplier_id is not null and ${supplier.cast(`${save}.supplier_id`)} is null then
    ${fail("INVENTORY_SUPPLIER_INVALID", "supplier_id isn't an id of a supplier", "22023")}
  end if;`
  }${blocked(`${save}.supplier_id`, `${save}.tenant`)}
${
  numbered
    ? `  if v_number is not null and length(v_number) > 50 then
    ${fail("INVENTORY_PURCHASE_ORDER_NUMBER_INVALID", "a purchase order number is up to 50 characters", "22023")}
  end if;
`
    : ""
}${
    rated
      ? `  if ${save}.exchange_rate <= 0 then
    ${fail("INVENTORY_EXCHANGE_RATE_INVALID", "the exchange rate is above zero", "22023")}
  end if;
`
      : ""
  }  if ${save}.currency is null or ${currencyUnits}(${save}.currency) is null then
    ${fail("INVENTORY_CURRENCY_INVALID", "the currency must be an ISO 4217 code", "22023")}
  end if;
  ${linesCheck(`${save}.lines`, "variantId", `\n        or coalesce(e ->> 'unitCost', '') !~ ${UNIT_COST}${lineTaxRate ? `\n        or (e ? 'taxRateBps' and coalesce(e ->> 'taxRateBps', '') !~ '^[0-9]{1,6}$')\n        or (e ? 'taxRateBps' and coalesce(e ->> 'taxRateBps', '0') ~ '^[0-9]{1,6}$' and (e ->> 'taxRateBps')::integer > 100000)` : ""}${lineExtras.length > 0 ? `\n        or coalesce(jsonb_typeof(e -> 'fields'), 'object') not in ('object', 'null')` : ""}`, { repeat: repeatVariants(ctx), empty: true })}
  ${linesVariantCheck(ctx, `${save}.lines`, `${save}.tenant`)}
  if v_id is null then
    insert into ${orders} (${po("tenant")}, ${po("location")}${typed ? `, ${po("supplierType")}` : ""}, ${po("supplierId")}, ${po("currency")}, ${po("expectedAt")}, ${po("note")}${numbered ? `, ${po("number")}` : ""}${orderFields.columns})
    values (${save}.tenant, ${save}.location${typed ? `, ${supplierType}` : ""}, ${supplier.cast(`${save}.supplier_id`)},
      ${save}.currency, ${save}.expected_at, ${save}.note${numbered ? ", v_number" : ""}${orderFields.values})
    returning ${po("id")} into v_id;
  else
    ${requireRow(`perform 1 from ${orders} x where x.${po("id")} = v_id and x.${po("tenant")} = ${save}.tenant for update;`, fail("INVENTORY_PURCHASE_ORDER_NOT_FOUND", "purchase order not found", "P0002"), 4)}
    ${requireTouched(
      `update ${orders} x set ${po("location")} = ${save}.location,${typed ? ` ${po("supplierType")} = ${supplierType},` : ""}
      ${po("supplierId")} = ${supplier.cast(`${save}.supplier_id`)}, ${po("currency")} = ${save}.currency,
      ${po("expectedAt")} = ${save}.expected_at, ${po("note")} = ${save}.note,${numbered ? ` ${po("number")} = coalesce(v_number, x.${po("number")}),` : ""} ${po("updatedAt")} = now()${updateExtraColumns(orders, orderExtras, "v_fields")}
    where x.${po("id")} = v_id and ${ctx.is("purchaseOrders", "status", `x.${po("status")}`, ["draft"])};`,
      fail(
        "INVENTORY_PURCHASE_ORDER_LOCKED",
        "only a draft purchase order can change",
        "55000",
      ),
      4,
    )}
    delete from ${lines} x where x.${pl("order")} = v_id;
  end if;${
    rated
      ? `
  if ${save}.exchange_rate is not null then
    update ${orders} x set ${po("exchangeRate")} = ${save}.exchange_rate where x.${po("id")} = v_id;
  end if;`
      : ""
  }
  insert into ${lines} (${pl("tenant")}, ${pl("order")}, ${pl("variant")}, ${pl("quantity")}, ${pl("unitCost")}${lineTaxRate ? `, ${pl("taxRateBps")}` : ""}${lineTaxCode ? `, ${pl("taxCode")}` : ""}${lineFields.columns})
  select ${save}.tenant, v_id, (e ->> 'variantId')::uuid, (e ->> 'quantity')::numeric, (e ->> 'unitCost')::bigint${lineTaxRate ? `, ${lineTaxRateValue}` : ""}${lineTaxCode ? ", nullif(trim(e ->> 'taxCode'), '')" : ""}${lineFields.values}
  from jsonb_array_elements(${save}.lines) e;${taxLines ? rebuildTaxLines : ""}${savedEvent}
  return jsonb_build_object('id', v_id, 'status', 'draft'${numbered ? `, 'number', (select x.${po("number")} from ${orders} x where x.${po("id")} = v_id)` : ""});${
    numbered
      ? `
exception when unique_violation then
  ${fail("INVENTORY_PURCHASE_ORDER_NUMBER_TAKEN", "another purchase order has this number", "23505")}`
      : ""
  }
end;
$$;
${grant(`${fn(save)}(${saveTypes})`)}
${taxReader}
-- Sends a draft purchase order: its quantities count as incoming at its location${optionalLocation ? ",\n-- when it has one" : ""}.
-- An order without a number gets the next one: one more than the organization's
-- highest all-digit number, under a transaction lock.
${human}create or replace function ${fn(place)}(purchase_order uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;${numbered ? "\n  v_number text;" : ""}
begin
  ${load(place, "purchasePlace")}
  if v_row.status <> 'draft' then
    ${statusError}
  end if;
  if not exists (select 1 from ${lines} y where y.${pl("order")} = ${place}.purchase_order) then
    ${fail("INVENTORY_PURCHASE_ORDER_EMPTY", "a purchase order needs a line before it is placed", "55000")}
  end if;${blocked("v_row.supplier_id", "v_row.tenant")}${
    numbered
      ? `
  select x.${po("number")} into v_number from ${orders} x where x.${po("id")} = ${place}.purchase_order;
  if v_number is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row.tenant::text || ':inventory:purchase_order', 0));
    select (coalesce(max(case when y.${po("number")} ~ '^[0-9]{1,15}$' then y.${po("number")}::bigint end), 0) + 1)::text into v_number
    from ${orders} y where y.${po("tenant")} = v_row.tenant;
  end if;`
      : ""
  }
  insert into ${levels} as x (${lv("tenant")}, ${lv("variant")}, ${lv("location")}, ${lv("incoming")})
  select v_row.tenant, y.${pl("variant")}, v_row.location, sum(y.${pl("quantity")})
  from ${lines} y where y.${pl("order")} = ${place}.purchase_order${optionalLocation ? " and v_row.location is not null" : ""}
  group by y.${pl("variant")}
  on conflict (${lv("variant")}, ${lv("location")}) do update
    set ${lv("incoming")} = x.${lv("incoming")} + excluded.${lv("incoming")}, ${lv("updatedAt")} = now();
  update ${orders} x set ${po("status")} = ${ctx.value("purchaseOrders", "status", "ordered")}, ${po("placedAt")} = now(),${numbered ? ` ${po("number")} = v_number,` : ""} ${po("updatedAt")} = now()
  where x.${po("id")} = ${place}.purchase_order;
  ${event("purchase_order.placed", place, "'ordered'")}
  return true;
end;
$$;
${grant(`${fn(place)}(uuid)`)}

-- Receives some or all of a placed order's lines into stock.
-- lines: [{ "lineId": uuid, "quantity": n, "lot"?: { code, expiresOn },
-- "lotId"?, "binId"?, "serials"?, "country"?, "netMassKg"?, "locationId"?${confirms ? ',\n-- "allowOverReceipt"?' : ""} }]; the line's unit cost feeds the
-- variant's weighted average cost${rated ? ", at the order's exchange rate when the\n-- variant is costed in another currency" : ""}. A line goes to its own location, else to
-- the order's, and one order line can be received in several lots or places at
-- once. Lines left short stay on
-- backorder until a later receipt or a cancel. Returns the new status and
-- the quantity still on backorder${receipt.result === "" ? "" : ", plus receiptId: the goods receipt of\n-- this delivery"}.
create or replace function ${fn(receive)}(purchase_order uuid, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_line record;
  v_location uuid;${rated ? "\n  v_cost numeric;\n  v_currency text;" : ""}
  v_backordered numeric;
  v_status text;${receipt.declare}
begin
  ${load(receive, "purchaseReceive")}
  if v_row.status not in ('ordered', 'partially_received'${tolerance === undefined ? "" : ", 'received'"}) then
    ${statusError}
  end if;
  ${linesCheck(`${receive}.lines`, "lineId", `\n        or coalesce(e ->> 'locationId', '00000000-0000-0000-0000-000000000000') !~ ${UUID}`, { repeat: true })}
  if exists (
    select 1 from jsonb_array_elements(${receive}.lines) e
    where e ->> 'locationId' is not null and not exists (select 1 from ${locations} x where x.${l("id")} = (e ->> 'locationId')::uuid and x.${l("tenant")} = v_row.tenant)
  ) then
    ${fail("INVENTORY_LOCATION_NOT_FOUND", "location not found in this organization", "P0002")}
  end if;${
    optionalLocation
      ? `
  if v_row.location is null and exists (select 1 from jsonb_array_elements(${receive}.lines) e where e ->> 'locationId' is null) then
    ${fail("INVENTORY_LOCATION_REQUIRED", "the purchase order has no location, so each line names one", "22023")}
  end if;`
      : ""
  }
  v_location := coalesce((${receive}.lines -> 0 ->> 'locationId')::uuid, v_row.location);${receipt.start}
  ${ctx.hook("before_purchase_order_receive", [
    ["uuid", `${receive}.purchase_order`],
    ["jsonb", `${receive}.lines`],
  ])}
  for v_line in
    select y.${pl("id")} as id, y.${pl("variant")} as variant, y.${pl("quantity")}${canceled("y")} as ordered,
      y.${pl("received")} as received, (e ->> 'quantity')::numeric as quantity, y.${pl("unitCost")} as unit_cost,
      jsonb_strip_nulls(jsonb_build_object('lot', e -> 'lot', 'lotId', e -> 'lotId', 'binId', e -> 'binId', 'serials', e -> 'serials', 'country', e -> 'country', 'netMassKg', e -> 'netMassKg', 'locationId', e -> 'locationId')) as detail,
      coalesce((e ->> 'locationId')::uuid, v_row.location) as location${confirms ? ", coalesce(e -> 'allowOverReceipt' = 'true'::jsonb, false) as allow_over" : ""}
    from jsonb_array_elements(${receive}.lines) with ordinality as i(e, n)
    left join ${lines} y on y.${pl("id")} = (e ->> 'lineId')::uuid and y.${pl("order")} = ${receive}.purchase_order
    order by i.n
  loop
    if v_line.id is null then
      ${fail("INVENTORY_LINE_NOT_FOUND", "a line isn't on this purchase order", "P0002")}
    end if;
    -- An earlier line of this call may have received the same order line.
    select y.${pl("received")} into v_line.received from ${lines} y where y.${pl("id")} = v_line.id;
${
  confirms
    ? `    if not v_line.allow_over and v_line.received + v_line.quantity > v_line.ordered then
      ${fail("INVENTORY_OVER_RECEIPT", "a line would receive more than was ordered", "22023")}
    end if;
`
    : tolerance === Number.POSITIVE_INFINITY
      ? ""
      : `    if v_line.received + v_line.quantity > ${tolerance === undefined ? "v_line.ordered" : `v_line.ordered + v_line.ordered * ${tolerance} / 100.0`} then
      ${tolerance === undefined ? fail("INVENTORY_OVER_RECEIPT", "a line would receive more than was ordered", "22023") : fail("INVENTORY_OVER_RECEIPT", "a line would receive more than the over-receipt tolerance allows", "22023")}
    end if;
`
}    update ${lines} y set ${pl("received")} = y.${pl("received")} + v_line.quantity where y.${pl("id")} = v_line.id;
    update ${levels} x set ${lv("incoming")} = greatest(x.${lv("incoming")} - ${tolerance === undefined ? "v_line.quantity" : "least(v_line.quantity, greatest(v_line.ordered - v_line.received, 0))"}, 0), ${lv("updatedAt")} = now()
    where x.${lv("variant")} = v_line.variant and x.${lv("location")} = v_row.location;
    ${costed}${(() => {
      const move = `perform ${moveStock(ctx, { tenant: "v_row.tenant", variant: "v_line.variant", location: "v_line.location", quantity: "v_line.quantity", reason: "'receipt'", referenceType: "'purchase_order'", referenceId: `${receive}.purchase_order::text`, detail: `v_line.detail || jsonb_build_object('unitCost', ${rated ? "v_cost" : "v_line.unit_cost"}::text, 'currency', ${rated ? "v_currency" : "v_row.currency"}::text)` })};`;

      return dropShip === undefined
        ? move
        : `if v_row.drop_ship then
      perform ${dropShip.receive}(${receive}.purchase_order, v_line.variant, v_line.quantity);
    else
      ${move}
    end if;`;
    })()}${receipt.line}
  end loop;
  select coalesce(sum(${owedOf(`y.${pl("quantity")}${canceled("y")} - y.${pl("received")}`)}), 0) into v_backordered
  from ${lines} y where y.${pl("order")} = ${receive}.purchase_order;
  v_status := case when v_backordered = 0 then 'received' else 'partially_received' end;
  update ${orders} x set ${po("status")} = ${ctx.cast("purchaseOrders", "status", "v_status")},${stamp("receivedAt", "v_status = 'received'")} ${po("updatedAt")} = now()
  where x.${po("id")} = ${receive}.purchase_order;
  ${event("purchase_order.received", receive, "v_status", "v_location")}${receipt.finish}
  ${ctx.hook("after_purchase_order_receive", [
    ["uuid", `${receive}.purchase_order`],
    ["text", "v_status"],
  ])}
  return jsonb_build_object('status', v_status, 'backordered', v_backordered${receipt.result});
end;
$$;
${grant(`${fn(receive)}(uuid, jsonb)`)}


${
  canceledOn
    ? `
-- Gives up part of what is still owed on some lines of a placed order, for a
-- supplier that can't deliver it all. lines: [{ "lineId": uuid, "quantity": n }];
-- each quantity is at most what the line still owes. The units stop counting as
-- incoming. An order with nothing left owed becomes received, or cancelled when
-- nothing was received. Returns the new status and the quantity still on
-- backorder.
create or replace function ${fn(cancelQuantity)}(purchase_order uuid, lines jsonb)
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
  ${load(cancelQuantity, "purchaseCancel")}
  if v_row.status not in ('ordered', 'partially_received') then
    ${statusError}
  end if;
  ${linesCheck(`${cancelQuantity}.lines`, "lineId")}
  for v_line in
    select y.${pl("id")} as id, y.${pl("variant")} as variant,
      y.${pl("quantity")} - y.${pl("quantityCanceled")} - y.${pl("received")} as owed, (e ->> 'quantity')::numeric as quantity
    from jsonb_array_elements(${cancelQuantity}.lines) e
    left join ${lines} y on y.${pl("id")} = (e ->> 'lineId')::uuid and y.${pl("order")} = ${cancelQuantity}.purchase_order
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
  into v_backordered, v_received from ${lines} y where y.${pl("order")} = ${cancelQuantity}.purchase_order;
  v_status := case when v_backordered > 0 then v_row.status when v_received > 0 then 'received' else 'cancelled' end;
  update ${orders} x set ${po("status")} = ${ctx.cast("purchaseOrders", "status", "v_status")},${stamp("receivedAt", "v_status = 'received'")}${stamp("cancelledAt", "v_status = 'cancelled'")} ${po("updatedAt")} = now()
  where x.${po("id")} = ${cancelQuantity}.purchase_order;
  ${event("purchase_order.line_cancelled", cancelQuantity, "v_status")}
  return jsonb_build_object('status', v_status, 'backordered', v_backordered);
end;
$$;
${grant(`${fn(cancelQuantity)}(uuid, jsonb)`)}
`
    : ""
}
-- Cancels a purchase order that isn't fully received; what's still on
-- backorder stops counting as incoming.
create or replace function ${fn(cancel)}(purchase_order uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
begin
  ${load(cancel, "purchaseCancel")}
  if v_row.status not in ('draft', 'ordered', 'partially_received') then
    ${statusError}
  end if;
  if v_row.status <> 'draft' then
    update ${levels} x set ${lv("incoming")} = greatest(x.${lv("incoming")} - y.owed, 0), ${lv("updatedAt")} = now()
    from (select z.${pl("variant")} as variant, sum(${owedOf(`z.${pl("quantity")}${canceled("z")} - z.${pl("received")}`)}) as owed
      from ${lines} z where z.${pl("order")} = ${cancel}.purchase_order group by z.${pl("variant")}) y
    where x.${lv("variant")} = y.variant and x.${lv("location")} = v_row.location;
  end if;
  update ${orders} x set ${po("status")} = ${ctx.value("purchaseOrders", "status", "cancelled")},${stamp("cancelledAt")} ${po("updatedAt")} = now()
  where x.${po("id")} = ${cancel}.purchase_order;
  ${event("purchase_order.cancelled", cancel, "'cancelled'")}
  return true;
end;
$$;
${grant(`${fn(cancel)}(uuid)`)}
${
  closedStatus(ctx)
    ? `
-- Closes a placed purchase order short (options.closedStatus): the supplier
-- sends nothing more, so what is still on backorder stops counting as
-- incoming${canceledOn ? " and is recorded as canceled on its line" : ""}. What was received stays. A received order can be closed too.
create or replace function ${fn(close)}(purchase_order uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
begin
  ${load(close, "purchaseClose")}
  if v_row.status not in ('ordered', 'partially_received', 'received') then
    ${statusError}
  end if;
  update ${levels} x set ${lv("incoming")} = greatest(x.${lv("incoming")} - y.owed, 0), ${lv("updatedAt")} = now()
  from (select z.${pl("variant")} as variant, sum(greatest(z.${pl("quantity")}${canceled("z")} - z.${pl("received")}, 0)) as owed
    from ${lines} z where z.${pl("order")} = ${close}.purchase_order group by z.${pl("variant")}) y
  where x.${lv("variant")} = y.variant and x.${lv("location")} = v_row.location and y.owed > 0;${
    canceledOn
      ? `
  update ${lines} y set ${pl("quantityCanceled")} = y.${pl("quantity")} - y.${pl("received")}
  where y.${pl("order")} = ${close}.purchase_order and y.${pl("quantity")} - y.${pl("quantityCanceled")} - y.${pl("received")} > 0;`
      : ""
  }
  update ${orders} x set ${po("status")} = ${ctx.value("purchaseOrders", "status", "closed")},${stamp("closedAt")} ${po("updatedAt")} = now()
  where x.${po("id")} = ${close}.purchase_order;
  ${event("purchase_order.closed", close, "'closed'")}
  return true;
end;
$$;
${grant(`${fn(close)}(uuid)`)}
`
    : ""
}`;
}
