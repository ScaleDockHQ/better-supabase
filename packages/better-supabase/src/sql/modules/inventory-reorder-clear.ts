import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { InventoryNames } from "./inventory-stock.ts";

import { sqlString } from "../../core/template.ts";
import { fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { subjectTenant } from "../subject-check-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";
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
            args: ["text", "text"],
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
-- variant has no level at the location.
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
  ${guard(names.scope, names.manage, "v_tenant")}
  delete from ${ctx.table("variantReorder")} x where x.${r("variant")} = clear_variant_reorder.variant;
  return found;
end;
$$;
${userGrant(`${fn("clear_variant_reorder")}(uuid)`)}
`;
}

/**
 * `clear_reorder_supplier`, for an app trigger or job to call after it deletes
 * a supplier record. A foreign key can't span the type and id pair, so the
 * reference otherwise stays after the record is gone.
 */
function supplierClear(ctx: BlockSqlContext, names: InventoryNames): string {
  const tables = (["levels", "variantReorder"] as const).filter((table) =>
    keepsSupplier(ctx, table),
  );

  if (tables.length === 0) {
    return "";
  }

  const { fn } = names;

  const types = registeredSubjects(ctx.subjects, ctx.naming)
    .filter((subject) => subject.tenant !== undefined)
    .map((subject) => sqlString(subject.type));

  // A signed-in caller may only clear a reference to a record that is gone, so
  // the type must be one the block can look the record up in.
  const known =
    types.length === 0
      ? "false"
      : `clear_reorder_supplier.supplier_type in (${types.join(", ")})`;

  const lookup =
    types.length === 0
      ? ""
      : `
  if ${known} then
    begin
      if ${subjectTenant(ctx, "clear_reorder_supplier.supplier_type", "clear_reorder_supplier.supplier_id")} is not null then
        ${fail("INVENTORY_SUPPLIER_EXISTS", "the supplier still exists; clear it from each setting with set_reorder_supplier", "55000")}
      end if;
    exception when invalid_text_representation then
      -- An id that isn't of the record type's key type names no record.
      null;
    end;
  end if;`;

  const clear = tables
    .map((table) => {
      const c = columns(ctx, table);

      return `update ${ctx.table(table)} x set ${c("reorderSupplierType")} = null, ${c("reorderSupplierId")} = null, ${c("updatedAt")} = now()
  where x.${c("reorderSupplierType")} = clear_reorder_supplier.supplier_type and x.${c("reorderSupplierId")} = clear_reorder_supplier.supplier_id;
  get diagnostics v_rows = row_count;
  v_cleared := v_cleared + v_rows;`;
    })
    .join("\n  ");

  return `
-- Clears every reorder setting that names supplier supplier_type/supplier_id,
-- and answers how many it changed. Call it from an after delete trigger on the
-- supplier table. A signed-in caller can clear only a supplier of a
-- config.recordTypes type whose record no longer exists; the service role can
-- clear any.
create or replace function ${fn("clear_reorder_supplier")}(supplier_type text, supplier_id text)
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
  if not (${SERVICE_CALLER} or ${known}) then
    ${fail("INVENTORY_FORBIDDEN", "not allowed to change this inventory")}
  end if;${lookup}
  ${clear}
  return v_cleared;
end;
$$;
${userGrant(`${fn("clear_reorder_supplier")}(text, text)`)}
`;
}
