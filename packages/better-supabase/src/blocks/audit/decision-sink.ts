import type { DecisionEvent, DecisionSink } from "../../core/decision.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { AuditEventInput } from "./audit-log.ts";

export interface DecisionAuditOptions {
  /** The audit `source`, such as `mcp`, `cli` or `api`. Defaults to `mcp`. */
  readonly source?: string;
  /** The tenant the call ran in, when the caller knows it. */
  readonly organizationId?: (event: DecisionEvent) => string | undefined;
}

const OUTCOMES: Readonly<Record<DecisionEvent["outcome"], string>> = {
  granted: "success",
  denied: "denied",
  "approval-required": "pending",
};

/**
 * The audit entry for one tool decision: `tool.granted`, `tool.denied` or
 * `tool.approval_required` in the `ai` category, with the tool as the record,
 * the principal as the actor and the agent or OAuth client as the actor kind
 * and label. The permission, the reason and the client id go in the metadata.
 */
export function auditDecisionOf(
  event: DecisionEvent,
  options: DecisionAuditOptions = {},
): AuditEventInput {
  const organizationId = options.organizationId?.(event);
  const { actor } = event;

  return {
    eventType: `tool.${event.outcome.replace("-", "_")}`,
    category: "ai",
    outcome: OUTCOMES[event.outcome],
    source: options.source ?? "mcp",
    targetType: "tool",
    record: event.tool,
    ...(event.principal === undefined ? {} : { actorId: event.principal }),
    ...(actor === undefined
      ? {}
      : { actorKind: actor.kind, actorLabel: actor.id }),
    ...(event.requestId === undefined ? {} : { requestId: event.requestId }),
    ...(organizationId === undefined ? {} : { organizationId }),
    metadata: {
      tool: event.tool,
      ...(event.permission === undefined
        ? {}
        : { permission: event.permission }),
      ...(event.reason === undefined ? {} : { reason: event.reason }),
      ...(actor?.clientId === undefined ? {} : { clientId: actor.clientId }),
    },
  };
}

/**
 * An `onDecision` sink that writes each tool decision of the MCP server, the
 * agent runner or an API route to the audit log through the audit client's
 * `record`, so the log answers which token called which tool and how it ended.
 * Like every sink it only observes: a failed write never changes the call.
 */
export function decisionAuditSink(
  record: (event: AuditEventInput) => AsyncResult<string>,
  options: DecisionAuditOptions = {},
): DecisionSink {
  return async (event) => {
    await record(auditDecisionOf(event, options));
  };
}
