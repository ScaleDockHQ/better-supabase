/**
 * The storage contract of a durable turn. A turn is one answer of an agent on
 * one thread: it claims the thread, saves the answer while it streams, records
 * tool approvals, waits for their decisions and releases the thread.
 *
 * The turn blocks in `better-supabase/ai-sdk/workflow` (`claimTurn`,
 * `persistStep`, `awaitApprovals`, `settleTurn`) call a store only through this
 * interface. The AI chat block implements it (`aiChatTurnStore`); an inbox or
 * any other thread table can implement it too.
 *
 * This module imports nothing, so a store outside the AI SDK entry can type
 * itself against it and a workflow file can import it.
 */

import type { TurnTimingHook, TurnTimingPhase } from "./turn-timing.ts";

import { emitTurnTiming, roundTimingMs } from "./turn-timing.ts";

/** How a saved answer ended. */
export type TurnMessageStatus = "complete" | "aborted" | "error";

/** How a released turn ended. */
export type TurnRunStatus = "completed" | "cancelled" | "failed";

/** The token counts and cost of a turn, as the store records them. */
export interface TurnUsage {
  readonly inputTokens: number;
  readonly outputTokens: number;
  readonly cacheReadTokens: number;
  readonly cacheWriteTokens: number;
  readonly reasoningTokens: number;
  readonly totalTokens: number;
  readonly provider: string | undefined;
  readonly responseModel: string | undefined;
  readonly finishReason: string | undefined;
  readonly generationId: string | undefined;
  /** The gateway's generation id of every step, in order. */
  readonly generationIds: readonly string[];
  /** Millionths of a US dollar; `undefined` while a step's cost is unknown. */
  readonly costMicroUsd: number | undefined;
}

export interface TurnClaimInput {
  readonly threadId: string;
  /** The turn's stream. A second claim of the same stream returns the first. */
  readonly streamId: string;
  readonly model?: string;
  /** The id the answer is saved under. */
  readonly messageId?: string;
  /** The engine that runs the turn, such as `workflow`. */
  readonly engine?: string;
  /**
   * The engine's own run id, such as a Workflow SDK run. The store keeps it on
   * the run so a stop or a takeover can reach the engine.
   */
  readonly externalRunId?: string;
}

/** The turn a claim took over from, when that turn had not ended. */
export interface TurnDisplaced {
  readonly runId: string;
  readonly streamId: string;
  readonly engine?: string;
  readonly externalRunId?: string;
}

export interface TurnClaim {
  /**
   * `false` when another live turn holds the thread. The caller then stops
   * without writing: it does not own the thread.
   */
  readonly claimed: boolean;
  /** The stream that holds the thread after the call. */
  readonly streamId: string;
  /** The store's id of the run that holds the thread. */
  readonly runId?: string;
  readonly displaced?: TurnDisplaced;
  /**
   * `true` when a stop was asked for before this claim. The turn then ends
   * without a pass and releases the thread as `cancelled`.
   */
  readonly stopRequested?: boolean;
}

/** A custom `data-*` UI part collected from a turn's stream. */
export interface TurnStreamDataPart {
  readonly type: "data";
  readonly name: string;
  readonly id?: string;
  readonly data: unknown;
}

/** An unfinished text or reasoning part collected from an interrupted stream. */
export interface TurnStreamTextPart {
  readonly type: "text" | "reasoning";
  readonly text: string;
}

/**
 * Stream-only parts collected from UI chunks (`data-*`, `message-metadata`, and
 * unfinished text/reasoning from a failed pass). Passing `extras` to `save`
 * lets the store merge them without rereading earlier streams from index 0.
 */
export interface TurnStreamExtras {
  readonly data: readonly TurnStreamDataPart[];
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly unfinished: readonly TurnStreamTextPart[];
}

/** Where the engine keeps the UI chunks of a turn, for what only they carry. */
export interface TurnStreams {
  /** The engine run that wrote the streams. */
  readonly workflowRunId: string;
  /** The stream namespaces of the turn's passes, in order. */
  readonly streamIds: readonly string[];
  /**
   * Optional per-namespace starting stream indices. When set for a namespace,
   * the store reads from that index instead of rereading from index 0.
   */
  readonly cursors?: Readonly<Record<string, number>>;
}

export interface TurnSaveInput<MESSAGE = unknown> {
  readonly threadId: string;
  /**
   * The answer so far. Its id is the idempotency key: a second save under the
   * same id replaces the first.
   */
  readonly message: MESSAGE;
  readonly parentId: string | null;
  readonly status: TurnMessageStatus;
  readonly model?: string;
  /** The store's run id from the claim. */
  readonly runId?: string;
  readonly streams?: TurnStreams;
  /**
   * Pre-collected stream extras (`data-*`, `message-metadata`, unfinished
   * text/reasoning). When passed without `streams`, the store merges them
   * directly without opening any World stream; when passed with `streams` and
   * `cursors`, it seeds the accumulator before reading only new chunks.
   */
  readonly extras?: TurnStreamExtras;
  /**
   * Pre-collected stream parts (`ModelCallStreamPart[]`) for the current pass.
   * When passed, the store extracts extras from these parts in memory instead
   * of reading World streams from index 0.
   */
  readonly parts?: readonly unknown[];
  /**
   * The stream of a pass that did not finish. The store may read the text of
   * its open step from there.
   */
  readonly partial?: { readonly streamId: string };
}

/** A tool call that waits for a person. */
export interface TurnApprovalRequest {
  readonly approvalId: string;
  readonly toolCallId: string;
  readonly toolName: string;
  readonly input: unknown;
  /** The signature the engine verifies when the decision comes back. */
  readonly signature?: string;
}

export interface TurnApprovalsInput {
  readonly threadId: string;
  readonly requests: readonly TurnApprovalRequest[];
  /** The message that holds the tool calls. */
  readonly messageId: string;
  readonly runId?: string;
}

export interface TurnDecisionsInput {
  readonly threadId: string;
  readonly approvalIds: readonly string[];
}

export interface TurnExpireInput extends TurnDecisionsInput {
  /** Why the pending approvals are denied, such as `expired` or `stopped`. */
  readonly reason: string;
}

export interface TurnDecision {
  readonly approvalId: string;
  readonly approved: boolean;
  readonly reason?: string;
}

export interface TurnReleaseInput {
  readonly threadId: string;
  readonly streamId: string;
  readonly status: TurnRunStatus;
  readonly usage?: TurnUsage;
  /** A short failure text for a `failed` turn. */
  readonly error?: string;
  readonly runId?: string;
  readonly organizationId?: string;
}

/**
 * What a durable turn needs from storage. Every method is idempotent, because a
 * workflow step that fails half way runs again with the same input. A method
 * throws when it fails; it never returns a partial result.
 */
export interface TurnStore<MESSAGE = unknown> {
  readonly apiVersion: 1;
  /**
   * Claims the thread for a stream, or answers who holds it. A repeated claim
   * of the stream that already holds the thread succeeds and records the
   * `externalRunId` when the first claim had none.
   */
  claim(input: TurnClaimInput): Promise<TurnClaim>;
  /** Saves the answer under its message id. */
  save(input: TurnSaveInput<MESSAGE>): Promise<void>;
  /** Records the approvals a pass asked for. A known approval id is kept. */
  requestApprovals(input: TurnApprovalsInput): Promise<void>;
  /** The decisions made so far. A pending approval is left out. */
  decisions(input: TurnDecisionsInput): Promise<TurnDecision[]>;
  /**
   * Denies the approvals that are still pending and returns every decision. One
   * that was decided in the meantime keeps its decision.
   */
  expireApprovals(input: TurnExpireInput): Promise<TurnDecision[]>;
  /** Ends the claim and records how the turn ended and what it used. */
  release(input: TurnReleaseInput): Promise<void>;
}

/** The store calls a turn makes, by step name. */
export interface TurnStepCalls<MESSAGE = unknown> {
  claim(input: TurnClaimInput): Promise<TurnClaim>;
  save(input: TurnSaveInput<MESSAGE>): Promise<void>;
  approvals(input: TurnApprovalsInput): Promise<void>;
  decisions(input: TurnDecisionsInput): Promise<TurnDecision[]>;
  expire(input: TurnExpireInput): Promise<TurnDecision[]>;
  release(input: TurnReleaseInput): Promise<void>;
}

export type TurnStepName = keyof TurnStepCalls;

export type TurnStepInput<
  K extends TurnStepName,
  MESSAGE = unknown,
> = Parameters<TurnStepCalls<MESSAGE>[K]>[0];

export type TurnStepOutput<K extends TurnStepName> = Awaited<
  ReturnType<TurnStepCalls[K]>
>;

/**
 * Runs one store call as a recorded step. In a workflow this is the app's one
 * `"use step"` function, which calls `runTurnStep` with its store.
 */
export type TurnStep<MESSAGE = unknown> = <K extends TurnStepName>(
  name: K,
  input: TurnStepInput<K, MESSAGE>,
) => Promise<TurnStepOutput<K>>;

/** The calls of `store` under the step names the turn blocks use. */
export function turnStepCalls<MESSAGE>(
  store: TurnStore<MESSAGE>,
): TurnStepCalls<MESSAGE> {
  return {
    claim: (input) => store.claim(input),
    save: (input) => store.save(input),
    approvals: (input) => store.requestApprovals(input),
    decisions: (input) => store.decisions(input),
    expire: (input) => store.expireApprovals(input),
    release: (input) => store.release(input),
  };
}

/** Options for `runTurnStep`, such as timing observation. */
export interface RunTurnStepOptions {
  readonly onTurnTiming?: TurnTimingHook;
}

const TIMED_STEPS: Readonly<Partial<Record<TurnStepName, TurnTimingPhase>>> = {
  claim: "claim",
  save: "save",
  release: "release",
};

/**
 * Runs the store call a turn block asked for. Call it from the one `"use step"`
 * function of the workflow, so the engine records and retries it.
 */
export async function runTurnStep<K extends TurnStepName, MESSAGE = unknown>(
  store: TurnStore<MESSAGE>,
  name: K,
  input: TurnStepInput<K, MESSAGE>,
  options?: RunTurnStepOptions,
): Promise<TurnStepOutput<K>> {
  const calls: TurnStepCalls<MESSAGE> = turnStepCalls(store);

  // SAFETY: `name` picks the call whose parameter and result `K` names; the
  // indexed access loses that link, so it is restated here.
  const call = calls[name] as (
    input: TurnStepInput<K, MESSAGE>,
  ) => Promise<TurnStepOutput<K>>;

  const phase = TIMED_STEPS[name];

  if (phase === undefined || options?.onTurnTiming === undefined) {
    return call(input);
  }

  const startedAt = performance.now();
  let ok = true;

  try {
    return await call(input);
  } catch (error) {
    ok = false;
    throw error;
  } finally {
    const streamId = "streamId" in input ? input.streamId : undefined;
    const runId = "runId" in input ? input.runId : undefined;
    const engine = "engine" in input ? input.engine : undefined;

    emitTurnTiming(options.onTurnTiming, {
      phase,
      durationMs: roundTimingMs(performance.now() - startedAt),
      ok,
      chatId: input.threadId,
      ...(streamId === undefined ? {} : { streamId }),
      ...(runId === undefined ? {} : { runId }),
      ...(engine === undefined ? {} : { engine }),
    });
  }
}
