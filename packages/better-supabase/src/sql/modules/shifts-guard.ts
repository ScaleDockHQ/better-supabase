import type { BlockSqlContext } from "../context.ts";

import { recordGuard } from "../record-guard.ts";
import { SERVICE_CALLER } from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";
import { shiftPeople } from "./shifts-owner.ts";

/** The record kinds whose select policy `hideShiftRecord` repeats. */
export type ShiftRecordKind = "template" | "shift" | "assignment";

/**
 * After a lookup by id: runs `missing`, what the function runs for an id that
 * doesn't exist, unless the caller sees row `row` of kind `kind` as its select
 * policy decides. A template needs `shifts.read`; a shift `shifts.write`, or
 * `shifts.read` once it isn't a draft; an assignment `shifts.read`, or being
 * its member.
 */
export function hideShiftRecord(
  ctx: BlockSqlContext,
  kind: ShiftRecordKind,
  row: string,
  missing: string,
): string {
  const permissions = moduleOperations("shifts");
  const read = ctx.permission("read", permissions.read);
  const write = ctx.permission("write", permissions.write);
  const tenant = `${row}.${ctx.col(`${kind}s`, "tenant")}`;
  const people = shiftPeople(ctx);

  const can = (permission: string): string =>
    ctx.can("tenant", tenant, permission);

  const seen: Record<ShiftRecordKind, string> = {
    template: can(read),
    shift: `(${can(write)} or (${row}.${ctx.col("shifts", "status")} <> 'draft' and ${can(read)}))`,
    assignment: `(${people.isMe(`${row}.${people.col("assignments")}`)} or ${can(read)})`,
  };

  return recordGuard({
    scope: ctx.scope,
    tenant,
    read: { test: () => seen[kind] },
    missing,
    forbidden: missing,
    service: SERVICE_CALLER,
  });
}
