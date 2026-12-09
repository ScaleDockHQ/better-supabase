import { createHook, sleep } from "workflow";

// This module runs inside `"use workflow"` functions: it imports only
// `workflow`, so the workflow bundle stays free of Node-only modules. `wake`
// lives in `approval-waiter.ts`, which adds `workflow/api`.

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
export interface WorkflowApprovalWaiter {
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
}

/**
 * `approvalWaiter` from `better-supabase/workflow-sdk`: `create` and `wait`
 * plus `wake` for server code.
 */
export interface ApprovalWaiter extends WorkflowApprovalWaiter {
  /** Resumes the run waiting on `token`; `payload` defaults to `null`. */
  wake(token: string, payload?: unknown): Promise<void>;
}

const RFC_3339 =
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/u;

export function tokenOf(token: string): string {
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

/**
 * `create` and `wait` for approvals that pause a workflow run, safe to import
 * from a `"use workflow"` function. `wake` comes from
 * `better-supabase/workflow-sdk`.
 */
export const approvalWaiter: WorkflowApprovalWaiter = Object.freeze({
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
});
