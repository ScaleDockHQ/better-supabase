import type { ModelMessage, ToolSet, UIMessage } from "ai";

import { convertToModelMessages } from "ai";

import type {
  AiChatRecord,
  AiRunRelease,
  AiRunStatus,
} from "../../blocks/ai-chat/ai-chat.ts";
import type { AiDisplacedRun } from "../../blocks/ai-chat/records.ts";
import type { DbError } from "../../core/errors.ts";
import type { ChosenModel } from "./assistant-checks.ts";
import type {
  AssistantContext,
  AssistantOptions,
  AssistantRequestBody,
  AssistantStartOptions,
  AssistantStoreWrite,
  AssistantTurn,
} from "./assistant-types.ts";

import { errorText } from "../../core/error-text.ts";
import { dbError, isDbError } from "../../core/errors.ts";
import { problemResponse } from "../../core/problem.ts";
import { gatewayOptions } from "../gateway-options.ts";
import {
  settleInterruptedToolCalls,
  withStableToolInputs,
} from "../messages.ts";
import { markTools, resolvePromptCache } from "../prompt-cache.ts";
import { runRelease } from "../usage.ts";
import { tenantOf } from "./assistant-checks.ts";
import { summarizedHistory, withSummary } from "./history.ts";

/** The chat's answer, held by one turn. */
export interface RunClaim {
  readonly streamId: string;
  readonly runId: string | undefined;
  readonly messageId: string;
  readonly displaced: AiDisplacedRun | undefined;
}

export async function chatOf<UI_MESSAGE extends UIMessage>(
  context: AssistantContext,
  body: AssistantRequestBody<UI_MESSAGE>,
  newChat: AssistantStartOptions["newChat"],
): Promise<AiChatRecord | Response> {
  const found = await context.chats.chats.get(body.id);

  if (found.ok) {
    return found.data;
  }

  if (found.error.kind !== "not_found") {
    return problemResponse(found.error);
  }

  const created = await context.chats.chats.create({
    organizationId: context.organizationId,
    input: {
      id: body.id,
      ...(body.model === undefined ? {} : { model: body.model }),
      ...newChat,
    },
  });

  return created.ok ? created.data : problemResponse(created.error);
}

export async function releaseAssistantRun(
  context: AssistantContext,
  chatId: string,
  streamId: string,
  release: AiRunRelease,
  reportStoreError: (error: DbError, write: AssistantStoreWrite) => void,
): Promise<void> {
  const released = await context.chats.runs.release({
    chatId,
    streamId,
    ...release,
  });

  if (!released.ok) {
    reportStoreError(released.error, "release");
  }
}

export function releaseAssistantClaim(
  context: AssistantContext,
  chatId: string,
  streamId: string,
  status: AiRunStatus,
  reportStoreError: (error: DbError, write: AssistantStoreWrite) => void,
  error?: string,
): Promise<void> {
  return releaseAssistantRun(
    context,
    chatId,
    streamId,
    runRelease(status, undefined, error),
    reportStoreError,
  );
}

/**
 * Claims the chat's answer for one turn and records who asked on the run.
 * Called after every check and before the first write to the chat's messages,
 * so a busy chat keeps them as they were.
 */
export async function claimAssistantRun(
  context: AssistantContext,
  chat: AiChatRecord,
  model: string,
  continuationOf: string | undefined,
  engine: string | undefined,
  newId: () => string,
  reportStoreError: (error: DbError, write: AssistantStoreWrite) => void,
): Promise<RunClaim | Response> {
  const streamId = newId();
  const messageId = continuationOf ?? newId();

  const claim = await context.chats.runs.claim({
    chatId: chat.id,
    streamId,
    model,
    messageId,
    ...(engine === undefined ? {} : { engine }),
  });

  if (!claim.ok) {
    return problemResponse(claim.error);
  }

  if (!claim.data.claimed) {
    return problemResponse(
      dbError("conflict", "An answer is already being written.", {
        code: "AI_CHAT_BUSY",
      }),
    );
  }

  const { runId } = claim.data;

  if (context.actor !== undefined && runId !== undefined) {
    const recorded = await context.chats.runs.update({
      runId,
      patch: { actorKind: context.actor.kind, actorId: context.actor.id },
    });

    if (!recorded.ok) {
      await releaseAssistantClaim(
        context,
        chat.id,
        streamId,
        "failed",
        reportStoreError,
        recorded.error.message,
      );

      return problemResponse(recorded.error);
    }
  }

  return { streamId, runId, messageId, displaced: claim.data.displaced };
}

export async function buildAssistantTurn<UI_MESSAGE extends UIMessage>(
  options: AssistantOptions<UI_MESSAGE>,
  context: AssistantContext,
  chat: AiChatRecord,
  { model, downgrade }: ChosenModel,
  claim: RunClaim,
  parentId: string,
  stored: UI_MESSAGE[],
  reportStoreError: (error: DbError, write: AssistantStoreWrite) => void,
  continuationOf?: string,
): Promise<AssistantTurn<UI_MESSAGE>> {
  const { gateway } = gatewayOptions({
    context: {
      userId: context.userId,
      ...tenantOf(chat),
      chatId: chat.id,
      feature: options.feature ?? "chat",
    },
    ...(options.promptCache === undefined
      ? {}
      : { promptCache: options.promptCache }),
    ...(downgrade === undefined ? {} : { downgrade }),
  });

  const promptCache = resolvePromptCache(options.promptCache, {
    chatId: chat.id,
  });

  const toolOrder = promptCache?.toolOrder;

  let uiMessages: UI_MESSAGE[];
  let messages: ModelMessage[];
  let markedTools: ToolSet | undefined;

  try {
    const [history, resolvedTools] = await Promise.all([
      summarizedHistory(
        context.chats,
        chat,
        stored,
        options.summary,
        (error) => {
          reportStoreError(
            isDbError(error) ? error : dbError("unexpected", errorText(error)),
            "summary",
          );
        },
      ),
      typeof options.tools === "function"
        ? Promise.resolve(options.tools({ chat, context }))
        : Promise.resolve(options.tools),
    ]);

    uiMessages = history.uiMessages;
    markedTools =
      resolvedTools === undefined || promptCache === undefined
        ? resolvedTools
        : markTools(resolvedTools, promptCache);

    const settled = settleInterruptedToolCalls(uiMessages);

    const converted = await convertToModelMessages(settled, {
      ignoreIncompleteToolCalls: true,
      ...(resolvedTools === undefined ? {} : { tools: resolvedTools }),
    });

    messages = withSummary(withStableToolInputs(converted), history.summary);
  } catch (cause) {
    await releaseAssistantClaim(
      context,
      chat.id,
      claim.streamId,
      "failed",
      reportStoreError,
      errorText(cause),
    );

    throw cause;
  }

  return {
    chat,
    streamId: claim.streamId,
    runId: claim.runId,
    messageId: claim.messageId,
    ...(claim.displaced === undefined ? {} : { displaced: claim.displaced }),
    model,
    ...(downgrade === undefined ? {} : { downgrade }),
    parentId,
    ...(continuationOf === undefined ? {} : { continuationOf }),
    uiMessages,
    messages,
    providerOptions: { gateway },
    ...(toolOrder === undefined ? {} : { toolOrder }),
    ...(markedTools === undefined ? {} : { tools: markedTools }),
    ...(promptCache === undefined ? {} : { promptCache }),
  };
}
