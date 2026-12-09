import type { BlockSqlContext } from "../context.ts";

import { AUTH_ROLE_SERVICE, recordGuard } from "../record-guard.ts";
import { OPERATIONS } from "./permissions-model.ts";

/**
 * Runs `missing`, the answer for an id that doesn't exist, unless the caller
 * may read the field definitions of `tenant`: the read key that
 * `get_field_definition` and `list_field_definitions` check, since the table
 * has no select policy of its own.
 */
export function hideDefinition(
  ctx: BlockSqlContext,
  tenant: string,
  missing: string,
): string {
  return recordGuard({
    scope: ctx.scope,
    tenant,
    read: ctx.permission("read", OPERATIONS["custom-fields.read"]),
    missing,
    forbidden: missing,
    service: AUTH_ROLE_SERVICE,
  });
}

/**
 * Runs `missing` unless the caller may read the field value: `test` is the
 * check `get_field_values` applies to the value's subject.
 */
export function hideValue(
  ctx: BlockSqlContext,
  tenant: string,
  test: (tenant: string) => string,
  missing: string,
): string {
  return recordGuard({
    scope: ctx.scope,
    tenant,
    read: { test },
    missing,
    forbidden: missing,
    service: AUTH_ROLE_SERVICE,
  });
}
