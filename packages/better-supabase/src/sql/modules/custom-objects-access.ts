import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { fail, SERVICE_CALLER } from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The permission checks of the custom-objects module. */
export interface CustomObjectAccess {
  /** The keys as SQL literals. */
  readonly read: string;
  readonly write: string;
  readonly manage: string;
  /**
   * `key` held on the tenant, or with `objectScope` on the object too, as a
   * function check that lets the service caller through.
   */
  readonly can: (tenant: string, object: string, key: string) => string;
  /** The same check for a row policy, without the service caller. */
  readonly policy: (tenant: string, object: string, key: string) => string;
  /** `if not can(...) then raise CUSTOM_OBJECT_FORBIDDEN`. */
  readonly require: (
    tenant: string,
    object: string,
    key: string,
    message: string,
  ) => string;
}

/** The configured `objectScope`, or `undefined` without one. */
function objectScopeOf(ctx: BlockSqlContext): string | undefined {
  const scope = ctx.option("objectScope");

  if (scope === undefined || scope === null || scope === "") {
    return undefined;
  }

  if (typeof scope !== "string" || !/^[a-z][a-z0-9_]{0,62}$/.test(scope)) {
    throw new TypeError(
      "blocks.custom-objects.options.objectScope must be a scope name the authorization provider declares, such as custom_object",
    );
  }

  return scope;
}

export function customObjectAccess(ctx: BlockSqlContext): CustomObjectAccess {
  const ops = moduleOperations("custom-objects");
  const read = ctx.permission("read", ops.read);
  const write = ctx.permission("write", ops.write);
  const manage = ctx.permission("manage", ops.manage);
  const scope = objectScopeOf(ctx);

  const held = (tenant: string, object: string, key: string): string =>
    scope === undefined
      ? ctx.scope.can(tenant, key)
      : `(${ctx.scope.can(tenant, key)} or ${ctx.can(scope, `${object}::text`, key)})`;

  const policy = (tenant: string, object: string, key: string): string =>
    scope === undefined
      ? ctx.scope.check(tenant, key)
      : `(${ctx.scope.check(tenant, key)} or ${ctx.can(scope, `${object}::text`, key)})`;

  const can = (tenant: string, object: string, key: string): string =>
    `(${SERVICE_CALLER} or ${held(tenant, object, key)})`;

  return {
    read,
    write,
    manage,
    can,
    policy,
    require: (
      tenant,
      object,
      key,
      message,
    ) => `if not ${can(tenant, object, key)} then
    ${fail("CUSTOM_OBJECT_FORBIDDEN", message)}
  end if;`,
  };
}

/** A permission key literal without its quotes, for messages. */
export const keyText = (literal: string): string => literal.replaceAll("'", "");

/** `sqlString` of a list, joined for `in (...)`. */
export const sqlList = (values: readonly string[]): string =>
  values.map((value) => sqlString(value)).join(", ");
