import { createHook, sleep } from "workflow";
import { resumeHook } from "workflow/api";
import { HookNotFoundError } from "workflow/errors";

/** How `approvalWaiter.wait` ended. */
export type ApprovalWaitResult<P> =
  | { readonly status: "resumed"; readonly payload: P }
  | { readonly status: "expired" };

export interface ApprovalWaitOptions {
  /** When the wait expires: a `Temporal.Instant` or an RFC 3339 timestamp. */
  readonly expiresAt: Temporal.Instant | string;
}

/** A registered approval hook, from `approvalWaiter.create`. */
export interface ApprovalHandle<P = unknown> {
  readonly token: string;
  /**
   * Waits until `expiresAt` (see `approvalWaiter.wait`), then disposes the
   * hook.
   */
  wait(options: ApprovalWaitOptions): Promise<ApprovalWaitResult<P>>;
  /** Releases the hook without waiting. */
  dispose(): void;
  /** `dispose`, so `using handle = approvalWaiter.create(token)` releases it. */
  [Symbol.dispose](): void;
}

/**
 * Pauses a workflow on an approval and resumes it by token. `wait` runs inside
 * a `"use workflow"` function; `wake` runs in server code, after the approver
 * was checked (`authorizeHook`, or the provider's `approverOf`). The token is
 * the approval request's id, so the code that records the decision can wake the
 * run without storing the hook.
 */
export interface ApprovalWaiter {
  /**
   * Registers the hook for `token` now and returns a handle to wait on it
   * later, so a `wake` that arrives while the workflow does other steps is not
   * missed. Call `wait` on the handle once, which also disposes the hook.
   */
  create<P = unknown>(token: string): ApprovalHandle<P>;
  /**
   * Waits for `wake(token, payload)` until `expiresAt`: `{ status: "resumed",
   * payload }`, or `{ status: "expired" }` when the time passes first (at once
   * for a past `expiresAt`).
   */
  wait<P = unknown>(
    token: string,
    options: ApprovalWaitOptions,
  ): Promise<ApprovalWaitResult<P>>;
  /** Resumes the run waiting on `token`; `payload` defaults to `null`. */
  wake(token: string, payload?: unknown): Promise<void>;
}

const RFC_3339 =
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/u;

function tokenOf(token: string): string {
  if (token === "") {
    throw new TypeError("An approval token is non-empty");
  }

  return token;
}

function epochOf(expiresAt: Temporal.Instant | string): number {
  if (typeof expiresAt !== "string") {
    return expiresAt.epochMilliseconds;
  }

  const text = expiresAt.toUpperCase();
  const epoch = RFC_3339.test(text) ? Date.parse(text) : Number.NaN;

  if (Number.isNaN(epoch)) {
    throw new TypeError(
      `expiresAt "${expiresAt}" is not an RFC 3339 timestamp`,
    );
  }

  return epoch;
}

const WAKE_ATTEMPTS = 4;
const WAKE_RETRY_MS = 150;

/** `wait` and `wake` for approvals that pause a workflow run. */
export const approvalWaiter: ApprovalWaiter = Object.freeze({
  create<P = unknown>(token: string): ApprovalHandle<P> {
    const key = tokenOf(token);
    const hook = createHook<P>({ token: key });

    const dispose = (): void => {
      hook.dispose();
    };

    return {
      token: key,
      dispose,
      [Symbol.dispose]: dispose,
      async wait(options: ApprovalWaitOptions) {
        const until = epochOf(options.expiresAt);

        // The workflow runtime replays Date.now() from the event log, so the
        // comparison is deterministic and Temporal need not exist in its sandbox.
        if (until <= Date.now()) {
          hook.dispose();

          return { status: "expired" };
        }

        try {
          return await Promise.race([
            hook.then((payload): ApprovalWaitResult<P> => ({
              status: "resumed",
              payload,
            })),
            sleep(new Date(until)).then((): ApprovalWaitResult<P> => ({
              status: "expired",
            })),
          ]);
        } finally {
          hook.dispose();
        }
      },
    };
  },
  async wait<P = unknown>(
    token: string,
    options: ApprovalWaitOptions,
  ): Promise<ApprovalWaitResult<P>> {
    const key = tokenOf(token);
    const until = epochOf(options.expiresAt);

    // A past `expiresAt` registers no hook.
    if (until <= Date.now()) {
      return { status: "expired" };
    }

    return approvalWaiter.create<P>(key).wait(options);
  },
  async wake(token: string, payload: unknown = null): Promise<void> {
    const key = tokenOf(token);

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
