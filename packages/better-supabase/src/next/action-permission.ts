import type { DbError } from "../core/errors.ts";

import { dbError, dbErrorOf } from "../core/errors.ts";

/** What `ActionOptions.permissionFor` gets besides the input. */
export interface ActionPermissionScope<Bd, X> {
  /** The tenant the action runs in, as `ctx.tenant` will read. */
  readonly tenant: string | undefined;
  /** The validated bound arguments (`ActionOptions.bound`). */
  readonly bound: Bd;
  /** The request's context, as a `resource` loader gets it. */
  readonly ctx: X;
}

/**
 * The permission an action checks for this call: what `permissionFor` resolved,
 * else the fixed `permission`. A resolver that throws or returns nothing
 * refuses the call, so a permission that could not be resolved never reads as
 * no check at all. A thrown `DbException` refuses with its error. `scope` is
 * built only when the action has a resolver.
 */
export async function resolveActionPermission<I, Bd, X, Ref>(
  options: {
    readonly permission?: Ref | undefined;
    readonly permissionFor?:
      | ((input: I, scope: ActionPermissionScope<Bd, X>) => Ref | Promise<Ref>)
      | undefined;
  },
  input: I,
  scope: () => ActionPermissionScope<Bd, X>,
): Promise<
  | { readonly ok: true; readonly permission: Ref | undefined }
  | { readonly ok: false; readonly error: DbError }
> {
  const resolve = options.permissionFor;

  if (!resolve) {
    return { ok: true, permission: options.permission };
  }

  const unresolved = dbError(
    "forbidden",
    "The permission this needs could not be resolved",
    { code: "PERMISSION_UNRESOLVED" },
  );

  try {
    const permission = await resolve(input, scope());

    return permission === undefined || permission === null
      ? { ok: false, error: unresolved }
      : { ok: true, permission };
  } catch (cause) {
    return { ok: false, error: dbErrorOf(cause) ?? unresolved };
  }
}

/**
 * The scope `permissionFor` gets: the tenant as `ctx.tenant` will read, the
 * bound arguments, and the context a `resource` loader gets (the request's own
 * plus the session and tenant).
 */
export function permissionScope<Ctx extends object, S, Bd, X>(
  ctx: Ctx,
  session: S,
  tenantFor: (ctx: Ctx, session: S) => string | undefined,
  bound: unknown,
): ActionPermissionScope<Bd, X> {
  const tenant = tenantFor(ctx, session);

  return {
    tenant,
    // SAFETY: `bound` is the validated tuple `BoundOutput` names.
    bound: bound as Bd,
    // SAFETY: X is the adapter's resource context, which this object is.
    ctx: { ...ctx, session, tenant } as X,
  };
}

/**
 * The action's checks with the permission `resolveActionPermission` picked for
 * this call, or the error that refuses it.
 */
export async function actionChecks<
  O extends { readonly permission?: unknown; readonly permissionFor?: unknown },
>(
  options: O,
  input: unknown,
  scope: () => ActionPermissionScope<unknown, unknown>,
): Promise<O | DbError> {
  const resolved = await resolveActionPermission(
    // SAFETY: `permissionFor` takes the input and scope this call passes.
    options as {
      readonly permission?: unknown;
      readonly permissionFor?: (
        input: unknown,
        scope: ActionPermissionScope<unknown, unknown>,
      ) => unknown;
    },
    input,
    scope,
  );

  if (!resolved.ok) {
    return resolved.error;
  }

  return resolved.permission === options.permission
    ? options
    : { ...options, permission: resolved.permission };
}
