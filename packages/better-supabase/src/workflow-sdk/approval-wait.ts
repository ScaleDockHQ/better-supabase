import type { StandardSchemaV1 } from "@standard-schema/spec";

import { createHook, sleep } from "workflow";

// This module runs inside `"use workflow"` functions: it imports only
// `workflow`, so the workflow bundle stays free of Node-only modules. `wake`
// lives in `approval-waiter.ts`, which adds `workflow/api`.

/** How `approvalWaiter.wait` ended. */
export type ApprovalWaitResult<P> =
  | { readonly status: "resumed"; readonly payload: P }
  | { readonly status: "expired" };

export interface ApprovalWaitOptions<P = unknown> {
  /** When the wait expires: a `Temporal.Instant` or an RFC 3339 timestamp. */
  readonly expiresAt: Temporal.Instant | string;
  /**
   * Reads the decision when the request is already decided, and `undefined`
   * while it is open. Pass a `"use step"` function. `wait` calls it once, after
   * the hook exists and before it waits, and resumes with what it returns: a
   * decision made before the run reached its hook wakes nothing, and this read
   * is what finds it.
   */
  readonly decided?: () => P | undefined | PromiseLike<P | undefined>;
}

/**
 * `ApprovalWaitOptions` with a Standard Schema for the decision: the wait
 * resumes with the schema's output, or ends `invalid` when the payload does not
 * pass it.
 */
export interface ApprovalWaitCheckedOptions<
  S extends StandardSchemaV1,
> extends ApprovalWaitOptions {
  readonly schema: S;
}

/**
 * How a wait with a `schema` ended when the decision did not pass it. The run
 * never sees the payload, so a malformed decision can't take a branch.
 */
export interface ApprovalWaitInvalid {
  readonly status: "invalid";
  readonly issues: readonly StandardSchemaV1.Issue[];
}

/** How `approvalWaiter.wait` with a `schema` ended. */
export type ApprovalWaitCheckedResult<S extends StandardSchemaV1> =
  | ApprovalWaitResult<StandardSchemaV1.InferOutput<S>>
  | ApprovalWaitInvalid;

/** The options `approvalWaiter.wake` takes. */
export interface ApprovalWakeOptions {
  /**
   * Checks the payload before the run resumes: a payload that does not pass
   * throws `ApprovalDecisionInvalidError` and resumes nothing.
   */
  readonly schema?: StandardSchemaV1;
}

/**
 * Runs a Standard Schema: the output, or the issues. A schema that throws
 * counts as invalid, so an unexpected decision never resumes a branch.
 */
export async function checkDecision(
  schema: StandardSchemaV1,
  payload: unknown,
): Promise<
  | { readonly ok: true; readonly value: unknown }
  | { readonly ok: false; readonly issues: readonly StandardSchemaV1.Issue[] }
> {
  try {
    const outcome = await schema["~standard"].validate(payload);

    return outcome.issues === undefined
      ? { ok: true, value: outcome.value }
      : { ok: false, issues: outcome.issues };
  } catch (cause) {
    return {
      ok: false,
      issues: [
        {
          message: cause instanceof Error ? cause.message : "The schema threw",
        },
      ],
    };
  }
}

/** A registered approval hook, from `approvalWaiter.create`. */
export interface ApprovalHandle<P = unknown> {
  readonly token: string;
  /**
   * Waits until `expiresAt` (see `approvalWaiter.wait`), then disposes the
   * hook.
   */
  wait(options: ApprovalWaitOptions<P>): Promise<ApprovalWaitResult<P>>;
  /**
   * `wait` that checks the decision against `schema` (see
   * `ApprovalWaitInvalid`).
   */
  wait<S extends StandardSchemaV1>(
    options: ApprovalWaitCheckedOptions<S>,
  ): Promise<ApprovalWaitCheckedResult<S>>;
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
   * for a past `expiresAt`). With `decided`, a request that was decided before
   * the hook existed resumes with that decision.
   */
  wait<P = unknown>(
    token: string,
    options: ApprovalWaitOptions<P>,
  ): Promise<ApprovalWaitResult<P>>;
  /**
   * `wait` that checks the decision against `schema`: `resumed` with the
   * schema's output, or `invalid` with its issues.
   */
  wait<S extends StandardSchemaV1>(
    token: string,
    options: ApprovalWaitCheckedOptions<S>,
  ): Promise<ApprovalWaitCheckedResult<S>>;
}

/**
 * `approvalWaiter` from `better-supabase/workflow-sdk`: `create` and `wait`
 * plus `wake` for server code.
 */
export interface ApprovalWaiter extends WorkflowApprovalWaiter {
  /**
   * Resumes the run waiting on `token`; `payload` defaults to `null`. With a
   * `schema`, a payload that does not pass throws
   * `ApprovalDecisionInvalidError` and resumes nothing.
   */
  wake(
    token: string,
    payload?: unknown,
    options?: ApprovalWakeOptions,
  ): Promise<void>;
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

type AnyWaitOptions = ApprovalWaitOptions & {
  readonly schema?: StandardSchemaV1;
};

type AnyWaitResult = ApprovalWaitResult<unknown> | ApprovalWaitInvalid;

async function checked(
  result: ApprovalWaitResult<unknown>,
  schema: StandardSchemaV1 | undefined,
): Promise<AnyWaitResult> {
  if (schema === undefined || result.status !== "resumed") {
    return result;
  }

  const outcome = await checkDecision(schema, result.payload);

  return outcome.ok
    ? { status: "resumed", payload: outcome.value }
    : { status: "invalid", issues: outcome.issues };
}

function handleOf<P>(key: string): ApprovalHandle<P> {
  const hook = createHook<unknown>({ token: key });

  const dispose = (): void => {
    hook.dispose();
  };

  async function wait(options: AnyWaitOptions): Promise<AnyWaitResult> {
    const until = epochOf(options.expiresAt);

    // The workflow runtime replays Date.now() from the event log, so the
    // comparison is deterministic and Temporal need not exist in its sandbox.
    if (until <= Date.now()) {
      hook.dispose();

      return { status: "expired" };
    }

    try {
      // The hook is registered above, so a decision from here on reaches it,
      // and this read finds one that came before.
      const already = await options.decided?.();

      if (already !== undefined) {
        return await checked(
          { status: "resumed", payload: already },
          options.schema,
        );
      }

      const result = await Promise.race([
        hook.then((payload): ApprovalWaitResult<unknown> => ({
          status: "resumed",
          payload,
        })),
        sleep(new Date(until)).then((): ApprovalWaitResult<unknown> => ({
          status: "expired",
        })),
      ]);

      return await checked(result, options.schema);
    } finally {
      hook.dispose();
    }
  }

  return {
    token: key,
    dispose,
    [Symbol.dispose]: dispose,
    // SAFETY: `wait` returns the payload for the plain overload and the
    // schema's output (or `invalid`) for the checked one.
    wait: wait as ApprovalHandle<P>["wait"],
  };
}

async function waitFor(
  token: string,
  options: AnyWaitOptions,
): Promise<AnyWaitResult> {
  const key = tokenOf(token);
  const until = epochOf(options.expiresAt);

  // A past `expiresAt` registers no hook.
  if (until <= Date.now()) {
    return { status: "expired" };
  }

  // SAFETY: the handle's `wait` accepts both overloads' options.
  return (
    handleOf<unknown>(key).wait as (o: AnyWaitOptions) => Promise<AnyWaitResult>
  )(options);
}

/**
 * `create` and `wait` for approvals that pause a workflow run, safe to import
 * from a `"use workflow"` function. `wake` comes from
 * `better-supabase/workflow-sdk`.
 */
export const approvalWaiter: WorkflowApprovalWaiter = Object.freeze({
  create: <P = unknown>(token: string): ApprovalHandle<P> =>
    handleOf<P>(tokenOf(token)),
  // SAFETY: `waitFor` serves both overloads, as `handleOf` does.
  wait: waitFor as WorkflowApprovalWaiter["wait"],
});
