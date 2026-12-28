import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { LanguageModelUsage, ModelMessage } from "ai";

import type {
  AiRunStatus,
  AiStoredMessageStatus,
} from "../../blocks/ai-chat/ai-chat.ts";
import type { AiMessage } from "../../blocks/ai-chat/message.ts";
import type { AiUsage, GatewayOptions, UsageStep } from "../gateway.ts";
import type { ModelApproval, ModelSource } from "../model-messages.ts";

import { WORKFLOW_ATTRIBUTES } from "../../workflow-sdk/attributes.ts";
import { usageOf } from "../gateway.ts";
import { fromModelMessages } from "../model-messages.ts";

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
   * What the app's `context(request, turn)` returned (`durableChat`). It must
   * be JSON-serializable, because it travels through the workflow's event log,
   * and reaches the agent as `args.context`.
   */
  readonly context?: CONTEXT;
}

/** The hook payload that continues a turn once its approvals are decided. */
export interface DurableResume {
  /** The next segment's stream, claimed by the caller. */
  readonly streamId: string;
  /** The next segment's `ai_runs` row. */
  readonly runId: string;
}

/** The stop hook's payload. */
export interface DurableStop {
  readonly reason?: string;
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
   * Tells the turn about each step the agent finished, so a pass that throws
   * later still records their usage and saves their messages. An agent called
   * as `agent.stream(args)` passes it on; one that sets its own `onStepEnd`
   * calls this one from it.
   */
  readonly onStepEnd: (step: DurableTurnStep) => void;
}

/** One finished step of a pass, as far as the turn reads it. */
export interface DurableTurnStep extends UsageStep {
  readonly sources?:
    | readonly (ModelSource & { readonly type?: string })[]
    | undefined;
  readonly response?:
    | {
        readonly modelId?: unknown;
        /** The messages the step added to the conversation. */
        readonly messages?: readonly ModelMessage[] | undefined;
      }
    | undefined;
}

/** The part of a `WorkflowAgent.stream` result the turn reads. */
export interface DurableTurnAgentResult {
  readonly messages: ModelMessage[];
  readonly steps: readonly DurableTurnStep[];
  readonly totalUsage?: Partial<LanguageModelUsage>;
  /**
   * The error of a pass that ended in one (`streamText` and the Workflow SDK's
   * agent return it instead of throwing). The turn then ends `failed` and the
   * run keeps the message.
   */
  readonly error?: unknown;
}

/** An approval the agent asked for, to record in `ai_tool_approvals`. */
export interface DurableApprovalRequest {
  readonly approvalId: string;
  readonly toolCallId: string;
  readonly toolName: string;
  readonly input: unknown;
  readonly signature?: string;
}

/** A decided approval, read back from the database. */
export interface DurableDecision {
  readonly approvalId: string;
  readonly approved: boolean;
  readonly reason?: string;
}

export interface DurableSaveInput {
  readonly chatId: string;
  readonly message: AiMessage;
  readonly parentId: string;
  readonly model: string;
  readonly runId: string;
  readonly status: AiStoredMessageStatus;
  /**
   * Where the segments' streams are, so the save step can add what only the UI
   * stream carries: `data-*` parts and message metadata.
   */
  readonly streams?: {
    readonly workflowRunId: string;
    readonly streamIds: readonly string[];
  };
  /**
   * The segment of a pass that threw. The message holds the steps that pass
   * finished; the save step adds the text and reasoning the segment's stream
   * carried after the last of them, which is what the user saw.
   */
  readonly partial?: { readonly streamId: string };
}

export interface DurableApprovalsInput {
  readonly chatId: string;
  readonly runId: string;
  readonly messageId: string;
  readonly requests: readonly DurableApprovalRequest[];
}

export interface DurableDecisionsInput {
  readonly chatId: string;
  readonly approvalIds: readonly string[];
}

export interface DurableExpireInput {
  readonly chatId: string;
  /** The approvals the turn waited on; the pending ones are denied. */
  readonly approvalIds: readonly string[];
  /** Why the wait ended: `expired` at the deadline, `stopped` by the user. */
  readonly reason: "expired" | "stopped";
}

export interface DurableReleaseInput {
  readonly chatId: string;
  readonly streamId: string;
  /** The segment's `ai_runs` row, which a cost backfill writes to. */
  readonly runId?: string;
  readonly organizationId?: string;
  readonly status: AiRunStatus;
  readonly usage?: AiUsage;
  readonly error?: string;
}

interface DurableStepTypes {
  readonly save: { readonly input: DurableSaveInput; readonly output: void };
  readonly approvals: {
    readonly input: DurableApprovalsInput;
    readonly output: void;
  };
  readonly decisions: {
    readonly input: DurableDecisionsInput;
    readonly output: DurableDecision[];
  };
  readonly expire: {
    readonly input: DurableExpireInput;
    readonly output: DurableDecision[];
  };
  readonly release: {
    readonly input: DurableReleaseInput;
    readonly output: void;
  };
}

export type DurableStepName = keyof DurableStepTypes;

export type DurableStepInput<K extends DurableStepName> =
  DurableStepTypes[K]["input"];

export type DurableStepOutput<K extends DurableStepName> =
  DurableStepTypes[K]["output"];

/** The database work of a turn (`durableSteps`), each run as a step. */
export type DurableStepCalls = {
  readonly [K in DurableStepName]: (
    input: DurableStepInput<K>,
  ) => Promise<DurableStepOutput<K>>;
};

/**
 * The app's one `"use step"` function: `(name, input) =>
 * runDurableStep(serviceChats(), name, input)`.
 */
export type DurableStep = <K extends DurableStepName>(
  name: K,
  input: DurableStepInput<K>,
) => Promise<DurableStepOutput<K>>;

/**
 * A hook as `createHook` returns it: awaited once, or iterated for every
 * payload.
 */
export type DurableHook<T> = PromiseLike<T> & AsyncIterable<T>;

/** What `durableTurn` runs on; the workflow passes the Workflow SDK's functions. */
export interface DurableTurnDeps<CONTEXT = undefined> {
  /** `getWorkflowMetadata().workflowRunId`. */
  readonly runId: string;
  /** `createHook`. */
  readonly createHook: <T>(options: {
    readonly token: string;
  }) => DurableHook<T>;
  /** `getWritable`. */
  readonly getWritable: (options: {
    readonly namespace: string;
  }) => WritableStream<ModelCallStreamPart>;
  /**
   * `setAttributes` from `workflow`: records `bsb.phase` (`streaming` or
   * `waiting`) on the run, so the runs list shows a turn waiting on approvals.
   */
  readonly setAttributes?: (
    attributes: Record<string, string | undefined>,
  ) => Promise<void>;
  /** Runs the agent for one segment: `(args) => agent.stream(args)`. */
  readonly agent: (
    args: DurableTurnAgentOptions<CONTEXT>,
  ) => Promise<DurableTurnAgentResult>;
  readonly step: DurableStep;
  /** `sleep` from `workflow`: the timer that ends a wait on approvals. */
  readonly sleep: (durationMs: number) => Promise<unknown>;
  /**
   * How long the turn waits on approvals, in milliseconds. At the deadline it
   * denies what is still pending and ends `cancelled`. Defaults to seven days.
   */
  readonly approvalTimeoutMs?: number;
}

export interface DurableTurnResult {
  readonly status: AiRunStatus;
  readonly messageId: string;
  /** How many agent passes the turn took: one more for each wait on approvals. */
  readonly segments: number;
}

/** The token of the hook that stops a durable turn. */
export function durableStopToken(workflowRunId: string): string {
  return `ai-chat-stop:${workflowRunId}`;
}

/** The token of the hook that continues a turn after its approvals. */
export function durableTurnToken(workflowRunId: string): string {
  return `ai-chat-turn:${workflowRunId}`;
}

const STOPPED = Symbol("stopped");
const EXPIRED = Symbol("expired");
const APPROVAL_TIMEOUT_MS = 7 * 24 * 60 * 60 * 1000;

function messageOf(cause: unknown): string {
  return cause instanceof Error ? cause.message : String(cause);
}

/** The approval requests in `messages` that `known` doesn't hold yet. */
function newRequests(
  messages: readonly ModelMessage[],
  known: ReadonlyMap<string, ModelApproval>,
): DurableApprovalRequest[] {
  const calls = new Map<string, { toolName: string; input: unknown }>();
  const requests: DurableApprovalRequest[] = [];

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

function sourcesOf(steps: readonly DurableTurnStep[]): ModelSource[] {
  return steps.flatMap((step) => step.sources ?? []);
}

/**
 * One durable answer, inside a `"use workflow"` function. Each pass of the
 * agent writes one segment: a World stream namespace, claimed in `ai_runs`. The
 * answer is saved after each pass under `input.messageId`. When the agent asks
 * for approvals, they go to `ai_tool_approvals`, the segment is released and
 * the turn waits on its hook (`durableTurnToken`) until the decisions arrive or
 * `approvalTimeoutMs` passes; it reads them back from the database rather than
 * from the hook payload. The stop hook (`durableStopToken`) aborts a pass and
 * ends a wait. A wait that ends without its decisions denies what is still
 * pending, so nothing of the answer stays open. A pass that throws keeps the
 * steps it finished: their usage is recorded and their messages are saved.
 */
export async function durableTurn<CONTEXT = undefined>(
  input: DurableTurnInput<CONTEXT>,
  deps: DurableTurnDeps<CONTEXT>,
): Promise<DurableTurnResult> {
  const abort = new AbortController();

  const stopped = Promise.resolve(
    deps.createHook<DurableStop>({ token: durableStopToken(deps.runId) }),
  ).then((): typeof STOPPED => {
    abort.abort();

    return STOPPED;
  });

  const turnHook = deps.createHook<DurableResume>({
    token: durableTurnToken(deps.runId),
  });

  const resumes = turnHook[Symbol.asyncIterator]();

  const historyLength = input.messages.length;
  const approvals = new Map<string, ModelApproval>();
  const sources: ModelSource[] = [];
  const streamIds: string[] = [input.streamId];
  let conversation = input.messages;
  let segment: DurableResume = { streamId: input.streamId, runId: input.runId };
  let segments = 0;

  for (;;) {
    segments += 1;
    let status: AiRunStatus = "completed";
    let error: string | undefined;
    let usage: AiUsage | undefined;
    let requests: DurableApprovalRequest[] = [];
    let threw = false;
    const finished: DurableTurnStep[] = [];

    await deps.setAttributes?.({ [WORKFLOW_ATTRIBUTES.phase]: "streaming" });

    try {
      const result = await deps.agent({
        chatId: input.chatId,
        userId: input.userId,
        ...(input.organizationId === undefined
          ? {}
          : { organizationId: input.organizationId }),
        ...(input.context === undefined ? {} : { context: input.context }),
        runId: segment.runId,
        messages: conversation,
        writable: deps.getWritable({ namespace: segment.streamId }),
        abortSignal: abort.signal,
        model: input.model,
        providerOptions: input.providerOptions,
        onStepEnd: (step) => {
          finished.push(step);
        },
      });

      if ("error" in result && result.error !== undefined) {
        status = "failed";
        error = messageOf(result.error);
      }

      conversation = result.messages;
      sources.push(...sourcesOf(result.steps));
      requests = newRequests(conversation.slice(historyLength), approvals);
      usage = usageOf({ usage: result.totalUsage, steps: result.steps });
    } catch (cause) {
      status = "failed";
      error = messageOf(cause);
      threw = true;
      // The model was paid for the steps that ended, and the user saw them.
      conversation = [
        ...conversation,
        ...finished.flatMap((step) => step.response?.messages ?? []),
      ];
      sources.push(...sourcesOf(finished));
      usage = finished.length === 0 ? undefined : usageOf({ steps: finished });
    }

    if (abort.signal.aborted) {
      status = "cancelled";
    }

    if (status !== "completed") {
      requests = [];
    }

    for (const request of requests) {
      approvals.set(request.approvalId, {
        approvalId: request.approvalId,
        toolCallId: request.toolCallId,
        state: "requested",
      });
    }

    await deps.step("save", {
      chatId: input.chatId,
      message: fromModelMessages(
        input.messageId,
        conversation.slice(historyLength),
        { sources, approvals: [...approvals.values()] },
      ),
      parentId: input.parentId,
      model: input.model,
      runId: segment.runId,
      status:
        status === "completed"
          ? "complete"
          : status === "cancelled"
            ? "aborted"
            : "error",
      streams: { workflowRunId: deps.runId, streamIds: [...streamIds] },
      ...(threw ? { partial: { streamId: segment.streamId } } : {}),
    });

    if (requests.length > 0) {
      await deps.step("approvals", {
        chatId: input.chatId,
        runId: segment.runId,
        messageId: input.messageId,
        requests,
      });
    }

    await deps.step("release", {
      chatId: input.chatId,
      streamId: segment.streamId,
      runId: segment.runId,
      ...(input.organizationId === undefined
        ? {}
        : { organizationId: input.organizationId }),
      status,
      ...(usage === undefined ? {} : { usage }),
      ...(error === undefined ? {} : { error }),
    });

    if (requests.length === 0) {
      return { status, messageId: input.messageId, segments };
    }

    await deps.setAttributes?.({ [WORKFLOW_ATTRIBUTES.phase]: "waiting" });
    const waiting = requests.map((request) => request.approvalId);
    let decided: DurableDecision[] = [];
    let next: DurableResume | undefined;

    // A claimed segment that never runs still holds the chat's stream.
    const drop = async (claimed: DurableResume | undefined): Promise<void> => {
      if (claimed === undefined) {
        return;
      }

      await deps.step("release", {
        chatId: input.chatId,
        streamId: claimed.streamId,
        ...(input.organizationId === undefined
          ? {}
          : { organizationId: input.organizationId }),
        status: "cancelled",
      });
    };

    const settle = (decisions: readonly DurableDecision[]): void => {
      for (const decision of decisions) {
        const known = approvals.get(decision.approvalId);

        if (known !== undefined) {
          approvals.set(decision.approvalId, {
            ...known,
            state: decision.approved ? "approved" : "denied",
            ...(decision.reason === undefined
              ? {}
              : { reason: decision.reason }),
          });
        }
      }
    };

    const expired = deps
      .sleep(deps.approvalTimeoutMs ?? APPROVAL_TIMEOUT_MS)
      .then((): typeof EXPIRED => EXPIRED);

    while (decided.length < waiting.length) {
      const signal = await Promise.race([resumes.next(), stopped, expired]);

      if (signal === STOPPED || signal === EXPIRED || signal.done === true) {
        await drop(next);

        // Nothing continues this answer: deny what is still pending, so no
        // approval of it stays open in the database or in the message.
        settle(
          await deps.step("expire", {
            chatId: input.chatId,
            approvalIds: waiting,
            reason: signal === EXPIRED ? "expired" : "stopped",
          }),
        );
        await deps.step("save", {
          chatId: input.chatId,
          message: fromModelMessages(
            input.messageId,
            conversation.slice(historyLength),
            { sources, approvals: [...approvals.values()] },
          ),
          parentId: input.parentId,
          model: input.model,
          runId: segment.runId,
          status: "aborted",
          streams: { workflowRunId: deps.runId, streamIds: [...streamIds] },
        });

        return { status: "cancelled", messageId: input.messageId, segments };
      }

      // The route and the event handler may both deliver the segment the
      // database claimed once.
      if (streamIds.includes(signal.value.streamId)) {
        continue;
      }

      await drop(next);
      next = signal.value;
      decided = await deps.step("decisions", {
        chatId: input.chatId,
        approvalIds: waiting,
      });
    }

    if (next === undefined) {
      return { status: "failed", messageId: input.messageId, segments };
    }

    settle(decided);

    conversation = [
      ...conversation,
      {
        role: "tool",
        content: decided.map((decision) => ({
          type: "tool-approval-response" as const,
          approvalId: decision.approvalId,
          approved: decision.approved,
          ...(decision.reason === undefined ? {} : { reason: decision.reason }),
        })),
      },
    ];
    segment = next;
    streamIds.push(next.streamId);
  }
}
