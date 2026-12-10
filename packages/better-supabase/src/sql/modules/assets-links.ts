import type { BlockSqlContext } from "../context.ts";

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

/** A sales line table of an installed module that can name an asset. */
export interface AssetLineLink {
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
    key: string,
  ): void => {
    if (!ctx.installed(module) || !ctx.of(module).manages) {
      return;
    }

    const own = ctx.of(module);

    found.push({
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
