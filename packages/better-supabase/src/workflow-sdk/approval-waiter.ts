import type { StandardSchemaV1 } from "@standard-schema/spec";

import { resumeHook } from "workflow/api";
import { HookNotFoundError } from "workflow/errors";

import type { ApprovalWaiter, ApprovalWakeOptions } from "./approval-wait.ts";

import {
  approvalWaiter as workflowApprovalWaiter,
  checkDecision,
  tokenOf,
} from "./approval-wait.ts";

export type {
  ApprovalHandle,
  ApprovalWaitCheckedOptions,
  ApprovalWaitCheckedResult,
  ApprovalWaiter,
  ApprovalWaitInvalid,
  ApprovalWaitOptions,
  ApprovalWaitResult,
  ApprovalWakeOptions,
  WorkflowApprovalWaiter,
} from "./approval-wait.ts";

/** Thrown by `approvalWaiter.wake` when the payload does not pass its `schema`. */
export class ApprovalDecisionInvalidError extends TypeError {
  readonly code = "APPROVAL_DECISION_INVALID";
  readonly issues: readonly StandardSchemaV1.Issue[];

  constructor(issues: readonly StandardSchemaV1.Issue[]) {
    super("better-supabase: the approval decision does not pass its schema");
    this.name = "ApprovalDecisionInvalidError";
    this.issues = issues;
  }
}

const WAKE_ATTEMPTS = 4;
const WAKE_RETRY_MS = 150;

/**
 * `wait` and `wake` for approvals that pause a workflow run. Inside a `"use
 * workflow"` function, import `approvalWaiter` from
 * `better-supabase/workflow-sdk/workflow` instead: this entry also loads the
 * workflow runtime.
 */
export const approvalWaiter: ApprovalWaiter = Object.freeze({
  create: <P = unknown>(token: string) =>
    workflowApprovalWaiter.create<P>(token),
  wait: workflowApprovalWaiter.wait.bind(workflowApprovalWaiter),
  async wake(
    token: string,
    payload: unknown = null,
    options: ApprovalWakeOptions = {},
  ): Promise<void> {
    const key = tokenOf(token);

    if (options.schema !== undefined) {
      const outcome = await checkDecision(options.schema, payload);

      if (!outcome.ok) {
        throw new ApprovalDecisionInvalidError(outcome.issues);
      }
    }

    // The approver can decide before the run reaches `createHook`, so a missing
    // hook is retried a few times before it counts as "nobody waits".
    for (let attempt = 1; ; attempt += 1) {
      try {
        await resumeHook(key, payload);

        return;
      } catch (cause) {
        if (!HookNotFoundError.is(cause) || attempt >= WAKE_ATTEMPTS) {
          throw cause;
        }

        await new Promise<void>((resolve) => {
          setTimeout(resolve, WAKE_RETRY_MS * attempt);
        });
      }
    }
  },
});

/** The outbox events of the approvals module that end a wait. */
export const APPROVAL_OUTCOME_EVENTS: readonly string[] = Object.freeze([
  "approval.approved",
  "approval.rejected",
  "approval.expired",
  "approval.cancelled",
]);

/** The payload `wakeOnApproval` resumes a run with. */
export interface ApprovalOutcome {
  /**
   * `true` only for `approval.approved`; a builder approval node takes the
   * branch from it.
   */
  readonly approved: boolean;
  readonly status: "approved" | "rejected" | "expired" | "cancelled";
  readonly requestId: string;
  /**
   * The user whose decision ended the request: the last approver for
   * `approved`, the rejecter for `rejected`. `null` for `expired` and
   * `cancelled`, and for a request the module settled without a user.
   */
  readonly decidedBy: string | null;
  /** That decision's comment, or `null`. */
  readonly comment: string | null;
}

export interface WakeOnApprovalOptions {
  /**
   * The hook token of the run that waits on the request, when it is not the
   * request id: a runner whose token is its run and node looks it up here.
   * Return `undefined` when no run waits, and `wakeOnApproval` returns
   * `false`.
   */
  readonly token?: (
    outcome: ApprovalOutcome,
  ) => string | undefined | PromiseLike<string | undefined>;
}

/** The part of an outbox event `wakeOnApproval` reads. */
export interface ApprovalOutcomeEvent {
  readonly type: string;
  readonly payload: unknown;
}

/**
 * Wakes the run waiting on an approval request once the approvals module
 * decides it: pass every outbox event from your consumer. For
 * `approval.approved`, `approval.rejected`, `approval.expired` and
 * `approval.cancelled` it calls `waiter.wake(<request id>, outcome)` and
 * returns `true`; other events return `false`. The request id is a random uuid,
 * so only `decide_approval` (and with it the approver check) can end the wait.
 * A wake for a request no run waits on is ignored.
 */
export async function wakeOnApproval(
  event: ApprovalOutcomeEvent,
  waiter: Pick<ApprovalWaiter, "wake"> = approvalWaiter,
  options: WakeOnApprovalOptions = {},
): Promise<boolean> {
  if (!APPROVAL_OUTCOME_EVENTS.includes(event.type)) {
    return false;
  }

  const payload = outcomePayload(event.payload);

  if (payload === undefined) {
    return false;
  }

  const requestId = payload.id;

  const status = statusOf(event.type);

  const outcome: ApprovalOutcome = {
    approved: status === "approved",
    status,
    requestId,
    decidedBy: payload.decidedBy,
    comment: payload.comment,
  };

  const token =
    options.token === undefined ? requestId : await options.token(outcome);

  if (token === undefined) {
    return false;
  }

  try {
    await waiter.wake(token, outcome);
  } catch (cause) {
    if (!HookNotFoundError.is(cause)) {
      throw cause;
    }
  }

  return true;
}

/** The fields of an approval event's payload that `wakeOnApproval` reads. */
interface OutcomePayload {
  readonly id: string;
  readonly decidedBy: string | null;
  readonly comment: string | null;
}

function outcomePayload(payload: unknown): OutcomePayload | undefined {
  if (
    typeof payload !== "object" ||
    payload === null ||
    !("id" in payload) ||
    typeof payload.id !== "string"
  ) {
    return undefined;
  }

  return {
    id: payload.id,
    decidedBy:
      "decidedBy" in payload && typeof payload.decidedBy === "string"
        ? payload.decidedBy
        : null,
    comment:
      "comment" in payload && typeof payload.comment === "string"
        ? payload.comment
        : null,
  };
}

function statusOf(type: string): ApprovalOutcome["status"] {
  switch (type) {
    case "approval.approved": {
      return "approved";
    }

    case "approval.rejected": {
      return "rejected";
    }

    case "approval.expired": {
      return "expired";
    }

    default: {
      return "cancelled";
    }
  }
}
