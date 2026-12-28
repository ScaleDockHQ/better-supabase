import type { UIMessage } from "ai";

import { JsonToSseTransformStream } from "ai";
import { getRun, resumeHook, start } from "workflow/api";
import { HookNotFoundError } from "workflow/errors";

import type {
  AiChat,
  AiChatRecord,
  AiDisplacedRun,
  AiTurnContinuation,
} from "../../blocks/ai-chat/ai-chat.ts";
import type { AiRun } from "../../blocks/ai-chat/durable.ts";
import type { AiToolEventData } from "../../core/block-events.ts";
import type { DbError } from "../../core/errors.ts";
import type { StreamStore } from "../../streams/store.ts";
import type {
  Assistant,
  AssistantContext,
  AssistantTurn,
} from "../chat/assistant-types.ts";
import type { DurableResume, DurableTurnInput } from "./turn.ts";

import { isRecord } from "../../core/block-helpers.ts";
import { DbException } from "../../core/db-exception.ts";
import { dbError } from "../../core/errors.ts";
import { problemResponse } from "../../core/problem.ts";
import { resumeFromStore, teeToStore } from "../../streams/tee.ts";
import { WORKFLOW_ATTRIBUTES } from "../../workflow-sdk/attributes.ts";
import { tenantOf } from "../chat/assistant.ts";
import { badRequest, getJson } from "../http.ts";
import { durableStopToken, durableTurnToken } from "./turn.ts";
import { opened, runSse, segmentChunks, uiTailIndex } from "./ui-stream.ts";

/** Who asks, for one request. */
export type DurableChatContext = AssistantContext;

export interface DurableChatOptions<
  UI_MESSAGE extends UIMessage = UIMessage,
  CONTEXT = undefined,
> {
  /** The assistant whose `prepare` checks, claims and stores the user's turn. */
  readonly assistant: Pick<Assistant<UI_MESSAGE>, "prepare">;
  /** The turn's `"use workflow"` function, which calls `durableTurn`. */
  readonly workflow: (input: DurableTurnInput<CONTEXT>) => Promise<unknown>;
  /**
   * Builds the turn's `context` for the agent: the tenant's settings, a project
   * id, anything the agent function needs and can't read itself. The result
   * must be JSON-serializable. Return a Response to refuse the turn.
   */
  readonly context?: (
    request: unknown,
    turn: AssistantTurn<UI_MESSAGE>,
    context: DurableChatContext,
  ) => CONTEXT | Response | PromiseLike<CONTEXT | Response>;
  /**
   * Keeps a copy of each segment the client reads, for when the World's stream
   * is unavailable.
   */
  readonly streams: StreamStore;
  /**
   * What the copy is kept for: seconds or a Postgres interval. Defaults to one
   * day.
   */
  readonly streamTtl?: number | string;
  /**
   * Called when the release of a turn that did not start fails, after which the
   * chat stays claimed until the claim goes stale. It only observes; a throw is
   * dropped.
   */
  readonly onStoreError?: (error: DbError, write: "release") => void;
}

/** A decision the client or an approval inbox sends. */
export interface DurableApprovalDecision {
  readonly approvalId: string;
  readonly approved: boolean;
  readonly reason?: string;
}

export interface DurableChat {
  /**
   * The POST route. A new user message starts the turn's workflow. A body with
   * `approvals`, or with the assistant message the AI SDK sends after an
   * approval response, decides them and continues the waiting turn. Both stream
   * the segment (SSE) with the `x-workflow-run-id` header.
   */
  respond(request: Request, context: DurableChatContext): Promise<Response>;
  /**
   * The reconnect route (`GET /api/chat/:id/stream?startIndex=`): the chat's
   * running segment, or its last one, from UI chunk `startIndex`. A negative
   * `startIndex` counts back from the newest chunk (`-5` is the last five). The
   * stream store answers when the World's stream can't be read; 204 when the
   * chat has no durable run. Every stream response carries
   * `x-workflow-stream-tail-index`, the index of the newest UI chunk written
   * when it was opened.
   */
  resume(
    chatId: string,
    context: DurableChatContext,
    options?: { readonly startIndex?: number; readonly signal?: AbortSignal },
  ): Promise<Response>;
  /**
   * Stops the running segment through the turn's stop hook, or cancels the run
   * when the hook is gone. A turn that waits on approvals is stopped the same
   * way: it denies what is still pending and ends.
   */
  stop(chatId: string, context: DurableChatContext): Promise<Response>;
  /**
   * Decides approvals from outside the chat, such as an approval inbox, and
   * continues the turn once none of its approvals is pending. Answers `{
   * continued, streamId }` as JSON.
   */
  decide(
    chatId: string,
    decisions: readonly DurableApprovalDecision[],
    context: DurableChatContext,
  ): Promise<Response>;
}

const WORKFLOW_ENGINE = "workflow";

function busy(): Response {
  return problemResponse(
    dbError("conflict", "An answer is already being written.", {
      code: "AI_CHAT_BUSY",
    }),
  );
}

function notDurable(): Response {
  return problemResponse(
    dbError("conflict", "The approvals belong to no durable run.", {
      code: "AI_CHAT_NOT_DURABLE",
    }),
  );
}

function notWaiting(): Response {
  return problemResponse(
    dbError("conflict", "The turn is no longer waiting.", {
      code: "AI_CHAT_NOT_WAITING",
    }),
  );
}

function stopFailed(): Response {
  return problemResponse(
    dbError("unexpected", "The answer could not be stopped.", {
      code: "AI_CHAT_STOP_FAILED",
    }),
  );
}

/**
 * The `approvals` of a body, `undefined` when it has none, or a message for a
 * malformed one.
 */
function decisionsOf(
  value: unknown,
): readonly DurableApprovalDecision[] | string | undefined {
  if (value === undefined) {
    return undefined;
  }

  if (!Array.isArray(value) || value.length === 0) {
    return "Expected a list of approvals.";
  }

  const decisions: DurableApprovalDecision[] = [];

  for (const item of value) {
    if (
      !isRecord(item) ||
      typeof item["approvalId"] !== "string" ||
      typeof item["approved"] !== "boolean"
    ) {
      return "Expected approvals with an approvalId and approved.";
    }

    const { reason } = item;
    decisions.push({
      approvalId: item["approvalId"],
      approved: item["approved"],
      ...(typeof reason === "string" ? { reason } : {}),
    });
  }

  return decisions;
}

/**
 * The decisions in the assistant message the AI SDK sends after an approval
 * response: `undefined` for any other message, or a message for one that
 * carries no decision. Only the approval id and the decision are read; the
 * stored message is never replaced with what the client sent.
 */
function respondedOf(
  message: unknown,
): readonly DurableApprovalDecision[] | string | undefined {
  if (!isRecord(message) || message["role"] !== "assistant") {
    return undefined;
  }

  const parts = Array.isArray(message["parts"]) ? message["parts"] : [];
  const decisions: DurableApprovalDecision[] = [];

  for (const part of parts) {
    if (!isRecord(part) || part["state"] !== "approval-responded") {
      continue;
    }

    const approval = part["approval"];

    if (
      !isRecord(approval) ||
      typeof approval["id"] !== "string" ||
      typeof approval["approved"] !== "boolean"
    ) {
      return "Expected approval responses with an id and approved.";
    }

    const { reason } = approval;
    decisions.push({
      approvalId: approval["id"],
      approved: approval["approved"],
      ...(typeof reason === "string" ? { reason } : {}),
    });
  }

  return decisions.length === 0
    ? "The assistant message carries no approval response."
    : decisions;
}

/**
 * Ends the workflow run a claim took the chat over from, so it writes nothing
 * more to the chat: the run is cancelled, or stopped through its hook when the
 * World refuses the cancel. `current` is the run being continued, which is
 * never ended. The database has already cancelled the displaced run's stream
 * and closed its `ai_runs` row.
 */
async function endDisplaced(
  displaced: AiDisplacedRun | undefined,
  current?: string,
): Promise<void> {
  const workflowRunId = displaced?.externalRunId;

  if (
    displaced?.engine !== WORKFLOW_ENGINE ||
    workflowRunId === undefined ||
    workflowRunId === current
  ) {
    return;
  }

  try {
    await getRun(workflowRunId).cancel();
  } catch {
    await resumeHook(durableStopToken(workflowRunId), {}).catch(
      () => undefined,
    );
  }
}

type ClaimedTurn = Extract<AiTurnContinuation, { readonly continued: true }>;

/**
 * Resumes the waiting turn with the segment the database claimed for it.
 * `false` means the turn no longer waits: its claim is released. Any other
 * failure throws and leaves the claim, so the same call made again resumes the
 * turn or releases the claim.
 */
async function resumeClaimed(
  chats: Pick<AiChat, "runs">,
  turn: ClaimedTurn,
): Promise<boolean> {
  await endDisplaced(turn.displaced, turn.externalRunId);

  const resume: DurableResume = { streamId: turn.streamId, runId: turn.runId };

  try {
    await resumeHook(durableTurnToken(turn.externalRunId), resume);
  } catch (cause) {
    if (!HookNotFoundError.is(cause)) {
      throw cause;
    }

    const released = await chats.runs.release({
      chatId: turn.chatId,
      streamId: turn.streamId,
      status: "failed",
      error: String(cause),
    });

    // The claimed segment would hold the chat until it goes stale, and the
    // same call made again releases it.
    if (!released.ok) {
      throw new DbException(released.error);
    }

    return false;
  }

  return true;
}

/** What `continueDurableTurn` did. */
export type DurableTurnContinued =
  | {
      readonly continued: true;
      /** The stream of the segment the turn writes next. */
      readonly streamId: string;
      readonly workflowRunId: string;
    }
  | {
      readonly continued: false;
      /**
       * Why not: approvals are `pending`, the run is `not_durable`, a later
       * segment already `continued` the turn, another stream holds the chat
       * (`busy`), or the turn is `not_waiting` any more.
       */
      readonly reason:
        | "pending"
        | "not_durable"
        | "continued"
        | "busy"
        | "not_waiting";
    };

/**
 * Continues the durable turn an approval belongs to, for a decision made
 * outside `durableChat`: by the approvals block, an inbox or SQL. Call it from
 * the handler of the `ai_tool_approval.decided` event with the chat block on
 * the service role. It claims the turn's next segment once none of its
 * approvals is pending and resumes the workflow. An event delivered twice
 * resumes the same segment, which the turn takes once. A database error or a
 * World that can't be reached throws, so the event is delivered again.
 */
export async function continueDurableTurn(
  chats: Pick<AiChat, "runs">,
  event: Pick<AiToolEventData, "approvalId">,
): Promise<DurableTurnContinued> {
  if (event.approvalId === undefined) {
    return { continued: false, reason: "not_durable" };
  }

  const turn = await chats.runs
    .continueTurn({ approvalId: event.approvalId })
    .orThrow();

  if (!turn.continued) {
    return { continued: false, reason: turn.reason };
  }

  return (await resumeClaimed(chats, turn))
    ? {
        continued: true,
        streamId: turn.streamId,
        workflowRunId: turn.externalRunId,
      }
    : { continued: false, reason: "not_waiting" };
}

/**
 * Durable chat routes on the Workflow SDK: each turn is a workflow run
 * (`durableTurn`), so an answer outlives the request, a reload replays it and
 * an approval can wait for hours. The chat's runs stay in `ai_runs` with the
 * workflow run id next to them.
 */
export function durableChat<
  UI_MESSAGE extends UIMessage = UIMessage,
  CONTEXT = undefined,
>(options: DurableChatOptions<UI_MESSAGE, CONTEXT>): DurableChat {
  const releaseRun = async (
    context: DurableChatContext,
    input: Parameters<AiChat["runs"]["release"]>[0],
  ): Promise<void> => {
    const released = await context.chats.runs.release(input);

    if (released.ok) {
      return;
    }

    try {
      options.onStoreError?.(released.error, "release");
    } catch {
      // The callback only observes.
    }
  };

  async function streamSegment(
    context: DurableChatContext,
    chat: Pick<AiChatRecord, "ownerId" | "organizationId">,
    workflowRunId: string,
    streamId: string,
    messageId: string | undefined,
  ): Promise<Response> {
    const tail = await uiTailIndex(workflowRunId, streamId);

    const teed = teeToStore(
      options.streams,
      streamId,
      segmentChunks(workflowRunId, streamId, messageId, 0).pipeThrough(
        new JsonToSseTransformStream(),
      ),
      {
        owner: chat.ownerId,
        ...(chat.organizationId === undefined
          ? {}
          : { tenant: chat.organizationId }),
        kind: "chat",
        ...(options.streamTtl === undefined ? {} : { ttl: options.streamTtl }),
      },
    );

    context.waitUntil?.(
      (async () => {
        await teed.persisted;
      })(),
    );

    return runSse(teed.stream, workflowRunId, tail);
  }

  async function startTurn(
    body: unknown,
    context: DurableChatContext,
  ): Promise<Response> {
    const turn = await options.assistant.prepare(body, context, {
      engine: WORKFLOW_ENGINE,
    });

    if (turn instanceof Response) {
      return turn;
    }

    // The turn holds the chat's answer from here on: every way out without a
    // workflow releases it.
    const { chat, model, streamId, messageId, runId } = turn;

    const release = (
      status: "failed" | "cancelled",
      error?: string,
    ): Promise<void> =>
      releaseRun(context, {
        chatId: chat.id,
        streamId,
        status,
        ...(error === undefined ? {} : { error }),
      });

    const failed = (): Response =>
      problemResponse(
        dbError("unexpected", "The answer could not be started.", {
          code: "AI_CHAT_RUN_FAILED",
        }),
      );

    await endDisplaced(turn.displaced);

    if (runId === undefined) {
      await release("failed", "The claim has no run.");

      return failed();
    }

    let appContext: CONTEXT | Response | undefined;

    try {
      appContext = await options.context?.(body, turn, context);
    } catch (cause) {
      await release("failed", String(cause));

      throw cause;
    }

    if (appContext instanceof Response) {
      await release("cancelled");

      return appContext;
    }

    const input: DurableTurnInput<CONTEXT> = {
      chatId: chat.id,
      ...tenantOf(chat),
      userId: context.userId,
      model,
      messageId,
      parentId: turn.parentId,
      runId,
      streamId,
      messages: turn.messages,
      providerOptions: turn.providerOptions,
      ...(appContext === undefined ? {} : { context: appContext }),
    };

    let workflowRunId: string;

    try {
      const run = await start(options.workflow, [input], {
        attributes: {
          ...(chat.organizationId === undefined
            ? {}
            : { [WORKFLOW_ATTRIBUTES.tenant]: chat.organizationId }),
          [WORKFLOW_ATTRIBUTES.actor]: context.userId,
          [WORKFLOW_ATTRIBUTES.key]: `ai-chat:${chat.id}`,
        },
      });

      workflowRunId = run.runId;
    } catch (cause) {
      await release("failed", String(cause));

      return failed();
    }

    const attached = await context.chats.runs.attach({
      runId,
      externalRunId: workflowRunId,
    });

    if (!attached.ok) {
      // Without the link, stop and resume can't find the run: end it.
      await getRun(workflowRunId)
        .cancel()
        .catch(() => undefined);
      await release("failed", attached.error.message);

      return problemResponse(attached.error);
    }

    return streamSegment(context, chat, workflowRunId, streamId, messageId);
  }

  /**
   * Decides and, in the same database call, claims the turn's next segment when
   * nothing of it is pending; then resumes the workflow with that segment.
   * Sending the same decisions again is safe: the database answers with the
   * segment it already claimed.
   */
  async function continueTurn(
    chatId: string,
    decisions: readonly DurableApprovalDecision[],
    context: DurableChatContext,
  ): Promise<
    | Response
    | { readonly continued: false }
    | {
        readonly continued: true;
        readonly chat: AiChatRecord;
        readonly workflowRunId: string;
        readonly streamId: string;
        readonly messageId: string | undefined;
      }
  > {
    const chat = await context.chats.chats.get(chatId);

    if (!chat.ok) {
      return problemResponse(chat.error);
    }

    const decided = await context.chats.approvals.decideAll({
      chatId,
      decisions,
    });

    if (!decided.ok) {
      return problemResponse(decided.error);
    }

    const { turn } = decided.data;

    if (!turn.continued) {
      switch (turn.reason) {
        case "pending": {
          return { continued: false };
        }

        case "not_durable": {
          return notDurable();
        }

        case "busy": {
          return busy();
        }

        case "continued": {
          return notWaiting();
        }

        default: {
          const unreachable: never = turn.reason;

          return unreachable;
        }
      }
    }

    let resumed: boolean;

    try {
      resumed = await resumeClaimed(context.chats, turn);
    } catch {
      return problemResponse(
        dbError("unexpected", "The turn could not be resumed.", {
          code: "AI_CHAT_RESUME_FAILED",
        }),
      );
    }

    return resumed
      ? {
          continued: true,
          chat: chat.data,
          workflowRunId: turn.externalRunId,
          streamId: turn.streamId,
          messageId: turn.messageId,
        }
      : notWaiting();
  }

  async function respond(
    request: Request,
    context: DurableChatContext,
  ): Promise<Response> {
    const body = await getJson(request);
    const fields = isRecord(body) ? body : {};

    const approvals =
      decisionsOf(fields["approvals"]) ?? respondedOf(fields["message"]);

    if (approvals === undefined) {
      return startTurn(body, context);
    }

    if (typeof approvals === "string") {
      return badRequest(approvals);
    }

    const chatId = fields["id"];

    if (typeof chatId !== "string" || chatId === "") {
      return badRequest("Expected the chat id.");
    }

    const continued = await continueTurn(chatId, approvals, context);

    if (continued instanceof Response) {
      return continued;
    }

    if (!continued.continued) {
      return problemResponse(
        dbError("conflict", "Other approvals of this answer are pending.", {
          code: "AI_APPROVALS_PENDING",
        }),
      );
    }

    return streamSegment(
      context,
      continued.chat,
      continued.workflowRunId,
      continued.streamId,
      continued.messageId,
    );
  }

  /** The chat's running durable run, else its latest one. */
  async function latestRun(
    context: DurableChatContext,
    chat: AiChatRecord,
  ): Promise<AiRun | undefined | Response> {
    if (chat.activeRunId !== undefined) {
      const run = await context.chats.runs.get(chat.activeRunId);

      if (!run.ok) {
        return problemResponse(run.error);
      }

      return run.data;
    }

    const runs = await context.chats.runs.list({ chatId: chat.id, limit: 1 });

    if (!runs.ok) {
      return problemResponse(runs.error);
    }

    return runs.data[0];
  }

  async function resume(
    chatId: string,
    context: DurableChatContext,
    resumeOptions: {
      readonly startIndex?: number;
      readonly signal?: AbortSignal;
    } = {},
  ): Promise<Response> {
    const chat = await context.chats.chats.get(chatId);

    if (!chat.ok) {
      return chat.error.kind === "not_found"
        ? new Response(null, { status: 204 })
        : problemResponse(chat.error);
    }

    const run = await latestRun(context, chat.data);

    if (run instanceof Response) {
      return run;
    }

    const streamId = run?.streamId;

    if (run === undefined || streamId === undefined) {
      return new Response(null, { status: 204 });
    }

    const requested = Math.trunc(resumeOptions.startIndex ?? 0);

    const workflowRunId =
      run.engine === WORKFLOW_ENGINE ? run.externalRunId : undefined;

    const tail =
      workflowRunId === undefined
        ? undefined
        : await uiTailIndex(workflowRunId, streamId);

    // A negative index counts back from the newest chunk.
    const startIndex = Math.max(
      0,
      requested < 0 ? (tail ?? -1) + 1 + requested : requested,
    );

    if (workflowRunId !== undefined) {
      let live: ReadableStream<string> | undefined;

      try {
        live = await opened(
          segmentChunks(
            workflowRunId,
            streamId,
            run.assistantMessageId,
            startIndex,
            resumeOptions.signal,
          ).pipeThrough(new JsonToSseTransformStream()),
        );
      } catch {
        live = undefined;
      }

      // Without the World's stream, the stream store has the copy the client read.
      if (live !== undefined) {
        return runSse(live, workflowRunId, tail);
      }
    }

    // The store keeps UI chunks, so a negative index counts from its own length.
    let fromIdx = startIndex;

    if (requested < 0) {
      const status = await options.streams.status(streamId);

      fromIdx = Math.max(
        0,
        (status.ok ? (status.data?.next ?? 0) : 0) + requested,
      );
    }

    const stored = await resumeFromStore(options.streams, streamId, {
      fromIdx,
      ...(resumeOptions.signal === undefined
        ? {}
        : { signal: resumeOptions.signal }),
    });

    if (!stored.ok) {
      return problemResponse(stored.error);
    }

    return stored.data === undefined
      ? new Response(null, { status: 204 })
      : runSse(stored.data, run.externalRunId, tail);
  }

  /**
   * Stops the turn that waits on the chat's pending approvals. Nothing is
   * streaming then, so `runs.stop` finds no run; the turn is reached through
   * the run that asked for the approvals.
   */
  async function stopWaiting(
    chatId: string,
    context: DurableChatContext,
  ): Promise<Response> {
    const approvals = await context.chats.approvals.list({ chatId });

    if (!approvals.ok) {
      return problemResponse(approvals.error);
    }

    const runId = approvals.data.findLast(
      (row) => row.decision === "pending" && row.runId !== undefined,
    )?.runId;

    if (runId === undefined) {
      return new Response(null, { status: 204 });
    }

    const run = await context.chats.runs.get(runId);

    if (!run.ok) {
      return problemResponse(run.error);
    }

    const workflowRunId = run.data.externalRunId;

    if (run.data.engine !== WORKFLOW_ENGINE || workflowRunId === undefined) {
      return new Response(null, { status: 204 });
    }

    try {
      await resumeHook(durableStopToken(workflowRunId), {});
    } catch (cause) {
      // Without the hook the turn has ended: nothing waits any more.
      if (!HookNotFoundError.is(cause)) {
        return stopFailed();
      }
    }

    return new Response(null, { status: 204 });
  }

  async function stop(
    chatId: string,
    context: DurableChatContext,
  ): Promise<Response> {
    const stopped = await context.chats.runs.stop(chatId);

    if (!stopped.ok) {
      return problemResponse(stopped.error);
    }

    if (stopped.data === undefined) {
      return stopWaiting(chatId, context);
    }

    const run = await context.chats.runs.get(stopped.data.runId);

    if (!run.ok) {
      return problemResponse(run.error);
    }

    const workflowRunId = run.data.externalRunId;

    if (workflowRunId === undefined) {
      return new Response(null, { status: 204 });
    }

    try {
      await resumeHook(durableStopToken(workflowRunId), {});
    } catch {
      let cancelled = true;

      try {
        await getRun(workflowRunId).cancel();
      } catch {
        cancelled = false;
      }

      await releaseRun(context, {
        chatId,
        streamId: stopped.data.streamId,
        status: "cancelled",
      });

      if (!cancelled) {
        return stopFailed();
      }
    }

    return new Response(null, { status: 204 });
  }

  async function decide(
    chatId: string,
    decisions: readonly DurableApprovalDecision[],
    context: DurableChatContext,
  ): Promise<Response> {
    if (decisions.length === 0) {
      return badRequest("Expected approvals.");
    }

    const continued = await continueTurn(chatId, decisions, context);

    if (continued instanceof Response) {
      return continued;
    }

    return Response.json(
      continued.continued
        ? { continued: true, streamId: continued.streamId }
        : { continued: false },
    );
  }

  return { respond, resume, stop, decide };
}
