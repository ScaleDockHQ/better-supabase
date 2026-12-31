import type { UIMessage } from "ai";

import { safeValidateUIMessages } from "ai";

import type {
  AiChatRecord,
  AiRunRelease,
  AiRunStatus,
} from "../../blocks/ai-chat/ai-chat.ts";
import type { DbError } from "../../core/errors.ts";
import type { RunClaim } from "./assistant-claim.ts";
import type {
  AssistantContext,
  AssistantOptions,
  AssistantPrepareOptions,
  AssistantStartOptions,
  AssistantStoreWrite,
  AssistantTurn,
} from "./assistant-types.ts";

import { dbError } from "../../core/errors.ts";
import { problemResponse } from "../../core/problem.ts";
import { badRequest } from "../http.ts";
import { fromUIMessage, toUIMessage } from "../messages.ts";
import { emitTurnTiming, roundTimingMs } from "../turn-timing.ts";
import { runRelease } from "../usage.ts";
import {
  affordable,
  historyOf,
  modelOf,
  moderated,
  parseBody,
  parseTurn,
  unsettled,
} from "./assistant-checks.ts";
import {
  buildAssistantTurn,
  chatOf,
  claimAssistantRun,
  releaseAssistantRun,
} from "./assistant-claim.ts";
import { decide, settle } from "./continuation.ts";

export { tenantOf } from "./assistant-checks.ts";

/** The stored answer a turn continues. */
interface ContinuedTurn {
  readonly chatId: string;
  /** Defaults to the chat's leaf. */
  readonly messageId: string | undefined;
  readonly model: string | undefined;
}

/** What `createAssistant` prepares a turn with. */
export interface AssistantTurns<UI_MESSAGE extends UIMessage = UIMessage> {
  readonly prepare: (
    value: unknown,
    context: AssistantContext,
    start?: AssistantStartOptions,
    options?: AssistantPrepareOptions,
  ) => Promise<AssistantTurn<UI_MESSAGE> | Response>;
  /** Releases a run; a failed release is reported to `onStoreError`. */
  readonly releaseRun: (
    context: AssistantContext,
    chatId: string,
    streamId: string,
    release: AiRunRelease,
  ) => Promise<void>;
  readonly releaseClaim: (
    context: AssistantContext,
    chatId: string,
    streamId: string,
    status: AiRunStatus,
    error?: string,
  ) => Promise<void>;
}

/**
 * The part of `createAssistant` before the model runs: it reads the body, finds
 * or makes the chat, picks an allowed model, checks moderation, the quota and
 * the budget, claims the chat's answer, stores the user's message and builds
 * the history the model sees.
 */
export function assistantTurns<UI_MESSAGE extends UIMessage = UIMessage>(
  options: AssistantOptions<UI_MESSAGE>,
): AssistantTurns<UI_MESSAGE> {
  const newId = options.generateId ?? (() => crypto.randomUUID());

  const reportStoreError = (
    error: DbError,
    write: AssistantStoreWrite,
  ): void => {
    try {
      options.onStoreError?.(error, write);
    } catch {
      // The callback only observes.
    }
  };

  const releaseRun = async (
    context: AssistantContext,
    chatId: string,
    streamId: string,
    release: AiRunRelease,
  ): Promise<void> => {
    const startedAt = performance.now();
    let ok = true;

    try {
      await releaseAssistantRun(
        context,
        chatId,
        streamId,
        release,
        (error, write) => {
          ok = false;
          reportStoreError(error, write);
        },
      );
    } finally {
      emitTurnTiming(options.onTurnTiming, {
        phase: "release",
        durationMs: roundTimingMs(performance.now() - startedAt),
        ok,
        chatId,
        streamId,
      });
    }
  };

  const releaseClaim = (
    context: AssistantContext,
    chatId: string,
    streamId: string,
    status: AiRunStatus,
    error?: string,
  ): Promise<void> =>
    releaseRun(context, chatId, streamId, runRelease(status, undefined, error));

  const claimRun = async (
    context: AssistantContext,
    chat: AiChatRecord,
    model: string,
    continuationOf: string | undefined,
    engine: string | undefined,
  ): Promise<RunClaim | Response> => {
    const startedAt = performance.now();

    const result = await claimAssistantRun(
      context,
      chat,
      model,
      continuationOf,
      engine,
      newId,
      reportStoreError,
    );

    emitTurnTiming(options.onTurnTiming, {
      phase: "claim",
      durationMs: roundTimingMs(performance.now() - startedAt),
      ok: !(result instanceof Response),
      chatId: chat.id,
      ...(result instanceof Response
        ? {}
        : {
            streamId: result.streamId,
            ...(result.runId === undefined ? {} : { runId: result.runId }),
          }),
      ...(engine === undefined ? {} : { engine }),
    });

    return result;
  };

  /**
   * Continues the stored answer `messageId` with what `apply` changes on it: an
   * approval decision, or the output of a tool the caller runs.
   */
  async function continued(
    context: AssistantContext,
    { chatId, messageId: named, model: requested }: ContinuedTurn,
    apply: (stored: UIMessage, complete: boolean) => UIMessage | DbError,
    engine: string | undefined,
  ): Promise<AssistantTurn<UI_MESSAGE> | Response> {
    const [found, prefetchedModels] = await Promise.all([
      context.chats.chats.get(chatId),
      context.chats.models.allowed(context.organizationId ?? undefined),
    ]);

    if (!found.ok) {
      return problemResponse(found.error);
    }

    const chat = found.data;

    const model = await modelOf(
      context,
      chat,
      requested,
      options.defaultModel,
      (chat.organizationId ?? null) === context.organizationId
        ? prefetchedModels
        : undefined,
    );

    if (model instanceof Response) {
      return model;
    }

    const chosen = await affordable(options, chat, model);

    if (chosen instanceof Response) {
      return chosen;
    }

    const messageId = named ?? chat.leafId;

    const path = await context.chats.messages.path({
      chatId: chat.id,
      ...(messageId === undefined ? {} : { leafId: messageId }),
      native: true,
    });

    if (!path.ok) {
      return problemResponse(path.error);
    }

    const stored = path.data.at(-1);

    if (
      stored === undefined ||
      stored.id !== messageId ||
      stored.role !== "assistant" ||
      stored.parentId === undefined
    ) {
      return badRequest("The message to continue is not a stored answer.");
    }

    const next = apply(toUIMessage(stored), stored.status === "complete");

    if ("kind" in next) {
      return problemResponse(next);
    }

    const claim = await claimRun(
      context,
      chat,
      chosen.model,
      stored.id,
      engine,
    );

    if (claim instanceof Response) {
      return claim;
    }

    return buildAssistantTurn(
      options,
      context,
      chat,
      chosen,
      claim,
      stored.parentId,
      // SAFETY: a stored message is the app's UI_MESSAGE; apply only changed the state of tool parts.
      [...historyOf<UI_MESSAGE>(path.data.slice(0, -1)), next as UI_MESSAGE],
      reportStoreError,
      stored.id,
    );
  }

  async function prepareInner(
    value: unknown,
    context: AssistantContext,
    start: AssistantStartOptions = {},
    { engine }: AssistantPrepareOptions = {},
  ): Promise<AssistantTurn<UI_MESSAGE> | Response> {
    const { continue: continuation } = start;

    if (continuation !== undefined) {
      const turn = parseTurn(value);

      return typeof turn === "string"
        ? badRequest(turn)
        : continued(
            context,
            {
              chatId: turn.id,
              messageId: continuation.messageId,
              model: turn.model,
            },
            (stored, complete) =>
              settle(stored, continuation, {
                complete,
                principal: context.actor === undefined,
              }),
            engine,
          );
    }

    const body = parseBody<UI_MESSAGE>(value);

    if (typeof body === "string") {
      return badRequest(body);
    }

    if (options.validate !== undefined) {
      const checked = await safeValidateUIMessages<UI_MESSAGE>({
        messages: [body.message],
        ...options.validate,
      });

      if (!checked.success) {
        return problemResponse(
          dbError("validation", "The message did not match its schema.", {
            code: "AI_MESSAGE_INVALID",
            issues: [{ message: checked.error.message }],
          }),
        );
      }
    }

    const { message } = body;

    if (message.role === "assistant") {
      return continued(
        context,
        { chatId: body.id, messageId: message.id, model: body.model },
        (stored) =>
          decide(stored, message, {
            secret: options.toolApprovalSecret,
            principal: context.actor === undefined,
          }),
        engine,
      );
    }

    const [chat, prefetchedModels] = await Promise.all([
      chatOf(context, body, start.newChat),
      context.chats.models.allowed(context.organizationId ?? undefined),
    ]);

    if (chat instanceof Response) {
      return chat;
    }

    if (start.requireSettled === true && chat.leafId !== undefined) {
      const waiting = await unsettled(context, chat.id);

      if (waiting) {
        return waiting;
      }
    }

    const model = await modelOf(
      context,
      chat,
      body.model,
      options.defaultModel,
      (chat.organizationId ?? null) === context.organizationId
        ? prefetchedModels
        : undefined,
    );

    if (model instanceof Response) {
      return model;
    }

    const userMessage = fromUIMessage(body.message);

    const blocked = await moderated(
      options,
      reportStoreError,
      context,
      chat,
      userMessage,
    );

    if (blocked) {
      return blocked;
    }

    const chosen = await affordable(options, chat, model);

    if (chosen instanceof Response) {
      return chosen;
    }

    // The claim comes before the first write to the chat's messages: a
    // regenerate deletes the answers it replaces, and a refused turn must leave
    // nothing behind.
    const claim = await claimRun(
      context,
      chat,
      chosen.model,
      undefined,
      engine,
    );

    if (claim instanceof Response) {
      return claim;
    }

    const dropped = async (error: DbError): Promise<Response> => {
      await releaseClaim(
        context,
        chat.id,
        claim.streamId,
        "failed",
        error.message,
      );

      return problemResponse(error);
    };

    const appended = await context.chats.messages.appendUser({
      chatId: chat.id,
      message: userMessage,
      ...(body.trigger === undefined ? {} : { trigger: body.trigger }),
      ...(body.messageId === undefined ? {} : { messageId: body.messageId }),
      native: body.message,
    });

    if (!appended.ok) {
      return dropped(appended.error);
    }

    const parentId = appended.data.messageId;

    const path = await context.chats.messages.path({
      chatId: chat.id,
      leafId: parentId,
      native: true,
    });

    if (!path.ok) {
      return dropped(path.error);
    }

    return buildAssistantTurn(
      options,
      context,
      chat,
      chosen,
      claim,
      parentId,
      historyOf<UI_MESSAGE>(path.data),
      reportStoreError,
    );
  }

  async function prepare(
    value: unknown,
    context: AssistantContext,
    start: AssistantStartOptions = {},
    prepareOptions: AssistantPrepareOptions = {},
  ): Promise<AssistantTurn<UI_MESSAGE> | Response> {
    const startedAt = performance.now();
    const result = await prepareInner(value, context, start, prepareOptions);
    const engine = prepareOptions.engine;

    emitTurnTiming(options.onTurnTiming, {
      phase: "prepare",
      durationMs: roundTimingMs(performance.now() - startedAt),
      ok: !(result instanceof Response),
      ...(result instanceof Response
        ? {}
        : {
            chatId: result.chat.id,
            streamId: result.streamId,
            ...(result.runId === undefined ? {} : { runId: result.runId }),
          }),
      ...(engine === undefined ? {} : { engine }),
    });

    return result;
  }

  return { prepare, releaseRun, releaseClaim };
}
