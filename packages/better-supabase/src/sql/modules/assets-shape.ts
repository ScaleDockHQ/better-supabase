import type { BlockSqlContext } from "../context.ts";

import { SERVICE_CALLER } from "../shared.ts";
import { ownsAsset } from "./assets-owner-option.ts";
import { asText } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

/**
 * The parts of the assets tables an app can leave out, and the SQL that reads
 * them either way. Each helper renders what the module rendered before the part
 * became optional when the part is there, so the default SQL stays the same.
 */

/** Whether the assets table stores the current holder as a type and id pair. */
export const holdsPair = (ctx: BlockSqlContext): boolean =>
  ctx.has("assets", "assigneeType") && ctx.has("assets", "assigneeId");

/**
 * The current holder's type or id of the asset row `row`: the assets table's
 * column, or, without one, the open assignment's.
 */
export function holder(
  ctx: BlockSqlContext,
  row: string,
  part: "assigneeType" | "assigneeId",
): string {
  if (holdsPair(ctx)) {
    return `${row}.${ctx.col("assets", part)}`;
  }

  const g = (column: string): string => ctx.col("assignments", column);

  return `(select h.${g(part)} from ${ctx.table("assignments")} h where h.${g("asset")} = ${row}.${ctx.col("assets", "id")} and h.${g("releasedAt")} is null)`;
}

/**
 * `, type = <type>, id = <id>` for an update of the assets table, or nothing
 * when the table has no holder columns.
 */
export function setHolder(
  ctx: BlockSqlContext,
  type: string,
  id: string,
  separator = ", ",
): string {
  return holdsPair(ctx)
    ? `${separator}${ctx.col("assets", "assigneeType")} = ${type}${separator}${ctx.col("assets", "assigneeId")} = ${id}`
    : "";
}

/**
 * Whether the caller reads the asset row `row` other than as its owner: the
 * service role, the module's `read` key in the asset's organization, or the
 * member it is assigned to.
 */
export function readsAssetAsMember(ctx: BlockSqlContext, row: string): string {
  const read = ctx.permission("read", moduleOperations("assets").read);
  const allowed = `(${SERVICE_CALLER} or ${ctx.can("tenant", `${row}.${ctx.col("assets", "tenant")}`, read)})`;

  return `(${allowed} or (${holder(ctx, row, "assigneeType")} = 'member' and coalesce(${holder(ctx, row, "assigneeId")} = auth.uid()::text, false)))`;
}

/** Whether the caller can read the asset row `row`. */
export function readsAsset(ctx: BlockSqlContext, row: string): string {
  const owns = ownsAsset(ctx, row);

  return owns === "false"
    ? readsAssetAsMember(ctx, row)
    : `(${readsAssetAsMember(ctx, row)} or ${owns})`;
}

/** A column of the asset row `row`, or `null` when the app maps it away. */
export const assetColumn = (
  ctx: BlockSqlContext,
  row: string,
  logical: string,
): string =>
  ctx.has("assets", logical) ? `${row}.${ctx.col("assets", logical)}` : "null";

/** The asset row's status as the block's label, as text. */
export const assetStatus = (ctx: BlockSqlContext, row: string): string =>
  ctx.label(
    "assets",
    "status",
    asText(ctx, "assets", `${row}.${ctx.col("assets", "status")}`),
  );

/** Whether the asset row's status is `retired` (with `negate`, is not). */
export const isRetired = (
  ctx: BlockSqlContext,
  row: string,
  negate = false,
): string =>
  ctx.is(
    "assets",
    "status",
    `${row}.${ctx.col("assets", "status")}`,
    ["retired"],
    negate,
  );

/** The statuses the module's own table accepts. */
export function assetStatuses(ctx: BlockSqlContext): readonly string[] {
  const extra = ctx.list("statuses", []);

  return [
    "active",
    "maintenance",
    "retired",
    ...extra.filter(
      (status) => !["active", "maintenance", "retired"].includes(status),
    ),
  ];
}

/**
 * Whether the module has a locations table: the app can map it to `null` and
 * keep its assets without a location tree.
 */
export const hasLocations = (ctx: BlockSqlContext): boolean =>
  ctx.hasTable("locations");

/** Whether locations nest: the locations table has a parent column. */
export const nestsLocations = (ctx: BlockSqlContext): boolean =>
  hasLocations(ctx) && ctx.has("locations", "parent");

/** Whether assets name a location the module checks. */
export const placesAssets = (ctx: BlockSqlContext): boolean =>
  hasLocations(ctx) && ctx.has("assets", "location");
