import type { Run } from "workflow/api";

import { getHookByToken, getRun, resumeHook } from "workflow/api";
import { HookNotFoundError } from "workflow/errors";

import type { RequestContext } from "../core/plugin.ts";
import type { StartForOptions, WorkflowFn } from "./workflow-sdk.ts";

import { startRunOutcome } from "./workflow-sdk.ts";

/**
 * The start hook token that ties a run to a thread: a chat thread, an inbox
 * conversation or any other id one run at a time should serve. The tenant is
 * part of the token, so one thread id in two tenants names two runs.
 */
export function threadRunToken(threadId: string, tenant?: string): string {
  if (threadId === "") {
    throw new TypeError("better-supabase: a thread run needs a thread id");
  }

  return `bsb:thread:${JSON.stringify([tenant ?? null, threadId])}`;
}

export interface StartForThreadOptions extends Omit<
  StartForOptions,
  "hook" | "idempotencyKey"
> {
  /** The thread the run serves. One run per thread and tenant runs at a time. */
  readonly threadId: string;
  /** Data stored with the thread's hook, returned by `getHookByToken`. */
  readonly metadata?: unknown;
}

/** What `startForThread` resolves to. */
export interface ThreadRunStart<TResult> {
  readonly run: Run<TResult>;
  /**
   * `false` when the thread already had a running run: `run` is that run, and
   * `workflow` was not started with these `args`.
   */
  readonly started: boolean;
}

/**
 * `startFor` with one run per thread: the run is admitted together with a start
 * hook on `threadRunToken(threadId, context.tenant)`, so two starts that race
 * admit one run and the other resolves to it with `started: false`. The token
 * is free again when the run ends. Hand the thread's next message to the
 * running run (a hook of its own) when `started` is `false`. Needs a World with
 * atomic start hooks: the Supabase, Postgres, Vercel and Local Worlds.
 */
export async function startForThread<TArgs extends unknown[], TResult>(
  context: RequestContext,
  workflow: WorkflowFn<TArgs, TResult>,
  args: TArgs,
  options: StartForThreadOptions,
): Promise<ThreadRunStart<TResult>> {
  const { threadId, metadata, ...rest } = options;

  const { run, created } = await startRunOutcome(
    context,
    workflow,
    args,
    {
      ...rest,
      hook: {
        token: threadRunToken(threadId, context.tenant),
        ...(metadata === undefined ? {} : { metadata }),
      },
    },
    {},
  );

  return { run, started: created };
}

export interface ThreadRunOptions {
  /** The tenant the thread belongs to, as `context.tenant` was at the start. */
  readonly tenant?: string;
}

/**
 * The running run of a thread that `startForThread` started, or `undefined`
 * when the thread has none. It reads the thread's start hook, which lives as
 * long as its run.
 */
export async function threadRun(
  threadId: string,
  options: ThreadRunOptions = {},
): Promise<Run<unknown> | undefined> {
  try {
    const hook = await getHookByToken(threadRunToken(threadId, options.tenant));

    return getRun(hook.runId);
  } catch (cause) {
    if (HookNotFoundError.is(cause)) {
      return undefined;
    }

    throw cause;
  }
}

export interface ResumeThreadHookOptions extends ThreadRunOptions {
  /**
   * The token of the hook to resume, from the run's id: the run creates that
   * hook itself, such as a stop hook or an inbox for the next message.
   */
  readonly token: (runId: string) => string;
}

/** What `resumeThreadHook` resolves to for a thread with a running run. */
export interface ThreadHookResume {
  readonly runId: string;
  /**
   * `false` when the run has no such hook: it has not created the hook yet, or
   * it ended in the meantime. The payload was not delivered.
   */
  readonly resumed: boolean;
}

/**
 * Resumes a hook of the thread's running run with `payload`, and resolves to
 * the run's id and whether the hook took the payload. Resolves to `undefined`
 * when the thread has no running run.
 */
export async function resumeThreadHook(
  threadId: string,
  payload: unknown,
  options: ResumeThreadHookOptions,
): Promise<ThreadHookResume | undefined> {
  const run = await threadRun(threadId, options);

  if (run === undefined) {
    return undefined;
  }

  try {
    await resumeHook(options.token(run.runId), payload);
  } catch (cause) {
    if (HookNotFoundError.is(cause)) {
      return { runId: run.runId, resumed: false };
    }

    throw cause;
  }

  return { runId: run.runId, resumed: true };
}
