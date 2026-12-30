import type { LanguageModel } from "ai";

import type {
  AgentActOptions,
  SessionActor,
  ToolDelegation,
} from "../../auth/actor.ts";
import type { Agent } from "../../blocks/agents/agents.ts";
import type { AuthorizationOperation } from "../../config/authorization.ts";
import type {
  AnyAuthorizer,
  AuthorizationOutcome,
  AuthorizationPurpose,
} from "../../core/authorizer.ts";
import type { AuthorizationActor } from "../../core/decision.ts";
import type { OperationTable } from "../../core/operations.ts";
import type { RequestContext } from "../../core/plugin.ts";

import { toolDelegated, undelegatedToolError } from "../../auth/actor.ts";
import {
  checkPermission,
  outcomesOfMany,
  runtimeOfContext,
} from "../../core/authorizer.ts";
import { DbException } from "../../core/db-exception.ts";
import { dbError } from "../../core/errors.ts";
import {
  OPERATION_PREFIXES,
  operationMeta,
  operationPermission,
} from "../../core/operations.ts";

/**
 * Who runs an agent: the user from the verified session, never a model or tool
 * value.
 */
export interface AgentCaller {
  readonly userId: string;
  /** The tenant of the run; the agent's own tenant when unset. */
  readonly organizationId?: string;
}

/**
 * The agent as the actor of a run. It acts for the caller and is never the
 * principal.
 */
export interface AgentActor {
  readonly kind: "agent";
  readonly id: string;
}

/**
 * Who a run is for. `userId` is the principal: the invoking user, or the
 * publishing user for a run nobody invoked. The agent only appears as `actor`.
 */
export type AgentRunContext = {
  readonly userId: string | undefined;
  readonly organizationId: string | undefined;
  readonly actor: AgentActor;
  /**
   * The `act` level a tool's database calls carry, with the run's tools: pass
   * `agentClaims(claims, run.act)` to `asUser` or `forContext`, so a tool
   * writes as the user, with the agent recorded as the actor.
   */
  readonly act: AgentActOptions;
};

/**
 * The run context for an agent row, its caller and the tools it may call,
 * frozen. The run's `act` is read-only unless `write` is `true`, and a
 * read-only agent `actor` (the session's own agent level) keeps it read-only
 * whatever `write` says: an agent writes only when the user delegated writes.
 */
export function agentRunContext(
  agent: Pick<Agent, "id" | "organizationId">,
  caller?: AgentCaller,
  tools: readonly string[] = [],
  actor?: SessionActor,
  write = false,
): AgentRunContext {
  const readOnly = !write || (actor?.kind === "agent" && actor.readOnly);

  return Object.freeze({
    userId: caller?.userId,
    organizationId: caller?.organizationId ?? agent.organizationId,
    actor: Object.freeze({ kind: "agent", id: agent.id }),
    act: Object.freeze({
      agent: agent.id,
      tools: Object.freeze([...tools]),
      readOnly,
    }),
  });
}

/**
 * The agent of a run as `context.actor` of an authorization request, with what
 * the run is limited to: its tools and whether it may only read.
 */
export function runAuthorizationActor(
  run: Pick<AgentRunContext, "actor" | "act">,
): AuthorizationActor {
  return {
    kind: "agent",
    id: run.actor.id,
    tools: run.act.tools ?? [],
    readOnly: run.act.readOnly ?? true,
  };
}

/**
 * Throws a forbidden `DbException` (`AGENT_TOOL_NOT_DELEGATED`) when the actor
 * is an agent whose `act.tools` does not list `toolName`.
 */
export function assertToolDelegated(
  actor: ToolDelegation | undefined,
  toolName: string,
): void {
  if (!toolDelegated(actor, toolName)) {
    throw new DbException(undelegatedToolError(toolName));
  }
}

/**
 * The permission each tool needs when the provider's operations name none: a
 * permission key, or `false` for a tool that is public by design.
 */
export type AgentToolPermissions = Readonly<Record<string, string | false>>;

/** The provider operation each tool checks, in place of `ai.tool.<name>`. */
export type AgentToolOperations = Readonly<Record<string, string>>;

/** The operation an AI tool is, with what the provider says about it. */
export interface AgentToolOperation {
  /** `ai.tool.<name>`. */
  readonly operation: string;
  /**
   * The permission the tool needs; `false` when public, `undefined` when none
   * is declared.
   */
  readonly permission: string | false | undefined;
  readonly risk?: NonNullable<AuthorizationOperation["meta"]>["risk"];
  readonly effects?: NonNullable<AuthorizationOperation["meta"]>["effects"];
  readonly title?: string;
}

/**
 * The operation of the tool `name`: the provider's entry for the tool's
 * operation (from `toolOperations`, default `ai.tool.<name>`) first, then the
 * tool's own permission from `permissions`.
 */
export function agentToolOperation(
  name: string,
  operations?: OperationTable,
  permissions: AgentToolPermissions = {},
  toolOperations: AgentToolOperations = {},
): AgentToolOperation {
  const operation =
    (Object.hasOwn(toolOperations, name) ? toolOperations[name] : undefined) ??
    `${OPERATION_PREFIXES.aiTool}${name}`;

  const own = Object.hasOwn(permissions, name) ? permissions[name] : undefined;

  const permission =
    operationPermission(
      operations,
      operation,
      typeof own === "string" ? own : undefined,
    ) ?? (own === false ? false : undefined);

  const meta = operationMeta(operations, operation);

  return {
    operation,
    permission,
    ...(meta?.risk === undefined ? {} : { risk: meta.risk }),
    ...(meta?.effects === undefined ? {} : { effects: meta.effects }),
    ...(meta?.title === undefined ? {} : { title: meta.title }),
  };
}

/** What `authorizeTool` gets with the permission. */
export type AgentToolCallContext = AgentRunContext & {
  readonly toolName: string;
  readonly operation: string;
  /** The model's arguments; treat them as untrusted input. */
  readonly input: unknown;
};

/** What the runtime's `results` filter gets with the items. */
export type AgentResultsContext = AgentRunContext & {
  readonly toolName: string;
  readonly query: string;
};

/** Decides whether the caller may run a model. */
export type AgentModelAuthorizer = (
  modelId: string,
  context: AgentRunContext,
) => boolean | PromiseLike<boolean>;

/** Decides whether the caller holds a tool's permission. */
export type AgentToolAuthorizer = (
  permission: string,
  context: AgentToolCallContext,
) => boolean | PromiseLike<boolean>;

/**
 * Answers whether the run has read content from outside the app, such as an
 * email or a web page. A throw counts as untrusted (fail closed).
 */
export type AgentUntrustedCheck = (
  run: AgentRunContext,
) => boolean | PromiseLike<boolean>;

/** The id `authorizeModel` gets: the string itself, or the model's `modelId`. */
export function modelIdOf(model: LanguageModel): string {
  return typeof model === "string" ? model : model.modelId;
}

/** The forbidden error of a model the app's check refused. */
export function modelNotAllowed(modelId: string): DbException {
  return new DbException(
    dbError("forbidden", `The model ${modelId} is not allowed.`, {
      code: "AI_MODEL_NOT_ALLOWED",
    }),
  );
}

/**
 * Throws a forbidden `DbException` unless `authorize` allows the model; a throw
 * refuses.
 */
export async function assertModelAllowed(
  authorize: AgentModelAuthorizer,
  model: LanguageModel,
  context: AgentRunContext,
): Promise<void> {
  const modelId = modelIdOf(model);
  let allowed: unknown;

  try {
    allowed = await authorize(modelId, context);
  } catch {
    throw modelNotAllowed(modelId);
  }

  if (allowed !== true) {
    throw modelNotAllowed(modelId);
  }
}

/**
 * Whether the call may run as far as permissions go: a tool the run's
 * `act.tools` doesn't list is refused, a tool with no declared permission is
 * refused, a public one is allowed without a check, and a check that throws
 * refuses.
 */
export async function toolPermitted(
  authorize: AgentToolAuthorizer,
  operation: AgentToolOperation,
  context: AgentToolCallContext,
): Promise<boolean> {
  if (!toolDelegated({ kind: "agent", ...context.act }, context.toolName)) {
    return false;
  }

  if (operation.permission === false) {
    return true;
  }

  if (operation.permission === undefined) {
    return false;
  }

  try {
    const permitted: unknown = await authorize(operation.permission, context);

    return permitted === true;
  } catch {
    return false;
  }
}

function toolPurpose(operation: AgentToolOperation): AuthorizationPurpose {
  const readOnly =
    operation.effects !== undefined &&
    operation.effects.length > 0 &&
    operation.effects.every((effect) => effect === "read");

  return { operation: "tool", intent: readOnly ? "read" : "write" };
}

async function isUntrusted(
  check: AgentUntrustedCheck | undefined,
  run: AgentRunContext,
): Promise<boolean> {
  if (check === undefined) {
    return false;
  }

  try {
    const value: unknown = await check(run);

    return value === true;
  } catch {
    return true;
  }
}

function withRunTenant(
  requestContext: RequestContext | undefined,
  run: AgentRunContext,
): RequestContext | undefined {
  if (run.organizationId === undefined) {
    return requestContext;
  }

  if (requestContext === undefined) {
    return { tenant: run.organizationId };
  }

  return requestContext.tenant === undefined
    ? { ...requestContext, tenant: run.organizationId }
    : requestContext;
}

/**
 * Checks one tool call against an `Authorizer`: a tool outside `act.tools` or
 * without a declared permission is denied, a public one (`permission: false`)
 * is granted without a check, and `untrusted` sets
 * `AuthorizationContext.untrusted` on the request. The subject is the user (the
 * principal) and the agent is `context.actor`.
 */
export async function authorizedToolOutcome(
  authorizer: AnyAuthorizer | undefined,
  operation: AgentToolOperation,
  context: AgentToolCallContext,
  requestContext: RequestContext | undefined,
  untrusted?: AgentUntrustedCheck,
): Promise<AuthorizationOutcome["outcome"]> {
  if (!toolDelegated({ kind: "agent", ...context.act }, context.toolName)) {
    return "denied";
  }

  if (operation.permission === false) {
    return "granted";
  }

  if (operation.permission === undefined) {
    return "denied";
  }

  const effectiveContext = withRunTenant(requestContext, context);
  const runtime = runtimeOfContext(effectiveContext);
  const untrustedFlag = await isUntrusted(untrusted, context);

  const isObject =
    typeof context.input === "object" &&
    context.input !== null &&
    !Array.isArray(context.input);

  // SAFETY: a non-array object is a JSON object of tool arguments.
  const properties = isObject
    ? (context.input as Readonly<Record<string, unknown>>)
    : undefined;

  const result = await checkPermission({
    authorizer,
    permission: operation.permission,
    resource: {
      type: "ai_tool",
      id: context.toolName,
      ...(properties ? { properties, source: "input" } : {}),
    },
    context: effectiveContext,
    ...toolPurpose(operation),
    ...(runtime ? { runtime } : {}),
    ...(untrustedFlag ? { untrusted: true } : {}),
    actor: runAuthorizationActor(context),
  });

  if (result.ok) {
    return "granted";
  }

  return result.error.code === "APPROVAL_REQUIRED"
    ? "approval-required"
    : "denied";
}

/** Options for `agentPermittedTools`. */
export interface AgentPermittedToolsOptions {
  readonly context: RequestContext | undefined;
  readonly run: AgentRunContext;
  readonly operations?: OperationTable;
  readonly permissions?: AgentToolPermissions;
  readonly toolOperations?: AgentToolOperations;
  readonly untrusted?: AgentUntrustedCheck;
}

/**
 * Which tools the caller may use, in `names` order: one `evaluations` batch
 * through `outcomesOfMany`, so an app can hide tools the caller cannot use
 * before the model sees them. A tool outside `run.act.tools`, without a
 * declared permission or with an unknown permission key is `false`; a public
 * tool (`permission: false`) is `true`; a tool that needs approval stays `true`
 * so the run can pause for approval when the model calls it.
 */
export async function agentPermittedTools(
  authorizer: AnyAuthorizer | undefined,
  names: readonly string[],
  options: AgentPermittedToolsOptions,
): Promise<readonly boolean[]> {
  const shown = names.map(() => false);

  const pending: {
    readonly index: number;
    readonly name: string;
    readonly operation: AgentToolOperation;
  }[] = [];

  for (const [index, name] of names.entries()) {
    if (!toolDelegated({ kind: "agent", ...options.run.act }, name)) {
      continue;
    }

    const operation = agentToolOperation(
      name,
      options.operations,
      options.permissions,
      options.toolOperations,
    );

    if (operation.permission === false) {
      shown[index] = true;
      continue;
    }

    if (operation.permission === undefined || !authorizer) {
      continue;
    }

    try {
      authorizer.key(operation.permission);
      pending.push({ index, name, operation });
    } catch {
      // An unknown permission leaves the tool hidden.
    }
  }

  if (pending.length === 0) {
    return shown;
  }

  const untrustedFlag = await isUntrusted(options.untrusted, options.run);
  const requestContext = withRunTenant(options.context, options.run);
  const actor = runAuthorizationActor(options.run);

  const outcomes = await outcomesOfMany(
    authorizer,
    pending.map(({ name, operation }) => ({
      permission: operation.permission,
      resource: { type: "ai_tool", id: name },
      purpose: toolPurpose(operation),
      ...(untrustedFlag ? { untrusted: true } : {}),
      actor,
    })),
    requestContext,
    runtimeOfContext(requestContext),
  );

  for (const [position, entry] of pending.entries()) {
    const outcome = outcomes[position];

    shown[entry.index] =
      outcome === "granted" || outcome === "approval-required";
  }

  return shown;
}
