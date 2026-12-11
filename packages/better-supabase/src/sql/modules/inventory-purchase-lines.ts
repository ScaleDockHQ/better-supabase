import type { BlockSqlContext } from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { fail } from "../shared.ts";
import { columns } from "./inventory-stock.ts";

/** A line's unit cost: minor units as digits (ADR 0037). */
export const UNIT_COST = "'^[0-9]{1,18}$'";

const UUID =
  "'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'";

const QUANTITY = "'^[0-9]{1,14}([.][0-9]{1,6})?$'";

/**
 * Raises unless `lines` is a non-empty array of objects whose `key` is a uuid
 * (once each, unless `repeat`) and whose `quantity` is a positive number with
 * up to six decimals. The variant's scale decides how many it may have (ADR
 * 0127).
 */
export function linesCheck(
  lines: string,
  key: string,
  extra = "",
  repeat = false,
): string {
  const unique = repeat
    ? ""
    : `
    or (select count(distinct e ->> '${key}') from jsonb_array_elements(${lines}) e) <> jsonb_array_length(${lines})`;

  return `if jsonb_typeof(${lines}) is distinct from 'array' or jsonb_array_length(${lines}) = 0
    or exists (
      select 1 from jsonb_array_elements(${lines}) e
      where jsonb_typeof(e) <> 'object'
        or coalesce(e ->> '${key}', '') !~ ${UUID}
        or case when coalesce(e ->> 'quantity', '') ~ ${QUANTITY} then (e ->> 'quantity')::numeric <= 0 else true end${extra}
    )${unique} then
    ${fail("INVENTORY_LINES_INVALID", `lines must be a non-empty list with ${repeat ? `a ${key}` : `a unique ${key}`} and a positive quantity each`, "22023")}
  end if;`;
}

/** The purchase order columns the block's purchase order functions write. */
const WRITTEN_COLUMNS = [
  "location",
  "supplierType",
  "supplierId",
  "expectedAt",
  "note",
  "placedAt",
] as const;

/** Whether the app maps column `column` of `table` to `null` in the config. */
const mappedAway = (
  ctx: BlockSqlContext,
  table: string,
  column: string,
): boolean => ctx.config.columns[table]?.[column] === null;

/**
 * Whether the block renders its purchase order functions: the order tables
 * exist and `options.purchaseOrderFunctions` is not `false`. Throws when the
 * functions are on and the app maps a column they write to `null`.
 */
export function purchaseOrderWrites(ctx: BlockSqlContext): boolean {
  if (
    !ctx.hasTable("purchaseOrders") ||
    !ctx.hasTable("purchaseOrderLines") ||
    !ctx.flag("purchaseOrderFunctions", true)
  ) {
    return false;
  }

  const away = WRITTEN_COLUMNS.filter((column) =>
    mappedAway(ctx, "purchaseOrders", column),
  );

  if (away.length > 0) {
    throw new TypeError(
      `blocks.inventory.columns.purchaseOrders maps ${away.join(", ")} to null, which the purchase order functions write; set blocks.inventory.options.purchaseOrderFunctions to false to keep only the reads`,
    );
  }

  return true;
}

/**
 * Whether purchase orders have `column`, one the functions write. With the
 * functions on it is required, as before the option: the block adds it to an
 * adopted table that lacks it. Without them it is there only when the table has
 * it.
 */
export function orderHas(ctx: BlockSqlContext, column: string): boolean {
  return purchaseOrderWrites(ctx) || ctx.has("purchaseOrders", column);
}

/** `options.repeatPurchaseVariants`: a variant may be on several lines. */
export const repeatVariants = (ctx: BlockSqlContext): boolean =>
  ctx.flag("repeatPurchaseVariants", false);

/** Raises unless every line's `variantId` is a variant of the tenant. */
export function linesVariantCheck(
  ctx: BlockSqlContext,
  lines: string,
  tenant: string,
): string {
  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");

  return `if exists (
    select 1 from jsonb_array_elements(${lines}) e
    where not exists (select 1 from ${catalog.table("variants")} cv where cv.${v("id")} = (e ->> 'variantId')::uuid and cv.${v("tenant")} = ${tenant})
  ) then
    ${fail("INVENTORY_VARIANT_NOT_FOUND", "a line names a variant outside this organization", "P0002")}
  end if;`;
}

/**
 * `options.closedStatus`: a placed purchase order can be closed short with
 * `close_purchase_order`, and the block's own status column takes `closed`.
 */
export const closedStatus = (ctx: BlockSqlContext): boolean =>
  ctx.flag("closedStatus", false);

/**
 * `options.overReceipt`: `undefined` when a line may not receive more than it
 * still owes (the default), `Infinity` for `true`, or the tolerance in percent
 * of the line's open quantity for a number.
 */
export function overReceipt(ctx: BlockSqlContext): number | undefined {
  const raw = ctx.option("overReceipt");

  if (raw === undefined || raw === false) {
    return undefined;
  }

  if (raw === true) {
    return Number.POSITIVE_INFINITY;
  }

  if (typeof raw !== "number" || !Number.isFinite(raw) || raw < 0) {
    throw new TypeError(
      "blocks.inventory.options.overReceipt must be a boolean or a tolerance in percent of at least 0",
    );
  }

  return raw;
}

/**
 * The check a received quantity keeps on the block's own lines table: between 0
 * and what the line ordered less what it canceled, or at least 0 with
 * `options.overReceipt`.
 */
export function receivedCheck(ctx: BlockSqlContext): string {
  const pl = columns(ctx, "purchaseOrderLines");

  return overReceipt(ctx) === undefined
    ? `${pl("received")} between 0 and ${pl("quantity")}${ctx.has("purchaseOrderLines", "quantityCanceled") ? ` - ${pl("quantityCanceled")}` : ""}`
    : `${pl("received")} >= 0`;
}

/** The statuses the block's own purchase orders table accepts. */
export function purchaseOrderStatuses(ctx: BlockSqlContext): string {
  return `'draft', 'ordered', 'partially_received', 'received', ${closedStatus(ctx) ? "'closed', " : ""}'cancelled'`;
}

/**
 * The data step that widens the status and received checks of the block's own
 * purchase order tables when `options.closedStatus` or `options.overReceipt` is
 * turned on over an install made without it. Each check keeps the name Postgres
 * gives a column check, so a repaired table and a new one match.
 */
export function purchaseOrderCheckRepairs(ctx: BlockSqlContext): string {
  if (
    ctx.mode === "custom" ||
    !ctx.hasTable("purchaseOrders") ||
    !ctx.hasTable("purchaseOrderLines")
  ) {
    return "";
  }

  const repairs: {
    readonly table: string;
    readonly column: string;
    readonly stale: string;
    readonly expression: string;
  }[] = [];

  if (closedStatus(ctx) && ctx.owns("purchaseOrders")) {
    const po = columns(ctx, "purchaseOrders");

    repairs.push({
      table: "purchaseOrders",
      column: ctx.colName("purchaseOrders", "status"),
      stale: "not like '%''closed''%'",
      expression: `${po("status")} in (${purchaseOrderStatuses(ctx)})`,
    });
  }

  if (overReceipt(ctx) !== undefined && ctx.owns("purchaseOrderLines")) {
    repairs.push({
      table: "purchaseOrderLines",
      column: ctx.colName("purchaseOrderLines", "received"),
      stale: "like '%<=%'",
      expression: receivedCheck(ctx),
    });
  }

  return repairs
    .map((repair) => {
      const table = ctx.table(repair.table);
      const name = `${ctx.tableName(repair.table).name}_${repair.column}_check`;

      return `do $$
begin
  if exists (select 1 from pg_constraint where conrelid = ${sqlString(table)}::regclass
      and conname = ${sqlString(name)} and pg_get_constraintdef(oid) ${repair.stale}) then
    alter table ${table} drop constraint ${sqlIdent(name)};
    alter table ${table} add constraint ${sqlIdent(name)} check (${repair.expression});
  end if;
end;
$$;`;
    })
    .join("\n");
}
