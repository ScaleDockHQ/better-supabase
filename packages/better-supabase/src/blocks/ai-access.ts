import type { DbError } from "../core/errors.ts";

import { dbError } from "../core/errors.ts";

/**
 * Who a call of a service-role AI block (`prompts`, `ai-evals`,
 * `ai-guardrails`) acts for. These blocks bypass row-level security, so the
 * block refuses what the caller may not touch.
 */
export interface AiAccess {
  /**
   * The organization the caller serves. A call fails with `forbidden` when this
   * is `undefined`, and a call that names another organization (or a record of
   * one) is refused.
   */
  readonly organizationId: string | undefined;
  /** Whether the caller holds the permission the app requires. */
  readonly allowed: boolean;
  /** The permission key reported in the `forbidden` error. */
  readonly permission?: string;
}

/**
 * The `access` option of a service-role AI block: the caller's `AiAccess`, or
 * `"trusted"` for server code that serves no end user (a job, a script), which
 * trusts every `organizationId` it passes. Required: a block without it refuses
 * every call.
 */
export type AiAccessOption = AiAccess | "trusted";

/** The access of a block built without `access`: every call is refused. */
const MISSING: AiAccess = Object.freeze({
  organizationId: undefined,
  allowed: false,
});

/**
 * The access a block checks: the caller's, or one that refuses every call when
 * the option is missing. `"trusted"` blocks skip the check altogether.
 */
export function accessOf(option: AiAccessOption | undefined): AiAccess {
  return option === undefined || option === "trusted" ? MISSING : option;
}

/**
 * The error that refuses the call before it reaches the database, or
 * `undefined` when the caller may go on.
 */
export function accessDenied(
  access: AiAccess | undefined,
  tenants: readonly (string | undefined)[] = [],
): DbError | undefined {
  if (access === undefined || access === MISSING) {
    return dbError(
      "forbidden",
      'This AI block has no access option. Pass access for the caller, or access: "trusted" for server code that serves no user',
      { code: "AI_ACCESS_REQUIRED" },
    );
  }

  if (!access.allowed || access.organizationId === undefined) {
    return dbError("forbidden", "Not allowed to use this AI block", {
      ...(access.permission === undefined
        ? {}
        : { permission: access.permission }),
    });
  }

  return tenants.every((tenant) => tenant === access.organizationId)
    ? undefined
    : dbError("forbidden", "The call names another organization", {
        ...(access.permission === undefined
          ? {}
          : { permission: access.permission }),
      });
}
