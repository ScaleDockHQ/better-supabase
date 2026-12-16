import type { BlockSqlContext } from "../context.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlIdent } from "../../core/template.ts";

/**
 * Who an asset belongs to: a customer, the stock, a trade-in, a loan or a
 * rental.
 */
export const ASSET_OWNERSHIPS = [
  "customer",
  "stock",
  "trade_in",
  "loan",
  "rental",
] as const;

export const ownershipCheck = (column: string): string =>
  `check (${column} is null or ${column} in (${ASSET_OWNERSHIPS.map((value) => `'${value}'`).join(", ")}))`;

/** The link targets `blocks.assets.options.links` names. */
const LINK_KEYS = [
  "bookingResources",
  "tasks",
  "orderLines",
  "invoiceLines",
  "quoteLines",
] as const;

type AssetLinkKey = (typeof LINK_KEYS)[number];

const IDENT = /^[a-z_][a-z0-9_$]{0,62}$/;

/** Where a link target names the asset. */
export interface AssetLinkColumn {
  /** The quoted column. */
  readonly column: string;
  /** Whether the module adds the column (`asset_id`), with its key and index. */
  readonly adds: boolean;
}

/**
 * The column a link target names the asset in, from
 * `blocks.assets.options.links`, or `undefined` when the app maps the target to
 * `null`. Unset, the module adds `asset_id`.
 */
export function assetLink(
  ctx: BlockSqlContext,
  key: AssetLinkKey,
): AssetLinkColumn | undefined {
  const value = ctx.option("links");
  const at = "blocks.assets.options.links";

  if (value === undefined) {
    return { column: sqlIdent("asset_id"), adds: true };
  }

  if (!isRecord(value)) {
    throw new TypeError(
      `${at} must be { ${LINK_KEYS.map((name) => `${name}?`).join(", ")} }`,
    );
  }

  for (const name of Object.keys(value)) {
    if (!LINK_KEYS.some((known) => known === name)) {
      throw new TypeError(
        `${at}: unknown key "${name}". Keys: ${LINK_KEYS.join(", ")}`,
      );
    }
  }

  const column = value[key];

  if (column === undefined) {
    return { column: sqlIdent("asset_id"), adds: true };
  }

  if (column === null) {
    return undefined;
  }

  if (typeof column !== "string" || !IDENT.test(column)) {
    throw new TypeError(`${at}.${key} must be a column name or null`);
  }

  return { column: sqlIdent(column), adds: false };
}

/** An installed module's table that names an asset, with its link column. */
export interface AssetTargetLink extends AssetLinkColumn {
  readonly own: BlockSqlContext;
}

/** The booking resources that name an asset, when bookings is installed. */
export function bookingResourceLink(
  ctx: BlockSqlContext,
): AssetTargetLink | undefined {
  return targetLink(ctx, "bookings", "bookingResources");
}

/** The work items that name an asset, when tasks is installed. */
export function taskLink(ctx: BlockSqlContext): AssetTargetLink | undefined {
  return targetLink(ctx, "tasks", "tasks");
}

function targetLink(
  ctx: BlockSqlContext,
  module: string,
  key: AssetLinkKey,
): AssetTargetLink | undefined {
  if (!ctx.installed(module) || !ctx.of(module).manages) {
    return undefined;
  }

  const link = assetLink(ctx, key);

  return link === undefined ? undefined : { ...link, own: ctx.of(module) };
}

/** A sales line table of an installed module that can name an asset. */
export interface AssetLineLink extends AssetLinkColumn {
  /** `order_line`, `invoice_line` or `quote_line`. */
  readonly type: string;
  /** The JSON key of the asset's links. */
  readonly key: string;
  /** The quoted table. */
  readonly table: string;
  /** The unquoted table name, for index names. */
  readonly name: string;
  readonly id: string;
  readonly tenant: string;
  /** The order, invoice or quote the line is on. */
  readonly document: string;
}

/** The order, invoice and quote lines that can name an asset. */
export function lineLinks(ctx: BlockSqlContext): readonly AssetLineLink[] {
  const found: AssetLineLink[] = [];

  const add = (
    module: string,
    logical: string,
    document: string,
    type: string,
    key: AssetLinkKey,
  ): void => {
    if (!ctx.installed(module) || !ctx.of(module).manages) {
      return;
    }

    const link = assetLink(ctx, key);

    if (link === undefined) {
      return;
    }

    const own = ctx.of(module);

    found.push({
      ...link,
      type,
      key,
      table: own.table(logical),
      name: own.tableName(logical).name,
      id: own.col(logical, "id"),
      tenant: own.col(logical, "tenant"),
      document: own.col(logical, document),
    });
  };

  add("orders", "orderLines", "order", "order_line", "orderLines");
  add("invoices", "lines", "parent", "invoice_line", "invoiceLines");
  add("quotes", "lines", "parent", "quote_line", "quoteLines");

  return found;
}
