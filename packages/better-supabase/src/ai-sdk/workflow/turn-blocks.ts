/**
 * The blocks a durable turn is built from. Each one does one thing a workflow
 * needs around an agent pass, and `durableTurn` is one composition of them. An
 * app with its own turn shape (a specialist run, a workflow node) composes the
 * same blocks instead of writing the ownership check, the stop race and the
 * partial save again.
 *
 * This module runs inside a `"use workflow"` function: it imports types, the
 * usage reader and nothing from Node or the Workflow SDK. The workflow passes
 * the SDK's functions in through `TurnRuntime`.
 */
import type { LanguageModelUsage, ModelMessage } from "ai";

import type {
  TurnApprovalRequest,
  TurnClaim,
  TurnClaimInput,
  TurnDecision,
  TurnMessageStatus,
  TurnRunStatus,
  TurnStep,
  TurnStreamExtras,
  TurnStreams,
} from "../turn-store.ts";
import type { AiUsage, UsageStep } from "../usage.ts";

import { usageOf } from "../usage.ts";

/**
 * A hook as `createHook` returns it: awaited once, or iterated for every
 * payload. `getConflict` answers the run that already holds the token.
 */
export interface TurnHook<T> extends PromiseLike<T>, AsyncIterable<T> {
  getConflict?(): Promise<{ readonly runId: string } | null>;
}

/** What the blocks run on: the Workflow SDK's functions and the store step. */
export interface TurnRuntime<MESSAGE = unknown> {
  /** `getWorkflowMetadata().workflowRunId`. */
  readonly runId: string;
  /** `createHook` from `workflow`. */
  readonly createHook: <T>(options: { readonly token: string }) => TurnHook<T>;
  /** `sleep` from `workflow`, in milliseconds. */
  readonly sleep: (durationMs: number) => Promise<unknown>;
  /** The workflow's one `"use step"` function, which calls `runTurnStep`. */
  readonly step: TurnStep<MESSAGE>;
  /** `setAttributes` from `workflow`, for the run's phase. */
  readonly setAttributes?: (
    attributes: Record<string, string | undefined>,
  ) => Promise<void>;
}

/** The stop hook's payload. */
export interface TurnStop {
  readonly reason?: string;
}

/** The outcome of racing work against a stop. */
export type StopRace<T> =
  | { readonly stopped: false; readonly value: T }
  | { readonly stopped: true; readonly reason: string | undefined };

/** A stop request as the blocks read it. */
export interface StopSignal {
  /** Aborted when the stop arrives. Pass it to the agent and to fetches. */
  readonly signal: AbortSignal;
  /** Resolves with the stop's payload. It never rejects. */
  readonly stopped: Promise<TurnStop>;
  /**
   * The value of `work`, or the stop when it arrives first. The work keeps
   * running after a stop; pass it `signal` so it ends.
   */
  race<T>(work: PromiseLike<T>): Promise<StopRace<T>>;
}

function abortReason(signal: AbortSignal): TurnStop {
  return typeof signal.reason === "string" ? { reason: signal.reason } : {};
}

/**
 * Turns a stop hook into an abort signal and a race. Waiting on the same hook
 * from several places is the race the blocks share: a pass and a wait on
 * approvals both end on one stop. A caller that already has an abort signal,
 * such as a chat thread's outside a workflow, passes that instead: the blocks
 * then read its abort as the stop.
 */
export function stopSignal(
  source: PromiseLike<TurnStop | undefined> | AbortSignal,
): StopSignal {
  let signal: AbortSignal;
  let stopped: Promise<TurnStop>;

  if ("aborted" in source) {
    signal = source;
    stopped = new Promise<TurnStop>((resolve) => {
      const settle = (): void => {
        resolve(abortReason(source));
      };

      if (source.aborted) {
        settle();
      } else {
        source.addEventListener("abort", settle, { once: true });
      }
    });
  } else {
    const abort = new AbortController();

    signal = abort.signal;
    stopped = Promise.resolve(source).then(
      (payload): TurnStop => {
        abort.abort();

        return payload ?? {};
      },
      // A hook that fails can't stop the turn, so it never settles.
      () => new Promise<TurnStop>(() => {}),
    );
  }

  return {
    signal,
    stopped,
    race: <T>(work: PromiseLike<T>): Promise<StopRace<T>> => {
      const worked = Promise.resolve(work);

      // The loser of the race still settles; its failure is the winner's
      // concern, not an unhandled rejection.
      worked.catch(() => {});

      return Promise.race([
        worked.then((value): StopRace<T> => ({ stopped: false, value })),
        stopped.then(({ reason }): StopRace<T> => ({ stopped: true, reason })),
      ]);
    },
  };
}

export type StartedTurn =
  | { readonly started: true; readonly stop: StopSignal }
  | {
      readonly started: false;
      /** The run that already holds the token. */
      readonly runId: string;
    };

/**
 * Registers the turn's start hook under `token` and returns its stop signal. A
 * token can belong to one run at a time, so a token made from the thread id
 * allows one run per thread: a second run gets `started: false` with the first
 * run's id and returns without doing anything. Resuming the hook stops the
 * turn.
 */
export async function startTurn(
  runtime: Pick<TurnRuntime, "createHook">,
  options: { readonly token: string },
): Promise<StartedTurn> {
  const hook = runtime.createHook<TurnStop>({ token: options.token });
  const conflict = (await hook.getConflict?.()) ?? null;

  return conflict === null
    ? { started: true, stop: stopSignal(hook) }
    : { started: false, runId: conflict.runId };
}

/** Input for `claimTurn`. */
export interface ClaimTurnInput extends Omit<TurnClaimInput, "externalRunId"> {
  /** Existing run id when `alreadyClaimed` is `true`. */
  readonly runId?: string;
  /**
   * When `true`, skips the `claim` step because the route already claimed the
   * stream and owns the run id.
   */
  readonly alreadyClaimed?: boolean;
}

/**
 * Claims the thread for this run from inside the workflow. The claim is keyed
 * by the stream, so the route's own claim of the same stream and a replay of
 * this step both answer the same run, and the store records the workflow run on
 * it. When `alreadyClaimed` is `true`, returns the existing claim without a
 * second store round trip. `claimed: false` means another turn holds the
 * thread: return without writing.
 */
export function claimTurn(
  runtime: Pick<TurnRuntime, "runId" | "step">,
  input: ClaimTurnInput,
): Promise<TurnClaim> {
  if (input.alreadyClaimed === true) {
    return Promise.resolve({
      claimed: true,
      streamId: input.streamId,
      ...(input.runId === undefined ? {} : { runId: input.runId }),
    });
  }

  const { alreadyClaimed: _alreadyClaimed, runId: _runId, ...claim } = input;

  return runtime.step("claim", {
    engine: "workflow",
    ...claim,
    externalRunId: runtime.runId,
  });
}

/** One finished step of a pass, as far as the blocks read it. */
export interface TurnPassStep extends UsageStep {
  readonly sources?: readonly unknown[] | undefined;
  readonly response?:
    | {
        readonly modelId?: unknown;
        /** The messages the step added to the conversation. */
        readonly messages?: readonly ModelMessage[] | undefined;
      }
    | undefined;
}

/** The part of an agent's stream result a pass reads. */
export interface TurnPassResult<STEP extends TurnPassStep = TurnPassStep> {
  /** The conversation after the pass. */
  readonly messages: ModelMessage[];
  readonly steps: readonly STEP[];
  readonly totalUsage?: Partial<LanguageModelUsage>;
  /**
   * The error of a pass that ended in one (`streamText` and the Workflow SDK's
   * agent return it instead of throwing).
   */
  readonly error?: unknown;
}

export interface StreamTurnOptions<STEP extends TurnPassStep = TurnPassStep> {
  /** The conversation before the pass. */
  readonly messages: readonly ModelMessage[];
  /**
   * Runs the agent once. Pass `abortSignal` and `onStepEnd` on to
   * `agent.stream`; an agent with its own `onStepEnd` calls this one from it.
   */
  readonly run: (pass: {
    readonly abortSignal: AbortSignal;
    readonly onStepEnd: (step: STEP) => Promise<void>;
  }) => Promise<TurnPassResult<STEP>>;
  readonly stop?: StopSignal;
  /**
   * Called after each finished step with every step so far, such as
   * `persistStep`. A failure here fails the pass.
   */
  readonly onStep?: (steps: readonly STEP[]) => void | Promise<void>;
}

/** What one agent pass came to. */
export interface StreamedTurn<STEP extends TurnPassStep = TurnPassStep> {
  readonly status: TurnRunStatus;
  /** The failure text of a `failed` pass. */
  readonly error: string | undefined;
  /** `true` when the pass threw, so its last step may be unfinished. */
  readonly threw: boolean;
  /** The conversation after the pass, with the steps a failed pass finished. */
  readonly messages: ModelMessage[];
  /** The steps the pass finished. */
  readonly steps: readonly STEP[];
  /** The usage of every finished step together, with the gateway's cost. */
  readonly usage: AiUsage | undefined;
}

function messageOf(cause: unknown): string {
  return cause instanceof Error ? cause.message : String(cause);
}

/**
 * Runs one agent pass and reports how it ended. A pass that throws, or that a
 * stop ends, keeps the steps it finished: the model was paid for them and the
 * user saw them, so their usage is counted and their messages are kept.
 */
export async function streamTurn<STEP extends TurnPassStep = TurnPassStep>(
  options: StreamTurnOptions<STEP>,
): Promise<StreamedTurn<STEP>> {
  const finished: STEP[] = [];
  const abortSignal = options.stop?.signal ?? new AbortController().signal;

  const partial = (
    status: TurnRunStatus,
    error: string | undefined,
    threw: boolean,
  ): StreamedTurn<STEP> => ({
    status,
    error,
    threw,
    messages: [
      ...options.messages,
      ...finished.flatMap((step) => step.response?.messages ?? []),
    ],
    steps: [...finished],
    usage: finished.length === 0 ? undefined : usageOf({ steps: finished }),
  });

  const pass = options.run({
    abortSignal,
    onStepEnd: async (step) => {
      finished.push(step);
      await options.onStep?.([...finished]);
    },
  });

  let result: TurnPassResult<STEP>;

  try {
    if (options.stop === undefined) {
      result = await pass;
    } else {
      const raced = await options.stop.race(pass);

      if (raced.stopped) {
        return partial("cancelled", undefined, true);
      }

      result = raced.value;
    }
  } catch (cause) {
    return abortSignal.aborted
      ? partial("cancelled", undefined, true)
      : partial("failed", messageOf(cause), true);
  }

  const failed = "error" in result && result.error !== undefined;

  return {
    status: abortSignal.aborted ? "cancelled" : failed ? "failed" : "completed",
    error: failed ? messageOf(result.error) : undefined,
    threw: false,
    messages: result.messages,
    steps: result.steps,
    usage: usageOf({ usage: result.totalUsage, steps: result.steps }),
  };
}

const MESSAGE_STATUS: Readonly<Record<TurnRunStatus, TurnMessageStatus>> = {
  completed: "complete",
  cancelled: "aborted",
  failed: "error",
};

/** The message status a run status is saved under. */
export function messageStatusOf(status: TurnRunStatus): TurnMessageStatus {
  return MESSAGE_STATUS[status];
}

export interface PersistStepInput<MESSAGE> {
  readonly threadId: string;
  /** The answer so far, under the id the final save uses. */
  readonly message: MESSAGE;
  readonly parentId: string | null;
  readonly model?: string;
  readonly runId?: string;
}

/**
 * Saves the answer so far after a step, so a run that dies keeps what the user
 * saw. The snapshot is saved as `aborted`: that is what it is when nothing
 * replaces it, and `settleTurn` saves the final status under the same message
 * id.
 */
export function persistStep<MESSAGE>(
  runtime: Pick<TurnRuntime<MESSAGE>, "step">,
  input: PersistStepInput<MESSAGE>,
): Promise<void> {
  return runtime.step("save", { ...input, status: "aborted" });
}

export interface SettleTurnInput<MESSAGE> {
  readonly threadId: string;
  readonly streamId: string;
  readonly message: MESSAGE;
  readonly parentId: string | null;
  readonly status: TurnRunStatus;
  readonly model?: string;
  /** The store's run id from the claim. */
  readonly runId?: string;
  readonly organizationId?: string;
  readonly usage?: AiUsage;
  readonly error?: string;
  /** The approvals the pass asked for. They are recorded before the release. */
  readonly requests?: readonly TurnApprovalRequest[];
  /** The id the approvals name as their message. */
  readonly messageId?: string;
  readonly streams?: TurnStreams;
  /** Pre-collected stream extras so `save` can skip rereading earlier streams. */
  readonly extras?: TurnStreamExtras;
  /** Pre-collected stream parts so `save` can compute extras in memory. */
  readonly parts?: readonly unknown[];
  /** The stream of a pass that threw, for the text of its open step. */
  readonly partial?: { readonly streamId: string };
}

/**
 * Ends a pass in the store: saves the answer, records the approvals it asked
 * for and releases the thread with the usage. The order matters: a decision can
 * arrive as soon as the approvals exist, and the release lets the next pass
 * claim the thread.
 */
export async function settleTurn<MESSAGE>(
  runtime: Pick<TurnRuntime<MESSAGE>, "step">,
  input: SettleTurnInput<MESSAGE>,
): Promise<void> {
  const { threadId, runId, organizationId, usage, error } = input;
  const requests = input.requests ?? [];

  await runtime.step("save", {
    threadId,
    message: input.message,
    parentId: input.parentId,
    status: messageStatusOf(input.status),
    ...(input.model === undefined ? {} : { model: input.model }),
    ...(runId === undefined ? {} : { runId }),
    ...(input.streams === undefined ? {} : { streams: input.streams }),
    ...(input.extras === undefined ? {} : { extras: input.extras }),
    ...(input.parts === undefined ? {} : { parts: input.parts }),
    ...(input.partial === undefined ? {} : { partial: input.partial }),
  });

  if (requests.length > 0 && input.messageId !== undefined) {
    await runtime.step("approvals", {
      threadId,
      requests,
      messageId: input.messageId,
      ...(runId === undefined ? {} : { runId }),
    });
  }

  await runtime.step("release", {
    threadId,
    streamId: input.streamId,
    status: input.status,
    ...(runId === undefined ? {} : { runId }),
    ...(organizationId === undefined ? {} : { organizationId }),
    ...(usage === undefined ? {} : { usage }),
    ...(error === undefined ? {} : { error }),
  });
}

/** The hook payload that continues a turn once its approvals are decided. */
export interface TurnResume {
  /** The next pass's stream, claimed by the caller. */
  readonly streamId: string;
  /** The next pass's run in the store. */
  readonly runId: string;
}

export interface AwaitApprovalsOptions {
  readonly threadId: string;
  /** The approvals to wait for. */
  readonly approvalIds: readonly string[];
  /** The iterator of the hook that delivers the next pass's claim. */
  readonly resumes: AsyncIterator<TurnResume>;
  readonly stop?: StopSignal;
  /** Milliseconds to wait. Defaults to seven days. */
  readonly timeoutMs?: number;
  /** Whether a delivered claim was handled before, so it is skipped. */
  readonly seen?: (resume: TurnResume) => boolean;
  /** Releases a claim that will never run, so it stops holding the thread. */
  readonly drop?: (resume: TurnResume) => Promise<void>;
}

export type AwaitedApprovals =
  | {
      readonly outcome: "decided";
      readonly decisions: readonly TurnDecision[];
      /** The claim of the pass that continues the turn. */
      readonly next: TurnResume;
    }
  | {
      /** `closed`: the resume hook ended without every decision. */
      readonly outcome: "stopped" | "expired" | "closed";
      /** Every decision after the pending ones were denied. */
      readonly decisions: readonly TurnDecision[];
    };

const APPROVAL_TIMEOUT_MS = 7 * 24 * 60 * 60 * 1000;
const STOPPED = Symbol("stopped");
const EXPIRED = Symbol("expired");

/**
 * Waits until every approval is decided, a stop arrives or the deadline passes.
 * The decisions are read from the store, not from the hook payload, so a forged
 * payload decides nothing. A wait that ends without its decisions denies what
 * is still pending, so no approval of the answer stays open.
 */
export async function awaitApprovals(
  runtime: Pick<TurnRuntime, "step" | "sleep">,
  options: AwaitApprovalsOptions,
): Promise<AwaitedApprovals> {
  const { threadId, approvalIds } = options;

  const stopped =
    options.stop === undefined
      ? new Promise<typeof STOPPED>(() => {})
      : options.stop.stopped.then((): typeof STOPPED => STOPPED);

  const expired = runtime
    .sleep(options.timeoutMs ?? APPROVAL_TIMEOUT_MS)
    .then((): typeof EXPIRED => EXPIRED);

  let decided: TurnDecision[] = [];
  let next: TurnResume | undefined;

  while (decided.length < approvalIds.length) {
    const signal = await Promise.race([
      options.resumes.next(),
      stopped,
      expired,
    ]);

    if (signal === STOPPED || signal === EXPIRED || signal.done === true) {
      if (next !== undefined) {
        await options.drop?.(next);
      }

      const reason =
        signal === EXPIRED
          ? "expired"
          : signal === STOPPED
            ? "stopped"
            : "closed";

      return {
        outcome: reason,
        decisions: await runtime.step("expire", {
          threadId,
          approvalIds,
          reason: reason === "closed" ? "stopped" : reason,
        }),
      };
    }

    // The route and an event handler may both deliver the claim the store
    // made once.
    if (options.seen?.(signal.value) === true) {
      continue;
    }

    if (next !== undefined) {
      await options.drop?.(next);
    }

    next = signal.value;
    decided = await runtime.step("decisions", { threadId, approvalIds });
  }

  if (next === undefined) {
    return { outcome: "closed", decisions: decided };
  }

  return { outcome: "decided", decisions: decided, next };
}

/** The `tool` message that carries decisions back to the agent. */
export function approvalResponses(
  decisions: readonly TurnDecision[],
): ModelMessage {
  return {
    role: "tool",
    content: decisions.map((decision) => ({
      type: "tool-approval-response" as const,
      approvalId: decision.approvalId,
      approved: decision.approved,
      ...(decision.reason === undefined ? {} : { reason: decision.reason }),
    })),
  };
}

/**
 * The approval requests in `messages` that `known` doesn't hold yet, each with
 * the tool call it is about.
 */
export function approvalRequests(
  messages: readonly ModelMessage[],
  known: { has(approvalId: string): boolean } = new Set<string>(),
): TurnApprovalRequest[] {
  const calls = new Map<string, { toolName: string; input: unknown }>();
  const requests: TurnApprovalRequest[] = [];

  for (const message of messages) {
    if (message.role !== "assistant" || typeof message.content === "string") {
      continue;
    }

    for (const part of message.content) {
      if (part.type === "tool-call") {
        calls.set(part.toolCallId, {
          toolName: part.toolName,
          input: part.input,
        });
      } else if (
        part.type === "tool-approval-request" &&
        !known.has(part.approvalId)
      ) {
        const call = calls.get(part.toolCallId);
        const { signature } = part;

        requests.push({
          approvalId: part.approvalId,
          toolCallId: part.toolCallId,
          toolName: call?.toolName ?? "",
          input: call?.input,
          ...(signature === undefined ? {} : { signature }),
        });
      }
    }
  }

  return requests;
}

/** Messages that arrived for a running turn. */
export interface TurnInbox<T> {
  /** What arrived since the last call, in order. The inbox is empty after. */
  take(): T[];
  /** How many payloads wait. */
  readonly size: number;
}

/**
 * Collects what is sent to a running turn under `token`, such as a follow-up
 * the user typed while the agent works. The workflow delivers a hook payload
 * when the run next suspends, which is at every model call and tool step, so
 * `take()` in `prepareStep` returns what arrived since the step before.
 */
export function turnInbox<T>(
  runtime: Pick<TurnRuntime, "createHook">,
  options: { readonly token: string },
): TurnInbox<T> {
  const waiting: T[] = [];
  const hook = runtime.createHook<T>({ token: options.token });

  const pump = async (): Promise<void> => {
    for await (const payload of hook) {
      waiting.push(payload);
    }
  };

  // A hook that fails delivers nothing more; the turn goes on without it.
  pump().catch(() => {});

  return {
    take: () => waiting.splice(0),
    get size() {
      return waiting.length;
    },
  };
}

/** A user message in the provider prompt a `WorkflowAgent` step gets. */
export interface SteeringMessage {
  readonly role: "user";
  readonly content: { readonly type: "text"; readonly text: string }[];
}

/**
 * A `prepareStep` that appends the texts waiting in `inbox` to the step's
 * messages as user messages, so the agent reads them before its next model
 * call. The appended messages carry forward to later steps. With an empty inbox
 * the step is left as it is.
 */
export function steerStep<MESSAGE>(
  inbox: TurnInbox<string>,
): (step: { readonly messages: readonly MESSAGE[] }) => {
  messages?: (MESSAGE | SteeringMessage)[];
} {
  return (step) => {
    const texts = inbox.take().filter((text) => text.trim() !== "");

    return texts.length === 0
      ? {}
      : {
          messages: [
            ...step.messages,
            ...texts.map((text): SteeringMessage => ({
              role: "user",
              content: [{ type: "text", text }],
            })),
          ],
        };
  };
}
