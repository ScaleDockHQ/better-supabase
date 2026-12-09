import type { BlockSqlContext } from "../context.ts";

import { recordGuard } from "../record-guard.ts";
import { SERVICE_CALLER } from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";

/**
 * After a lookup by id: runs `missing` for a caller without `compliance.read`
 * in the record's organization, the key the compliance tables' select policies
 * use, as for an id that doesn't exist. `also` is a further SQL test that lets
 * a caller through, such as the assignee of an evidence task.
 */
export const hideRecord = (
  ctx: BlockSqlContext,
  tenant: string,
  missing: string,
  also?: string,
): string => {
  const read = ctx.permission("read", moduleOperations("compliance").read);

  return recordGuard({
    scope: ctx.scope,
    tenant,
    read:
      also === undefined
        ? read
        : {
            test: (id) =>
              `(${ctx.scope.can(id, read)} or coalesce(${also}, false))`,
          },
    missing,
    forbidden: missing,
    service: SERVICE_CALLER,
  });
};

/** The keys the control reads return next to the extra columns. */
export const CONTROL_RESERVED = ["fields", "status"] as const;

/** What a framework is: a standard, a law, the organization's own or a contract. */
export const FRAMEWORK_KINDS = [
  "standard",
  "legal",
  "internal",
  "contract",
] as const;

/** The attachments module, when its table is there to reference. */
export function evidenceAttachments(
  ctx: BlockSqlContext,
): BlockSqlContext | undefined {
  return ctx.installed("attachments") && ctx.of("attachments").manages
    ? ctx.of("attachments")
    : undefined;
}

/** `row.column`, or null when the app's table lacks the optional column. */
export const optionalField = (
  ctx: BlockSqlContext,
  table: string,
  row: string,
  column: string,
): string =>
  ctx.has(table, column) ? `${row}.${ctx.col(table, column)}` : "null";
