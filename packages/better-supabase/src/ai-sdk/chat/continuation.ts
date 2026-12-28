import type { ToolSet, UIMessage } from "ai";

import { isToolUIPart } from "ai";

import type { AuthSession } from "../../auth/view.ts";
import type { DbError } from "../../core/errors.ts";
import type { AssistantActor } from "./assistant-types.ts";

import { dbError } from "../../core/errors.ts";

/** A decision on one tool approval of a stored answer. */
export interface AssistantDecision {
  readonly approvalId: string;
  readonly approved: boolean;
  readonly reason?: string;
}

/** The output of a tool the caller ran, or why it failed. */
export type AssistantToolOutput =
  | { readonly toolCallId: string; readonly output: unknown }
  | { readonly toolCallId: string; readonly errorText: string };

/** What continues a stored answer. */
export interface AssistantContinuation {
  /** The stored answer to continue. Defaults to the chat's last one. */
  readonly messageId?: string;
  readonly decisions?: readonly AssistantDecision[];
  readonly outputs?: readonly AssistantToolOutput[];
}

/**
 * The `metadata` of a tool a protocol caller runs itself. The AI SDK stores it
 * on the tool call, so only a call to such a tool takes an output from the
 * caller later; the app's own tools never do.
 */
const CLIENT_TOOL: { readonly clientTool: true } = { clientTool: true };

type Part = UIMessage["parts"][number];

const isClientCall = (part: Part): boolean =>
  isToolUIPart(part) &&
  part.state === "input-available" &&
  part.providerExecuted !== true &&
  part.toolMetadata?.["clientTool"] === true;

/** `tools` marked as run by the caller, without an `execute`. */
export function asClientTools(tools: ToolSet): ToolSet {
  return Object.fromEntries(
    Object.entries(tools).map(([name, { execute: _execute, ...tool }]) => [
      name,
      { ...tool, metadata: CLIENT_TOOL },
    ]),
  );
}

/** The calls of an answer that wait for an output of the caller. */
export function clientCallsWaiting(message: UIMessage): readonly string[] {
  return message.parts.flatMap((part) =>
    isToolUIPart(part) && isClientCall(part) ? [part.toolCallId] : [],
  );
}

/** Whether an answer waits for an approval. */
export function approvalsWaiting(message: UIMessage): boolean {
  return message.parts.some(
    (part) => isToolUIPart(part) && part.state === "approval-requested",
  );
}

/**
 * Who asks, when it is not the user alone: the API key, the OAuth client, the
 * agent or the admin of a verified session. Pass it as the `actor` of an
 * `AssistantContext`.
 */
export function assistantActorOf(
  session: Exclude<AuthSession, { readonly kind: "none" | "invalid" }>,
): AssistantActor | undefined {
  switch (session.kind) {
    case "apiKey": {
      return { kind: "service", id: session.keyId };
    }

    case "secret": {
      return { kind: "service", id: session.keyName };
    }

    case "user": {
      const { actor, claims } = session;

      if (actor !== undefined) {
        return {
          kind:
            actor.kind === "support" || actor.kind === "impersonation"
              ? "user"
              : "agent",
          id: actor.id,
        };
      }

      const client = claims["client_id"];

      return typeof client === "string" && client !== ""
        ? { kind: "agent", id: client }
        : undefined;
    }

    default: {
      const unreachable: never = session;

      return unreachable;
    }
  }
}

const notHuman = (): DbError =>
  dbError("forbidden", "Only the user can decide an approval.", {
    code: "ACTOR_APPROVAL_FORBIDDEN",
  });

const notPending = (): DbError =>
  dbError("conflict", "No pending approval matches the decision.", {
    code: "AI_APPROVAL_NOT_PENDING",
  });

/**
 * Copies the approval decisions of `sent` onto the stored assistant message
 * `stored`. Nothing else the client sent is used, so a forged output or input
 * changes nothing. With a `secret`, a decision must carry the signature the
 * stored request has. Only a `principal` decides.
 */
export function decide(
  stored: UIMessage,
  sent: UIMessage,
  options: {
    readonly secret: string | Uint8Array | undefined;
    readonly principal: boolean;
  },
): UIMessage | DbError {
  if (!options.principal) {
    return notHuman();
  }

  const decisions = sent.parts.filter(isToolUIPart);
  const outcome = { applied: 0, forged: false };

  const parts = stored.parts.map((part) => {
    if (!isToolUIPart(part) || part.approval === undefined) {
      return part;
    }

    const { approval } = part;

    const match = decisions.find(
      (candidate) =>
        candidate.toolCallId === part.toolCallId &&
        candidate.state === "approval-responded" &&
        candidate.approval.id === approval.id,
    );

    if (match?.state !== "approval-responded") {
      return part;
    }

    if (
      options.secret !== undefined &&
      match.approval.signature !== approval.signature
    ) {
      outcome.forged = true;

      return part;
    }

    if (part.state !== "approval-requested") {
      return part;
    }

    outcome.applied += 1;

    return responded(part, match.approval.approved, match.approval.reason);
  });

  if (outcome.forged) {
    return dbError("forbidden", "The approval does not match its request.", {
      code: "AI_APPROVAL_SIGNATURE",
    });
  }

  return outcome.applied === 0 ? notPending() : { ...stored, parts };
}

type Requested = Extract<Part, { state: "approval-requested" }>;

/** `part` with the user's decision. */
function responded(
  part: Requested,
  approved: boolean,
  reason: string | undefined,
): Part {
  // SAFETY: only the decision and its reason change; the part keeps its tool, input and signature.
  return {
    ...part,
    state: "approval-responded" as const,
    approval: {
      ...part.approval,
      approved,
      ...(reason === undefined ? {} : { reason }),
    },
  };
}

/**
 * Puts decisions and caller outputs onto the stored answer `stored`. Each one
 * has to match something the answer waits for; unknown ones are skipped. The
 * answer continues only when nothing of it waits any more, so a partial
 * continuation never drops a call. Only a `principal` decides, and only a
 * finished answer (`complete`) takes outputs, because a call the server was
 * still running also looks unanswered.
 */
export function settle(
  stored: UIMessage,
  continuation: AssistantContinuation,
  options: { readonly complete: boolean; readonly principal: boolean },
): UIMessage | DbError {
  const { decisions = [], outputs = [] } = continuation;

  if (decisions.length > 0 && !options.principal) {
    return notHuman();
  }

  let applied = 0;

  const parts = stored.parts.map((part): Part => {
    if (!isToolUIPart(part)) {
      return part;
    }

    if (part.state === "approval-requested") {
      const { id } = part.approval;
      const decision = decisions.find(({ approvalId }) => approvalId === id);

      if (decision === undefined) {
        return part;
      }

      applied += 1;

      return responded(part, decision.approved, decision.reason);
    }

    const output = outputs.find(
      ({ toolCallId }) => toolCallId === part.toolCallId,
    );

    if (output === undefined || !options.complete || !isClientCall(part)) {
      return part;
    }

    applied += 1;

    // SAFETY: the state and its output belong together; the rest of the part stays.
    return {
      ...part,
      ...("errorText" in output
        ? { state: "output-error" as const, errorText: output.errorText }
        : { state: "output-available" as const, output: output.output }),
    } as Part;
  });

  if (applied === 0) {
    return decisions.length > 0
      ? notPending()
      : dbError("conflict", "No pending tool call matches the output.", {
          code: "AI_TOOL_OUTPUT_NOT_PENDING",
        });
  }

  const next = { ...stored, parts };

  if (approvalsWaiting(next)) {
    return dbError("conflict", "Every pending approval needs a decision.", {
      code: "AI_APPROVAL_PENDING",
    });
  }

  return clientCallsWaiting(next).length > 0
    ? dbError("conflict", "Every pending tool call needs an output.", {
        code: "AI_TOOL_OUTPUT_PENDING",
      })
    : next;
}
