import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { ModelMessage } from "ai";

import type { AiMessage } from "../../blocks/ai-chat/message.ts";
import type { GatewayOptions } from "../gateway-options.ts";
import type { ModelApproval, ModelSource } from "../model-messages.ts";
import type {
  TurnDecision,
  TurnRunStatus,
  TurnStep,
  TurnStore,
  TurnStreamExtras,
} from "../turn-store.ts";
import type {
  StopSignal,
  TurnInbox,
  TurnPassResult,
  TurnPassStep,
  TurnResume,
  TurnRuntime,
} from "./turn-blocks.ts";

import { WORKFLOW_ATTRIBUTES } from "../../workflow-sdk/attributes.ts";
import { fromModelMessages } from "../model-messages.ts";
import { runTurnStep } from "../turn-store.ts";
import {
  approvalRequests,
  approvalResponses,
  awaitApprovals,
  claimTurn,
  persistStep,
  settleTurn,
  startTurn,
  streamTurn,
  turnInbox,
} from "./turn-blocks.ts";

const EMPTY_EXTRAS: TurnStreamExtras = {
  data: [],
  metadata: {},
  unfinished: [],
};

/**
 * What `durableChat` starts the turn's workflow with. Every field is
 * serializable.
 */
export interface DurableTurnInput<CONTEXT = undefined> {
  readonly chatId: string;
  /** Missing for a chat outside a tenant. */
  readonly organizationId?: string;
  readonly userId: string;
  readonly model: string;
  /** The answer's id: every save of the turn updates this message. */
  readonly messageId: string;
  /** The stored user message the answer is saved under. */
  readonly parentId: string;
  /** The `ai_runs` row of the first segment, claimed before the start. */
  readonly runId: string;
  /**
   * The first segment's stream: the World stream namespace and the stream store
   * id.
   */
  readonly streamId: string;
  readonly messages: ModelMessage[];
  readonly providerOptions: { readonly gateway: GatewayOptions };
  /**
   * The tools every call of the chat shares, in the order they are sent, from
   * the route's `promptCache`. It reaches the agent as `args.pinnedTools`.
   */
  readonly toolOrder?: readonly string[];
  /**
   * When `true`, skips the initial `claimTurn` step because the route already
   * claimed the stream and owns `runId`.
   */
  readonly alreadyClaimed?: boolean;
  /**
   * What the app's `context(request, turn)` returned (`durableChat`). It must
   * be JSON-serializable, because it travels through the workflow's event log,
   * and reaches the agent as `args.context`.
   */
  readonly context?: CONTEXT;
}

/** One finished step of a pass, with the sources it cited. */
export interface DurableTurnStep extends TurnPassStep {
  readonly sources?:
    | readonly (ModelSource & { readonly type?: string })[]
    | undefined;
}

/** What the agent function gets for one segment. */
export interface DurableTurnAgentOptions<CONTEXT = undefined> {
  readonly chatId: string;
  readonly userId: string;
  /** Missing for a chat outside a tenant. */
  readonly organizationId?: string;
  /** The turn's `context`, as `durableChat` built it. */
  readonly context?: CONTEXT;
  /** The segment's `ai_runs` row, for progress in `ai_run_steps`. */
  readonly runId: string;
  readonly messages: ModelMessage[];
  /** The segment's World stream: pass it to `agent.stream({ writable })`. */
  readonly writable: WritableStream<ModelCallStreamPart>;
  readonly abortSignal: AbortSignal;
  readonly model: string;
  readonly providerOptions: { readonly gateway: GatewayOptions };
  /**
   * The pinned tool order of the chat's prompt cache, when one is set. Pass it
   * to the agent as `toolOrder`. It has its own name so `agent.stream(args)`
   * still type checks for an agent whose tool names are typed.
   */
  readonly pinnedTools?: readonly string[];
  /**
   * Tells the turn about each step the agent finished, so a pass that throws
   * later still records their usage and saves their messages. An agent called
   * as `agent.stream(args)` passes it on; one that sets its own `onStepEnd`
   * calls this one from it.
   */
  readonly onStepEnd: (step: DurableTurnStep) => Promise<void>;
  /**
   * What the user sent while the turn runs (`durableChat`'s `steer`). Pass
   * `steerStep(args.inbox)` as the agent's `prepareStep` to let the agent read
   * it before its next model call.
   */
  readonly inbox: TurnInbox<string>;
}

/** Input passed to `DurableTurnBaseDeps.collectExtras` after each segment. */
export interface DurableTurnExtrasInput {
  readonly workflowRunId: string;
  readonly streamId: string;
  readonly cursor: number;
  readonly previous: TurnStreamExtras;
  readonly partial: boolean;
}

/** Result returned by `DurableTurnBaseDeps.collectExtras`. */
export interface DurableTurnExtrasResult {
  readonly nextIndex: number;
  readonly extras: TurnStreamExtras;
}

/** Shared options for `durableTurn`, independent of how store calls run. */
export interface DurableTurnBaseDeps<
  CONTEXT = undefined,
  MESSAGE = AiMessage,
> extends Omit<TurnRuntime<MESSAGE>, "step"> {
  /** `getWritable`. */
  readonly getWritable: (options: {
    readonly namespace: string;
  }) => WritableStream<ModelCallStreamPart>;
  /** Runs the agent for one segment: `(args) => agent.stream(args)`. */
  readonly agent: (
    args: DurableTurnAgentOptions<CONTEXT>,
  ) => Promise<TurnPassResult<DurableTurnStep>>;
  /**
   * How long the turn waits on approvals, in milliseconds. At the deadline it
   * denies what is still pending and ends `cancelled`. Defaults to seven days.
   */
  readonly approvalTimeoutMs?: number;
  /**
   * Saves the answer so far after every step (`persistStep`), so a run that
   * dies keeps what the user saw. Each save is one more workflow step and one
   * database write. Default `false`: the answer is saved when a pass ends.
   */
  readonly persistSteps?: boolean;
  /**
   * When `true`, skips the initial `claimTurn` step because the route already
   * claimed the stream.
   */
  readonly alreadyClaimed?: boolean;
  /**
   * Reads only the new segment's stream from its cursor (for example via a
   * `"use step"` wrapper calling `collectStreamSnapshot`) and accumulates UI
   * extras across segments so `settleTurn` never rereads earlier streams from
   * index 0.
   */
  readonly collectExtras?: (
    input: DurableTurnExtrasInput,
  ) => Promise<DurableTurnExtrasResult>;
  /**
   * When `true`, omits `streams` from `save` calls (useful for custom stores
   * that persist stream parts directly or do not read World streams).
   */
  readonly skipStreamRead?: boolean;
  /** Converts canonical `AiMessage` to a custom store's `MESSAGE` type. */
  readonly formatMessage?: (message: AiMessage) => MESSAGE;
}

/**
 * What `durableTurn` runs on; the workflow passes the Workflow SDK's functions
 * plus either a recorded `step` function or a custom `TurnStore`.
 */
export type DurableTurnDeps<
  CONTEXT = undefined,
  MESSAGE = AiMessage,
> = DurableTurnBaseDeps<CONTEXT, MESSAGE> &
  (
    | { readonly step: TurnStep<MESSAGE>; readonly store?: undefined }
    | { readonly store: TurnStore<MESSAGE>; readonly step?: undefined }
  );

export interface DurableTurnResult {
  readonly status: TurnRunStatus;
  readonly messageId: string;
  /** How many agent passes the turn took: one more for each wait on approvals. */
  readonly segments: number;
  /**
   * `false` when another turn held the chat, or a stop was asked for, before
   * this run claimed it. The run then wrote nothing.
   */
  readonly owned: boolean;
}

/** The token of the hook that stops a durable turn. */
export function durableStopToken(workflowRunId: string): string {
  return `ai-chat-stop:${workflowRunId}`;
}

/** The token of the hook that continues a turn after its approvals. */
export function durableTurnToken(workflowRunId: string): string {
  return `ai-chat-turn:${workflowRunId}`;
}

/** The token of the hook that steers a running turn. */
export function durableSteerToken(workflowRunId: string): string {
  return `ai-chat-steer:${workflowRunId}`;
}

function settled(
  approvals: Map<string, ModelApproval>,
  decisions: readonly TurnDecision[],
): void {
  for (const decision of decisions) {
    const known = approvals.get(decision.approvalId);

    if (known !== undefined) {
      approvals.set(decision.approvalId, {
        ...known,
        state: decision.approved ? "approved" : "denied",
        ...(decision.reason === undefined ? {} : { reason: decision.reason }),
      });
    }
  }
}

function runtimeOf<CONTEXT, MESSAGE>(
  deps: DurableTurnDeps<CONTEXT, MESSAGE>,
): TurnRuntime<MESSAGE> {
  let step: TurnStep<MESSAGE>;

  if (deps.step === undefined) {
    const { store } = deps;

    step = (name, stepInput) => runTurnStep(store, name, stepInput);
  } else {
    ({ step } = deps);
  }

  return {
    runId: deps.runId,
    createHook: deps.createHook,
    sleep: deps.sleep,
    step,
    ...(deps.setAttributes === undefined
      ? {}
      : { setAttributes: deps.setAttributes }),
  };
}

/**
 * One durable answer, inside a `"use workflow"` function, composed from the
 * turn blocks. It claims the chat for the run (`claimTurn`, skipped when
 * `alreadyClaimed` is `true`), then repeats: run the agent for one segment
 * (`streamTurn`), save the answer, record the approvals it asked for and
 * release the segment (`settleTurn`), and wait for the decisions
 * (`awaitApprovals`). The stop hook (`durableStopToken`) aborts a pass and ends
 * a wait; the steer hook (`durableSteerToken`) fills `args.inbox`. A wait that
 * ends without its decisions denies what is still pending, and a pass that
 * throws keeps the steps it finished: their usage is recorded and their
 * messages are saved.
 */
export async function durableTurn<CONTEXT = undefined>(
  input: DurableTurnInput<CONTEXT>,
  deps: DurableTurnDeps<CONTEXT>,
): Promise<DurableTurnResult>;
export async function durableTurn<CONTEXT, MESSAGE>(
  input: DurableTurnInput<CONTEXT>,
  deps: DurableTurnDeps<CONTEXT, MESSAGE> & {
    readonly formatMessage: (message: AiMessage) => MESSAGE;
  },
): Promise<DurableTurnResult>;
export async function durableTurn<CONTEXT = undefined, MESSAGE = AiMessage>(
  input: DurableTurnInput<CONTEXT>,
  deps: DurableTurnDeps<CONTEXT, MESSAGE>,
): Promise<DurableTurnResult> {
  const { chatId: threadId, messageId, organizationId } = input;
  const tenant = organizationId === undefined ? {} : { organizationId };
  const runtime = runtimeOf(deps);

  const lost = (segments: number): DurableTurnResult => ({
    status: "cancelled",
    messageId,
    segments,
    owned: false,
  });

  const started = await startTurn(runtime, {
    token: durableStopToken(deps.runId),
  });

  if (!started.started) {
    return lost(0);
  }

  const stop: StopSignal = started.stop;

  const resumeHook = deps.createHook<TurnResume>({
    token: durableTurnToken(deps.runId),
  });

  const resumes = resumeHook[Symbol.asyncIterator]();

  const inbox = turnInbox<string>(runtime, {
    token: durableSteerToken(deps.runId),
  });

  const alreadyClaimed =
    input.alreadyClaimed === true || deps.alreadyClaimed === true;

  const claim = await claimTurn(runtime, {
    threadId,
    streamId: input.streamId,
    model: input.model,
    messageId,
    ...(alreadyClaimed ? { alreadyClaimed: true, runId: input.runId } : {}),
  });

  if (!claim.claimed) {
    return lost(0);
  }

  const historyLength = input.messages.length;
  const approvals = new Map<string, ModelApproval>();
  const sources: ModelSource[] = [];
  const streamIds: string[] = [input.streamId];
  const cursors = new Map<string, number>();
  let accumulatedExtras: TurnStreamExtras = EMPTY_EXTRAS;
  let conversation = input.messages;
  let segment: TurnResume = { streamId: input.streamId, runId: input.runId };
  let segments = 0;

  const answer = (messages: readonly ModelMessage[]): MESSAGE => {
    const canonical = fromModelMessages(
      messageId,
      messages.slice(historyLength),
      { sources, approvals: [...approvals.values()] },
    );

    if (deps.formatMessage !== undefined) {
      return deps.formatMessage(canonical);
    }

    const identity: (value: AiMessage) => AiMessage | MESSAGE = (value) =>
      value;

    // SAFETY: the public overloads require `formatMessage` whenever MESSAGE is not AiMessage, so omitting it guarantees MESSAGE is AiMessage.
    return identity(canonical) as MESSAGE;
  };

  const streams = () => ({
    workflowRunId: deps.runId,
    streamIds: [...streamIds],
  });

  const streamSaveSource = () => {
    if (deps.collectExtras === undefined) {
      return deps.skipStreamRead === true ? {} : { streams: streams() };
    }

    return { extras: accumulatedExtras };
  };

  if (claim.stopRequested === true) {
    await settleTurn(runtime, {
      threadId,
      streamId: segment.streamId,
      runId: segment.runId,
      ...tenant,
      message: answer(conversation),
      parentId: input.parentId,
      model: input.model,
      status: "cancelled",
    });

    return { status: "cancelled", messageId, segments, owned: true };
  }

  for (;;) {
    segments += 1;
    const before = conversation;
    const { runId, streamId } = segment;

    await deps.setAttributes?.({ [WORKFLOW_ATTRIBUTES.phase]: "streaming" });

    const pass = await streamTurn<DurableTurnStep>({
      messages: before,
      stop,
      run: ({ abortSignal, onStepEnd }) =>
        deps.agent({
          chatId: threadId,
          userId: input.userId,
          ...tenant,
          ...(input.context === undefined ? {} : { context: input.context }),
          runId,
          messages: before,
          writable: deps.getWritable({ namespace: streamId }),
          abortSignal,
          model: input.model,
          providerOptions: input.providerOptions,
          ...(input.toolOrder === undefined
            ? {}
            : { pinnedTools: input.toolOrder }),
          onStepEnd,
          inbox,
        }),
      ...(deps.persistSteps === true
        ? {
            onStep: (steps) =>
              persistStep(runtime, {
                threadId,
                message: answer([
                  ...before,
                  ...steps.flatMap((step) => step.response?.messages ?? []),
                ]),
                parentId: input.parentId,
                model: input.model,
                runId,
              }),
          }
        : {}),
    });

    conversation = pass.messages;
    sources.push(...pass.steps.flatMap((step) => step.sources ?? []));

    const requests =
      pass.status === "completed"
        ? approvalRequests(conversation.slice(historyLength), approvals)
        : [];

    for (const request of requests) {
      approvals.set(request.approvalId, {
        approvalId: request.approvalId,
        toolCallId: request.toolCallId,
        state: "requested",
      });
    }

    if (deps.collectExtras !== undefined) {
      const snapshot = await deps.collectExtras({
        workflowRunId: deps.runId,
        streamId,
        cursor: cursors.get(streamId) ?? 0,
        previous: accumulatedExtras,
        partial: pass.threw,
      });

      cursors.set(streamId, snapshot.nextIndex);
      accumulatedExtras = snapshot.extras;
    }

    await settleTurn(runtime, {
      threadId,
      streamId,
      runId,
      ...tenant,
      message: answer(conversation),
      parentId: input.parentId,
      model: input.model,
      status: pass.status,
      ...(pass.usage === undefined ? {} : { usage: pass.usage }),
      ...(pass.error === undefined ? {} : { error: pass.error }),
      requests,
      messageId,
      ...streamSaveSource(),
      ...(pass.threw && deps.collectExtras === undefined
        ? { partial: { streamId } }
        : {}),
    });

    if (requests.length === 0) {
      return { status: pass.status, messageId, segments, owned: true };
    }

    await deps.setAttributes?.({ [WORKFLOW_ATTRIBUTES.phase]: "waiting" });

    const waited = await awaitApprovals(runtime, {
      threadId,
      approvalIds: requests.map((request) => request.approvalId),
      resumes,
      stop,
      ...(deps.approvalTimeoutMs === undefined
        ? {}
        : { timeoutMs: deps.approvalTimeoutMs }),
      seen: (resume) => streamIds.includes(resume.streamId),
      // A claimed segment that never runs still holds the chat's stream.
      drop: (claimed) =>
        runtime.step("release", {
          threadId,
          streamId: claimed.streamId,
          runId: claimed.runId,
          ...tenant,
          status: "cancelled",
        }),
    });

    settled(approvals, waited.decisions);

    if (waited.outcome !== "decided") {
      // Nothing continues this answer, and its pending approvals are denied:
      // the saved message shows them as such.
      await runtime.step("save", {
        threadId,
        message: answer(conversation),
        parentId: input.parentId,
        model: input.model,
        runId,
        status: "aborted",
        ...streamSaveSource(),
      });

      return { status: "cancelled", messageId, segments, owned: true };
    }

    conversation = [...conversation, approvalResponses(waited.decisions)];
    segment = waited.next;
    streamIds.push(waited.next.streamId);
  }
}
