import type { BlockSqlContext } from "../context.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlString } from "../../core/template.ts";

export type AuditImpersonators = "show" | "hide";

export interface ImpersonatorPolicy {
  /** Omit the columns from tenant reads entirely. */
  readonly hideColumns: boolean;
  /** Wraps a column expression so a hidden kind reads as null. Unset shows it. */
  readonly mask: ((value: string, kind: string) => string) | undefined;
}

function visibility(value: unknown, where: string): AuditImpersonators {
  if (value !== "show" && value !== "hide") {
    throw new TypeError(`${where} must be "show" or "hide"`);
  }

  return value;
}

/**
 * `blocks.audit.options.impersonators`: `"show"`, `"hide"`, or a map `{
 * default, <session kind> }` so one kind stays visible in tenant views. The
 * columns are granted when any kind is shown. A string `"hide"` removes them,
 * as before.
 */
export function impersonatorPolicy(ctx: BlockSqlContext): ImpersonatorPolicy {
  const value = ctx.option("impersonators");

  if (value === undefined || value === "show") {
    return { hideColumns: false, mask: undefined };
  }

  if (value === "hide") {
    return { hideColumns: true, mask: undefined };
  }

  if (!isRecord(value)) {
    throw new TypeError(
      `blocks.audit.options.impersonators must be "show", "hide" or an object, not ${typeof value}`,
    );
  }

  const fallback = visibility(
    value["default"] ?? "show",
    "blocks.audit.options.impersonators.default",
  );

  const shown: string[] = [];
  const hidden: string[] = [];

  for (const [key, entry] of Object.entries(value)) {
    if (key === "default") {
      continue;
    }

    const choice = visibility(
      entry,
      `blocks.audit.options.impersonators.${key}`,
    );

    (choice === "show" ? shown : hidden).push(key);
  }

  const hideColumns = fallback === "hide" && shown.length === 0;

  if (
    hideColumns ||
    (fallback === "show" && hidden.length === 0 && shown.length === 0)
  ) {
    return { hideColumns, mask: undefined };
  }

  return {
    hideColumns: false,
    mask: (column, kind) => {
      const showKind =
        shown.length === 0
          ? "false"
          : `${kind} = any (${sqlString(`{${shown.join(",")}}`)}::text[])`;

      const hideKind =
        hidden.length === 0
          ? "false"
          : `${kind} = any (${sqlString(`{${hidden.join(",")}}`)}::text[])`;

      return `case when ${showKind} then ${column} when ${hideKind} then null when ${kind} is null and ${fallback === "show" ? "true" : "false"} then ${column} else null end`;
    },
  };
}

/**
 * `blocks.audit.options.impersonators`: whether tenant readers see who
 * impersonated. A per-kind map reports as show, and `impersonatorPolicy` masks
 * the rows.
 */
export function impersonators(ctx: BlockSqlContext): AuditImpersonators {
  return impersonatorPolicy(ctx).hideColumns ? "hide" : "show";
}

/**
 * Columns added in version 3. A managed table has them; an adopted one only
 * when `blocks.audit.columns` maps them, so existing configs keep working.
 */
const ADDED_COLUMNS: Readonly<Record<string, readonly string[]>> = {
  log: [
    "actorKind",
    "supportKind",
    "grantRef",
    "actorLabel",
    "tenantLabel",
    "targetLabel",
    "summary",
    "summaryKey",
    "summaryParams",
    "requestId",
    "correlationId",
    "scope",
  ],
  restricted: ["sessionId", "changedValues"],
};

/** Whether the log or restricted table has a logical column. */
export function hasColumn(
  ctx: BlockSqlContext,
  table: string,
  logical: string,
): boolean {
  if (!ctx.has(table, logical)) {
    return false;
  }

  if (ctx.owns("log") || !ADDED_COLUMNS[table]?.includes(logical)) {
    return true;
  }

  return typeof ctx.config.columns[table]?.[logical] === "string";
}
