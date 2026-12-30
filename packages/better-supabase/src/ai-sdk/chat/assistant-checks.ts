import type { UIMessage } from "ai";

import { isToolUIPart } from "ai";

import type { AiChatRecord } from "../../blocks/ai-chat/ai-chat.ts";
import type { AiMessage } from "../../blocks/ai-chat/message.ts";
import type { AiModel, AiStoredMessage } from "../../blocks/ai-chat/records.ts";
import type { DbError } from "../../core/errors.ts";
import type { Result } from "../../core/result.ts";
import type { GatewayModelDowngrade } from "../gateway-budget.ts";
import type {
  AssistantContext,
  AssistantOptions,
  AssistantRequestBody,
  AssistantStoreWrite,
} from "./assistant-types.ts";

import {
  pathToHistory,
  repairDanglingToolCalls,
} from "../../blocks/ai-chat/history.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { problemResponse } from "../../core/problem.ts";
import { problem429 } from "../gateway.ts";
import {
  AI_SDK_UI_FORMAT,
  isUIMessage,
  toUIMessage,
  toUIMessages,
} from "../messages.ts";
import { approvalsWaiting } from "./continuation.ts";

/** The model of one answer, with what the budget changed about it. */
export interface ChosenModel {
  readonly model: string;
  readonly downgrade?: GatewayModelDowngrade;
}

/** The chat's tenant as an optional `organizationId`, for a spread. */
export const tenantOf = (
  chat: Pick<AiChatRecord, "organizationId">,
): { readonly organizationId?: string } =>
  chat.organizationId === undefined
    ? {}
    : { organizationId: chat.organizationId };

const TRIGGERS: ReadonlySet<unknown> = new Set([
  "submit-message",
  "regenerate-message",
]);

/**
 * Whether the message answers a tool approval: an assistant message with a
 * decision.
 */
const respondsToApproval = (message: UIMessage): boolean =>
  message.role === "assistant" &&
  message.parts.some(
    (part) => isToolUIPart(part) && part.state === "approval-responded",
  );

/** The chat and the model a body names. */
export function parseTurn(
  value: unknown,
): { readonly id: string; readonly model: string | undefined } | string {
  if (!isRecord(value)) {
    return "Expected a JSON object.";
  }

  const { id, model } = value;

  return typeof id !== "string" || id === ""
    ? "Expected the chat id."
    : { id, model: typeof model === "string" ? model : undefined };
}

export function parseBody<UI_MESSAGE extends UIMessage>(
  value: unknown,
): AssistantRequestBody<UI_MESSAGE> | string {
  const turn = parseTurn(value);

  if (typeof turn === "string" || !isRecord(value)) {
    return typeof turn === "string" ? turn : "Expected a JSON object.";
  }

  const { trigger, messageId } = value;

  const messages: unknown = value["messages"];
  const last: unknown = Array.isArray(messages) ? messages.at(-1) : undefined;
  const message = value["message"] ?? last;

  if (
    !isUIMessage(message) ||
    (message.role !== "user" && !respondsToApproval(message))
  ) {
    return "Expected the user's message or an approval decision.";
  }

  if (trigger !== undefined && !TRIGGERS.has(trigger)) {
    return "Expected submit-message or regenerate-message.";
  }

  return {
    id: turn.id,
    // SAFETY: options.validate checks the message against the app's UI_MESSAGE schemas when set.
    message: message as UI_MESSAGE,
    ...(trigger === "regenerate-message" ? { trigger } : {}),
    ...(typeof messageId === "string" ? { messageId } : {}),
    ...(turn.model === undefined ? {} : { model: turn.model }),
  };
}

export async function modelOf(
  context: AssistantContext,
  chat: AiChatRecord,
  requested: string | undefined,
  defaultModel: string,
  prefetched?: Result<readonly AiModel[]>,
): Promise<{ id: string; allowed: ReadonlySet<string> } | Response> {
  const allowed =
    prefetched ?? (await context.chats.models.allowed(chat.organizationId));

  if (!allowed.ok) {
    return problemResponse(allowed.error);
  }

  const ids = new Set(allowed.data.map((model) => model.id));
  const fits = (id: string) => ids.size === 0 || ids.has(id);

  if (requested !== undefined && fits(requested)) {
    return { id: requested, allowed: ids };
  }

  if (requested !== undefined) {
    return problemResponse(
      dbError("forbidden", `The model ${requested} is not allowed.`, {
        code: "AI_MODEL_NOT_ALLOWED",
      }),
    );
  }

  if (chat.model !== undefined && fits(chat.model)) {
    return { id: chat.model, allowed: ids };
  }

  if (fits(defaultModel)) {
    return { id: defaultModel, allowed: ids };
  }

  const first = allowed.data[0];

  return { id: first === undefined ? defaultModel : first.id, allowed: ids };
}

/** The model the organization can still pay for, or the 429 answer. */
export async function affordable<UI_MESSAGE extends UIMessage>(
  options: Pick<AssistantOptions<UI_MESSAGE>, "quota" | "budget">,
  chat: AiChatRecord,
  model: { readonly id: string; readonly allowed: ReadonlySet<string> },
): Promise<ChosenModel | Response> {
  const { organizationId } = chat;

  if (organizationId === undefined) {
    return { model: model.id };
  }

  const exceeded = await options.quota?.(organizationId);

  if (exceeded) {
    return problem429(exceeded);
  }

  if (options.budget === undefined) {
    return { model: model.id };
  }

  const decision = await options.budget.check({
    organizationId,
    model: model.id,
    ...(model.allowed.size === 0 ? {} : { allowed: [...model.allowed] }),
  });

  if (!decision.ok) {
    return decision.error.kind === "quota_exceeded"
      ? problem429(decision.error)
      : problemResponse(decision.error);
  }

  const { downgrade } = decision.data;

  return downgrade === undefined
    ? { model: model.id }
    : { model: downgrade.to, downgrade };
}

export async function moderated<UI_MESSAGE extends UIMessage>(
  options: Pick<AssistantOptions<UI_MESSAGE>, "moderate">,
  reportStoreError: (error: DbError, write: AssistantStoreWrite) => void,
  context: AssistantContext,
  chat: AiChatRecord,
  message: AiMessage,
): Promise<Response | undefined> {
  const verdict = await options.moderate?.({ message, chat });

  if (verdict === undefined || verdict.action === "allow") {
    return undefined;
  }

  const recorded = await context.chats.moderation.record({
    event: {
      ...tenantOf(chat),
      chatId: chat.id,
      messageId: message.id,
      userId: context.userId,
      stage: "input",
      action: verdict.action,
      category: verdict.category,
      ...(verdict.score === undefined ? {} : { score: verdict.score }),
    },
  });

  if (verdict.action === "block") {
    if (!recorded.ok) {
      reportStoreError(recorded.error, "moderation");
    }

    return problemResponse(
      dbError("forbidden", "The message was blocked.", {
        code: "AI_MODERATION_BLOCKED",
      }),
    );
  }

  return recorded.ok ? undefined : problemResponse(recorded.error);
}

export function historyOf<UI_MESSAGE extends UIMessage>(
  path: readonly AiStoredMessage[],
): UI_MESSAGE[] {
  const repaired = new Map(
    repairDanglingToolCalls(pathToHistory(path)).map((message) => [
      message.id,
      message,
    ]),
  );

  return toUIMessages<UI_MESSAGE>(
    path.map((stored) =>
      stored.format === AI_SDK_UI_FORMAT || stored.format === "native"
        ? stored
        : (repaired.get(stored.id) ?? stored),
    ),
  );
}

/** The 409 for a chat whose last answer still waits for an approval. */
export async function unsettled(
  context: AssistantContext,
  chatId: string,
): Promise<Response | undefined> {
  const path = await context.chats.messages.path({ chatId, native: true });

  if (!path.ok) {
    return problemResponse(path.error);
  }

  const last = path.data.at(-1);

  return last?.role === "assistant" && approvalsWaiting(toUIMessage(last))
    ? problemResponse(
        dbError("conflict", "The last answer waits for an approval.", {
          code: "AI_APPROVAL_PENDING",
        }),
      )
    : undefined;
}
