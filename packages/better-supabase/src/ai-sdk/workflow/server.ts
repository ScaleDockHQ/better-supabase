import type { UIMessage } from "ai";

import { start } from "workflow/api";

import type { AiChatRecord } from "../../blocks/ai-chat/ai-chat.ts";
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
import { WORKFLOW_ATTRIBUTES } from "../../workflow-sdk/attributes.ts";
import { tenantOf } from "../chat/assistant-turn.ts";
import { badRequest, getJson } from "../http.ts";
import {
  promptCacheGatewayOptions,
  resolvePromptCache,
} from "../prompt-cache.ts";
import { endDisplaced, resumeClaimed, WORKFLOW_ENGINE } from "./continue.ts";
import { decisionsOf, respondedOf } from "./decisions.ts";
import {
  busyResponse,
  notDurableResponse,
  notWaitingResponse,
  releaseDurableRun,
  resumeDurableTurn,
  steerDurableTurn,
  stopDurableTurn,
  streamDurableSegment,
} from "./server-control.ts";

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
   * When `true`, marks started turns with `alreadyClaimed: true` so
   * `durableTurn` reuses the stream claim from `assistant.prepare` instead of
   * repeating a second `claimTurn` step. Enable this when your store or route
   * links the workflow run id outside `claimTurn`.
   */
  readonly alreadyClaimed?: boolean;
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
      releaseDurableRun(options, context, {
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
      ...(options.alreadyClaimed === true ? { alreadyClaimed: true } : {}),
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

    // By default the run links itself to the chat in `claimTurn`; when
    // `alreadyClaimed` is enabled, the workflow reuses the route's claim.
    return streamDurableSegment(
      options,
      context,
      chat,
      workflowRunId,
      streamId,
      messageId,
    );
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
          return notDurableResponse();
        }

        case "busy": {
          return busyResponse();
        }

        case "continued": {
          return notWaitingResponse();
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
      : notWaitingResponse();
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

    return streamDurableSegment(
      options,
      context,
      continued.chat,
      continued.workflowRunId,
      continued.streamId,
      continued.messageId,
    );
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

  return {
    respond,
    resume: (chatId, context, resumeOptions) =>
      resumeDurableTurn(options, chatId, context, resumeOptions),
    stop: (chatId, context) => stopDurableTurn(options, chatId, context),
    steer: (chatId, text, context) => steerDurableTurn(chatId, text, context),
    decide,
  };
}
