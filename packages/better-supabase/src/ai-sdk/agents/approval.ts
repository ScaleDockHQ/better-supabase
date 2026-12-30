import type { ToolApprovalStatus, ToolLoopAgentSettings, ToolSet } from "ai";

import type { SessionActor } from "../../auth/actor.ts";
import type { AiToolPolicy } from "../../blocks/ai-chat/ai-chat.ts";
import type { AnyAuthorizer } from "../../core/authorizer.ts";
import type {
  AuthorizationActor,
  DecisionEvent,
  DecisionSink,
} from "../../core/decision.ts";
import type { RequestContext } from "../../core/plugin.ts";
import type {
  AgentRunContext,
  AgentToolAuthorizer,
  AgentToolOperation,
  AgentUntrustedCheck,
} from "./authorization.ts";

import { DbException } from "../../core/db-exception.ts";
import { emitDecision } from "../../core/decision.ts";
import {
  assertToolDelegated,
  authorizedToolOutcome,
  runAuthorizationActor,
  toolPermitted,
} from "./authorization.ts";

/**
 * The `toolApproval` setting that makes the tenant's `ask` tools wait for the
 * user.
 */
export function agentToolApproval(
  tools: ToolSet,
  policies: Readonly<Record<string, AiToolPolicy>> = {},
): Record<string, "user-approval"> {
  const approval: Record<string, "user-approval"> = {};

  for (const name of Object.keys(tools)) {
    if (policies[name] === "ask") {
      approval[name] = "user-approval";
    }
  }

  return approval;
}

/** A `toolApproval` function, as `ToolLoopAgent` takes it. */
export type AgentToolApprovalFunction = Extract<
  NonNullable<ToolLoopAgentSettings<never, ToolSet>["toolApproval"]>,
  (options: never) => unknown
>;

const APPROVAL_RANK = {
  "not-applicable": 0,
  approved: 1,
  "user-approval": 2,
  denied: 3,
} as const;

const approvalType = (status: ToolApprovalStatus): keyof typeof APPROVAL_RANK =>
  status === undefined
    ? "not-applicable"
    : typeof status === "string"
      ? status
      : status.type;

export interface ApprovalChecks {
  readonly actor: SessionActor | undefined;
  readonly approve: AgentToolApprovalFunction | undefined;
  /** The tenant's `ask` tools, the provider's high-risk ones and effects. */
  readonly ask: Readonly<Record<string, "user-approval">>;
  readonly authorizeTool: AgentToolAuthorizer | undefined;
  readonly authorizer: AnyAuthorizer | undefined;
  readonly context: RequestContext | undefined;
  readonly untrusted: AgentUntrustedCheck | undefined;
  readonly operation: (name: string) => AgentToolOperation;
  readonly run: AgentRunContext;
  readonly onDecision: DecisionSink | undefined;
}

/** The agent of a run as the decision's actor, with the session's chain. */
function runActor(
  run: AgentRunContext,
  actor: SessionActor | undefined,
): AuthorizationActor {
  const chain = actor?.kind === "agent" ? actor.chain : undefined;

  return {
    ...runAuthorizationActor(run),
    ...(chain === undefined ? {} : { chain }),
  };
}

/**
 * The delegation check, the permission check, then the app's `toolApproval`,
 * then the `ask` tools: a tool the session's agent wasn't delegated or a
 * refused permission denies, and otherwise the stricter answer wins (`denied`,
 * then `user-approval`). A function that throws denies the call. Each call ends
 * in one decision event for `onDecision`.
 */
export function composedApproval(
  checks: ApprovalChecks,
): AgentToolApprovalFunction {
  const actor = runActor(checks.run, checks.actor);
  const requestId = checks.context?.requestId;

  const decide = (
    tool: string,
    outcome: DecisionEvent["outcome"],
    reason?: string,
  ): void => {
    const { permission } = checks.operation(tool);

    emitDecision(checks.onDecision, {
      principal: checks.run.userId,
      actor,
      permission: typeof permission === "string" ? permission : undefined,
      outcome,
      ...(reason === undefined ? {} : { reason }),
      tool,
      ...(typeof requestId === "string" ? { requestId } : {}),
    });
  };

  const deny = (tool: string, reason: string) => {
    decide(tool, "denied", reason);

    return { type: "denied", reason } as const;
  };

  return async (options) => {
    const { toolName } = options.toolCall;
    const input: unknown = options.toolCall.input;

    try {
      assertToolDelegated(checks.actor, toolName);
    } catch (error) {
      return deny(
        toolName,
        error instanceof DbException
          ? error.error.message
          : "The tool was not delegated",
      );
    }

    let authorizerAsk = false;

    if (checks.authorizer === undefined && checks.authorizeTool === undefined) {
      const operation = checks.operation(toolName);

      if (operation.permission !== false) {
        return deny(
          toolName,
          "Tool execution requires an authorizer, authorizeTool, or an explicit public permission",
        );
      }
    }

    if (checks.authorizer !== undefined) {
      const operation = checks.operation(toolName);

      const outcome = await authorizedToolOutcome(
        checks.authorizer,
        operation,
        { ...checks.run, toolName, operation: operation.operation, input },
        checks.context,
        checks.untrusted,
      );

      if (outcome === "denied") {
        return deny(toolName, "The caller may not use this tool");
      }

      if (outcome === "approval-required") {
        authorizerAsk = true;
      }
    }

    if (checks.authorizeTool !== undefined) {
      const operation = checks.operation(toolName);

      const permitted = await toolPermitted(checks.authorizeTool, operation, {
        ...checks.run,
        toolName,
        operation: operation.operation,
        input,
      });

      if (!permitted) {
        return deny(toolName, "The caller may not use this tool");
      }
    }

    let status: ToolApprovalStatus = "not-applicable";

    if (checks.approve !== undefined) {
      try {
        status = await checks.approve(options);
      } catch {
        return deny(toolName, "The tool approval check failed");
      }
    }

    const asked = authorizerAsk || checks.ask[toolName] !== undefined;

    const answer =
      asked &&
      APPROVAL_RANK[approvalType(status)] < APPROVAL_RANK["user-approval"]
        ? "user-approval"
        : status;

    const type = approvalType(answer);

    decide(
      toolName,
      type === "denied"
        ? "denied"
        : type === "user-approval"
          ? "approval-required"
          : "granted",
      type === "denied" && typeof answer === "object"
        ? answer.reason
        : undefined,
    );

    return answer;
  };
}
