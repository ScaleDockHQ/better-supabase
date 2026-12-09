import type { BlockSqlContext } from "../context.ts";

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
