import type { BlockSqlContext } from "../context.ts";
import type { Subject } from "../subjects.ts";

import { sqlString } from "../../core/template.ts";
import { AUTH_ROLE_SERVICE, recordGuard } from "../record-guard.ts";
import { fail } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

/**
 * The read check of `get_field_values`: `record` for the subject types in
 * `byRecord`, `tenant` for the others, or `record` alone when every subject
 * reads by record under the module's own `readAccess: "record"`.
 */
export function fieldReadGate(
  type: string,
  byRecord: readonly (readonly [string, Subject])[],
  all: boolean,
  checks: { readonly record: string; readonly tenant: string },
): string {
  if (all) {
    return checks.record;
  }

  if (byRecord.length === 0) {
    return checks.tenant;
  }

  return `(case when ${type} in (${byRecord.map(([name]) => sqlString(name)).join(", ")}) then ${checks.record} else ${checks.tenant} end)`;
}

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

/**
 * `upsert_field_definition`'s refusal to turn `sensitive` off for a caller
 * without the field's sensitive permission (`sensitive`, a SQL literal, when
 * the field names none), followed by a new line.
 */
export function sensitiveFlagGuard(
  ctx: BlockSqlContext,
  sensitive: string,
): string {
  return `if not (auth.role() = 'service_role') and not coalesce(upsert_field_definition.sensitive, false) and exists (select 1 from ${ctx.table("definitions")} d
    where d.${ctx.col("definitions", "tenant")} = upsert_field_definition.tenant and d.${ctx.col("definitions", "entity")} = upsert_field_definition.entity
      and d.${ctx.col("definitions", "key")} = upsert_field_definition.key and d.${ctx.col("definitions", "sensitive")}
      and not ${ctx.scope.can("upsert_field_definition.tenant", `coalesce(d.${ctx.col("definitions", "permission")}, ${sensitive})`)}) then
    ${fail("CUSTOM_FIELD_FORBIDDEN", "only a holder of the sensitive permission may make a field not sensitive")}
  end if;
  `;
}
