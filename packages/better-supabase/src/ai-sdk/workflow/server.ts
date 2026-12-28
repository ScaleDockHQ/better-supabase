import type { UIMessage } from "ai";

import { JsonToSseTransformStream } from "ai";
import { getRun, resumeHook, start } from "workflow/api";
import { HookNotFoundError } from "workflow/errors";

import type { AiChat, AiChatRecord } from "../../blocks/ai-chat/ai-chat.ts";
import type { AiRun } from "../../blocks/ai-chat/durable.ts";
import type { DbError } from "../../core/errors.ts";
import type { StreamStore } from "../../streams/store.ts";
import type {
  Assistant,
  AssistantContext,
  AssistantTurn,
} from "../chat/assistant-types.ts";
import type { PromptCache } from "../prompt-cache.ts";
import type { DurableApprovalDecision } from "./decisions.ts";
import type { DurableTurnInput } from "./turn.ts";

import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { problemResponse } from "../../core/problem.ts";
import { resumeFromStore, teeToStore } from "../../streams/tee.ts";
import { WORKFLOW_ATTRIBUTES } from "../../workflow-sdk/attributes.ts";
import { tenantOf } from "../chat/assistant-turn.ts";
import { badRequest, getJson } from "../http.ts";
import {
  promptCacheGatewayOptions,
  resolvePromptCache,
} from "../prompt-cache.ts";
import { endDisplaced, resumeClaimed, WORKFLOW_ENGINE } from "./continue.ts";
import { decisionsOf, respondedOf } from "./decisions.ts";
import { durableSteerToken, durableStopToken } from "./turn.ts";
import {
  resumeUIStreamResponse,
  runSse,
  segmentChunks,
  uiTailIndex,
} from "./ui-stream.ts";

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
   * Prompt caching for the turn's model calls: the gateway's `caching` and a
   * `sessionId` from the chat id go into the turn's `providerOptions`, and
   * `toolOrder` reaches the agent as `args.pinnedTools`. It applies over what
   * the assistant's own `promptCache` set.
   */
  readonly promptCache?: PromptCache;
  /**
   * Called when the release of a turn that did not start fails, after which the
   * chat stays claimed until the claim goes stale. It only observes; a throw is
   * dropped.
   */
  readonly onStoreError?: (error: DbError, write: "release") => void;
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
   * Sends a text to the running turn (`durableSteerToken`), which the agent
   * reads before its next model call when it uses `steerStep(args.inbox)`.
   * Answers 204, or 409 (`AI_CHAT_NOT_RUNNING`) when no durable turn runs.
   */
  steer(
    chatId: string,
    text: string,
    context: DurableChatContext,
  ): Promise<Response>;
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

    const cache = resolvePromptCache(options.promptCache, { chatId: chat.id });
    const toolOrder = cache?.toolOrder ?? turn.toolOrder;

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
      providerOptions:
        cache === undefined
          ? turn.providerOptions
          : {
              gateway: {
                ...turn.providerOptions.gateway,
                ...promptCacheGatewayOptions(cache),
              },
            },
      ...(toolOrder === undefined ? {} : { toolOrder }),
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

    // The run links itself to the chat: its first step (`claimTurn`) repeats
    // this claim with the workflow run id, and learns there whether a stop
    // arrived before it.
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

    if (workflowRunId !== undefined) {
      const live = await resumeUIStreamResponse(workflowRunId, {
        namespace: streamId,
        ...(run.assistantMessageId === undefined
          ? {}
          : { messageId: run.assistantMessageId }),
        startIndex: requested,
        ...(resumeOptions.signal === undefined
          ? {}
          : { signal: resumeOptions.signal }),
      }).catch(() => undefined);

      // Without the World's stream, the stream store has the copy the client read.
      if (live !== undefined && live.status !== 204) {
        return live;
      }
    }

    // The store keeps UI chunks, so a negative index counts from its own length.
    let fromIdx = Math.max(0, requested);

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
      : runSse(stored.data, run.externalRunId);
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

  async function steer(
    chatId: string,
    text: string,
    context: DurableChatContext,
  ): Promise<Response> {
    if (text.trim() === "") {
      return badRequest("Expected a text.");
    }

    const notRunning = (): Response =>
      problemResponse(
        dbError("conflict", "No durable answer is being written.", {
          code: "AI_CHAT_NOT_RUNNING",
        }),
      );

    const chat = await context.chats.chats.get(chatId);

    if (!chat.ok) {
      return problemResponse(chat.error);
    }

    if (chat.data.activeRunId === undefined) {
      return notRunning();
    }

    const run = await context.chats.runs.get(chat.data.activeRunId);

    if (!run.ok) {
      return problemResponse(run.error);
    }

    const workflowRunId = run.data.externalRunId;

    if (run.data.engine !== WORKFLOW_ENGINE || workflowRunId === undefined) {
      return notRunning();
    }

    try {
      await resumeHook(durableSteerToken(workflowRunId), text);
    } catch (cause) {
      if (HookNotFoundError.is(cause)) {
        return notRunning();
      }

      throw cause;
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

  return { respond, resume, stop, steer, decide };
}
