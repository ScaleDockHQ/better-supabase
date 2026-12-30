import type { Hook } from "workflow/api";

import { getHookByToken } from "workflow/api";

import type { RequestContext } from "../core/plugin.ts";

import { WORKFLOW_ATTRIBUTES } from "./attributes.ts";
import { contextAttributes } from "./workflow-sdk.ts";

/**
 * Hook metadata that `authorizeHook` checks: the actor and tenant of `context`,
 * and the permission a tenant member needs to resume it instead.
 */
export function hookMetadata(
  context: RequestContext,
  permission?: string,
): Record<string, string> {
  return {
    ...contextAttributes(context),
    ...(permission === undefined ? {} : { "bsb.permission": permission }),
  };
}

/** `authorizeHook` refused the caller. */
export class HookForbiddenError extends Error {
  readonly status = 403;
  constructor(message: string) {
    super(message);
    this.name = "HookForbiddenError";
  }
}

export interface AuthorizeHookOptions {
  /**
   * Whether the caller holds `permission` in `tenant`, for hooks created with
   * `hookMetadata(context, permission)`, such as an approval any admin of the
   * tenant may give.
   */
  readonly can?: (
    tenant: string,
    permission: string,
  ) => boolean | Promise<boolean>;
}

function stringField(value: unknown, key: string): string | undefined {
  if (typeof value !== "object" || value === null) {
    return undefined;
  }

  const record: Record<string, unknown> = { ...value };
  const field = record[key];

  return typeof field === "string" ? field : undefined;
}

/**
 * The hook for `token` when the caller in `context` may resume it: the actor in
 * its `hookMetadata`, or a member of its tenant whom `can` grants its
 * permission. Throws `HookForbiddenError` otherwise, so a leaked token alone
 * never resumes a run.
 */
export async function authorizeHook(
  token: string,
  context: RequestContext,
  options: AuthorizeHookOptions = {},
): Promise<Hook> {
  const hook = await getHookByToken(token);
  const metadata: unknown = await hook.metadata;
  const actor = context.actor?.kind === "user" ? context.actor.id : undefined;
  const owner = stringField(metadata, WORKFLOW_ATTRIBUTES.actor);

  if (actor !== undefined && owner === actor) {
    return hook;
  }

  const tenant = stringField(metadata, WORKFLOW_ATTRIBUTES.tenant);
  const permission = stringField(metadata, "bsb.permission");

  if (
    actor !== undefined &&
    tenant !== undefined &&
    permission !== undefined &&
    options.can !== undefined &&
    (await options.can(tenant, permission))
  ) {
    return hook;
  }

  throw new HookForbiddenError(
    "better-supabase: the caller may not resume this workflow hook",
  );
}

export interface ProtectWebHandlerOptions {
  /**
   * Whether the request's caller holds `permission`: resolve the session
   * (`server.context(request)`) and check it, e.g. with `member_can`. Return
   * `undefined` when there is no session (401).
   */
  readonly can: (
    request: Request,
    permission: string,
  ) => boolean | undefined | Promise<boolean | undefined>;
}

function problem(status: 401 | 403): Response {
  return Response.json(
    {
      type: "about:blank",
      title: status === 401 ? "Unauthorized" : "Forbidden",
      status,
    },
    { status, headers: { "content-type": "application/problem+json" } },
  );
}

/**
 * Puts a route of the workflow web UI or a run's stream behind `permission`:
 * answers 401 without a session and 403 without the permission, as
 * `application/problem+json`.
 */
export function protectWebHandler(
  handler: (request: Request) => Response | Promise<Response>,
  permission: string,
  options: ProtectWebHandlerOptions,
): (request: Request) => Promise<Response> {
  return async (request) => {
    const allowed = await options.can(request, permission);

    if (allowed === undefined) {
      return problem(401);
    }

    if (!allowed) {
      return problem(403);
    }

    return handler(request);
  };
}
