import type { BlockSqlContext } from "../context.ts";

export function auditModeOf(ctx: BlockSqlContext): "rows" | "summary" {
  const raw: unknown = ctx.option("audit") ?? "rows";

  if (raw !== "rows" && raw !== "summary") {
    throw new TypeError(
      "blocks['imports'].options.audit must be rows or summary",
    );
  }

  return raw;
}

export function clientHashOf(ctx: BlockSqlContext): boolean {
  const raw: unknown = ctx.option("clientHash") ?? false;

  if (typeof raw !== "boolean") {
    throw new TypeError(
      "blocks['imports'].options.clientHash must be a boolean",
    );
  }

  return raw;
}
