import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { InventoryNames } from "./inventory-stock.ts";

import { fail, serviceGrant, userGrant } from "../shared.ts";
import {
  columns,
  getLocation,
  guard,
  variantCheck,
} from "./inventory-stock.ts";

/** The reorder columns of `table` that the app's table keeps. */
function reorderColumns(
  ctx: BlockSqlContext,
  table: "levels" | "variantReorder",
): readonly string[] {
  return [
    "reorderPoint",
    "reorderQuantity",
    "maxLevel",
    "reorderSupplierType",
    "reorderSupplierId",
  ].filter((column) => ctx.has(table, column));
}

/** Whether `table` keeps the reorder supplier pair. */
const keepsSupplier = (
  ctx: BlockSqlContext,
  table: "levels" | "variantReorder",
): boolean =>
  ctx.hasTable(table) &&
  ctx.has(table, "reorderSupplierType") &&
  ctx.has(table, "reorderSupplierId");

/**
 * Raises `code` unless the caller may read the inventory of `tenant`, with the
 * same message and SQLSTATE as for a record that doesn't exist, so a caller
 * can't tell another organization's record from a missing one.
 */
function unlessReadable(
  names: InventoryNames,
  tenant: string,
  code: string,
  message: string,
): string {
  return `if not (auth.role() = 'service_role' or ${names.scope.can(tenant, names.read)}) then
    ${fail(code, message, "P0002")}
  end if;`;
}

/** The contract of the functions `reorderClearFunctions` renders. */
export function reorderClearContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return [
    { name: "clear_level_reorder", args: ["uuid", "uuid"], returns: "boolean" },
    ...(ctx.hasTable("variantReorder")
      ? [{ name: "clear_variant_reorder", args: ["uuid"], returns: "boolean" }]
      : []),
    ...(keepsSupplier(ctx, "levels") || keepsSupplier(ctx, "variantReorder")
      ? [
          {
            name: "clear_reorder_supplier",
            args: ["text", "text", ctx.idType],
            returns: "integer",
          },
        ]
      : []),
  ];
}

/**
 * The functions that clear reorder settings: a level's reorder columns, a
 * variant-wide setting's row, and every reference to a supplier record that no
 * longer exists.
 */
export function reorderClearFunctions(
  ctx: BlockSqlContext,
  names: InventoryNames,
): string {
  const { fn } = names;
  const lv = columns(ctx, "levels");
  const levelColumns = reorderColumns(ctx, "levels");

  const level = `
-- Clears the reorder setting of a level: its reorder point, quantity, maximum
-- and supplier become null. The level and its stock stay. False when the
-- variant has no level at the location. Another organization's location or
-- variant fails as one that doesn't exist.
create or replace function ${fn("clear_level_reorder")}(variant uuid, location uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_active boolean;
begin
  ${getLocation(ctx, "clear_level_reorder.location")}
  ${unlessReadable(names, "v_tenant", "INVENTORY_LOCATION_NOT_FOUND", "location not found")}
  ${guard(names.scope, names.manage, "v_tenant")}
  ${variantCheck(ctx, "clear_level_reorder.variant", "v_tenant")}
  update ${ctx.table("levels")} x
  set ${levelColumns.map((column) => `${lv(column)} = null`).join(", ")}, ${lv("updatedAt")} = now()
  where x.${lv("variant")} = clear_level_reorder.variant and x.${lv("location")} = clear_level_reorder.location;
  return found;
end;
$$;
${userGrant(`${fn("clear_level_reorder")}(uuid, uuid)`)}
`;

  return `${level}${variantClear(ctx, names)}${supplierClear(ctx, names)}`;
}

/** `clear_variant_reorder`, with the variant-wide settings table. */
function variantClear(ctx: BlockSqlContext, names: InventoryNames): string {
  if (!ctx.hasTable("variantReorder")) {
    return "";
  }

  const { fn } = names;
  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");
  const r = columns(ctx, "variantReorder");

  return `
-- Deletes the variant-wide reorder setting of a variant. False when it has none.
-- Another organization's variant fails as one that doesn't exist.
create or replace function ${fn("clear_variant_reorder")}(variant uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
begin
  select cv.${v("tenant")} into v_tenant from ${catalog.table("variants")} cv where cv.${v("id")} = clear_variant_reorder.variant;
  if v_tenant is null then
    ${fail("INVENTORY_VARIANT_NOT_FOUND", "variant not found", "P0002")}
  end if;
  ${unlessReadable(names, "v_tenant", "INVENTORY_VARIANT_NOT_FOUND", "variant not found")}
  ${guard(names.scope, names.manage, "v_tenant")}
  delete from ${ctx.table("variantReorder")} x where x.${r("variant")} = clear_variant_reorder.variant;
  return found;
end;
$$;
${userGrant(`${fn("clear_variant_reorder")}(uuid)`)}
`;
}

/**
 * `clear_reorder_supplier`, for an app's trigger or job to call after it
 * deletes a supplier record. A foreign key can't span the type and id pair, so
 * the reference otherwise stays after the record is gone. Only the service role
 * (and a security definer function of the app's) may execute it.
 */
function supplierClear(ctx: BlockSqlContext, names: InventoryNames): string {
  const tables = (["levels", "variantReorder"] as const).filter((table) =>
    keepsSupplier(ctx, table),
  );

  if (tables.length === 0) {
    return "";
  }

  const { fn } = names;

  const clear = tables
    .map((table) => {
      const c = columns(ctx, table);

      return `update ${ctx.table(table)} x set ${c("reorderSupplierType")} = null, ${c("reorderSupplierId")} = null, ${c("updatedAt")} = now()
  where x.${c("reorderSupplierType")} = clear_reorder_supplier.supplier_type and x.${c("reorderSupplierId")} = clear_reorder_supplier.supplier_id
    and (clear_reorder_supplier.tenant is null or x.${c("tenant")} = clear_reorder_supplier.tenant);
  get diagnostics v_rows = row_count;
  v_cleared := v_cleared + v_rows;`;
    })
    .join("\n  ");

  return `
-- Clears every reorder setting that names supplier supplier_type/supplier_id,
-- in organization tenant when given, and answers how many it changed. For the
-- service role only: call it from a security definer after delete trigger on
-- the supplier table, passing the deleted row's organization.
create or replace function ${fn("clear_reorder_supplier")}(supplier_type text, supplier_id text, tenant ${ctx.idType} default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rows integer;
  v_cleared integer := 0;
begin
  if clear_reorder_supplier.supplier_type is null or clear_reorder_supplier.supplier_id is null then
    ${fail("INVENTORY_SUPPLIER_INVALID", "supplier_type and supplier_id go together", "22023")}
  end if;
  ${clear}
  return v_cleared;
end;
$$;
${serviceGrant(`${fn("clear_reorder_supplier")}(text, text, ${ctx.idType})`)}
`;
}
