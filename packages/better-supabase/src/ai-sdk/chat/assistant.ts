import type {
  FinishReason,
  LanguageModelUsage,
  ModelMessage,
  TextStreamPart,
  ToolSet,
  UIMessage,
  UIMessageChunk,
  UIMessageStreamOnEndCallback,
  UIMessageStreamOptions,
} from "ai";

import {
  convertToModelMessages,
  isToolUIPart,
  JsonToSseTransformStream,
  safeValidateUIMessages,
  toUIMessageStream,
} from "ai";

import type {
  AiChat,
  AiChatRecord,
  AiModerationAction,
  AiRunStatus,
  AiUserMessageTrigger,
} from "../../blocks/ai-chat/ai-chat.ts";
import type { AiMessage } from "../../blocks/ai-chat/message.ts";
import type { AiStoredMessage } from "../../blocks/ai-chat/records.ts";
import type { AiRunActorKind } from "../../blocks/ai-chat/run-evidence.ts";
import type { DbError } from "../../core/errors.ts";
import type { StreamStore } from "../../streams/store.ts";
import type {
  GatewayBudget,
  GatewayModelDowngrade,
} from "../gateway-budget.ts";
import type {
  AiUsage,
  CostBackfillPayload,
  GatewayOptions,
} from "../gateway.ts";
import type { AssistantContinuation } from "./continuation.ts";

import {
  pathToHistory,
  repairDanglingToolCalls,
} from "../../blocks/ai-chat/history.ts";
import { errorText } from "../../core/error-text.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { problemResponse } from "../../core/problem.ts";
import { resumeFromStore, writeToStore } from "../../streams/tee.ts";
import { aiErrorMessage, aiErrorToDbError } from "../errors.ts";
import { downgradedGatewayOptions } from "../gateway-budget.ts";
import { gatewayOptions, problem429, runRelease, usageOf } from "../gateway.ts";
import { badRequest, getJson, sse } from "../http.ts";
import {
  AI_SDK_UI_FORMAT,
  fromUIMessage,
  isUIMessage,
  toUIMessage,
  toUIMessages,
} from "../messages.ts";
import { approvalsWaiting, decide, settle } from "./continuation.ts";

/** Who makes a request when it is not the user alone. */
export interface AssistantActor {
  readonly kind: AiRunActorKind;
  /** The API key, OAuth client, agent or admin id. */
  readonly id: string;
}

/** Who asks, for one request. */
export interface AssistantContext {
  /**
   * The chat block for this request: the user's transport, and a service
   * transport (`service`) for the writes only the server makes.
   */
  readonly chats: AiChat;
  readonly userId: string;
  /**
   * The tenant a new chat is made in; `null` for a chat outside a tenant
   * (`blocks.ai-chat.options.tenant: false`).
   */
  readonly organizationId: string | null;
  /**
   * Set when an API key, an OAuth client, an agent or an admin asks instead of
   * the user: `assistantActorOf(session)` reads it from the verified session.
   * The run records it, and such a caller can't decide a tool approval: that
   * answers 403 with `ACTOR_APPROVAL_FORBIDDEN`.
   */
  readonly actor?: AssistantActor;
  /**
   * Keeps the function alive until the answer is stored, after the response is
   * sent: `after` in Next.js, `ctx.waitUntil` on Workers and Vercel.
   */
  readonly waitUntil?: (promise: Promise<unknown>) => void;
}

/**
 * What a protocol caller (AG-UI, Open Responses) sent beside its message. All
 * of it is the caller's own text: never take a user, a tenant or a permission
 * from it.
 */
export interface AssistantCaller {
  readonly protocol: "ag-ui" | "open-responses";
  /**
   * The sampling settings the caller asked for, in the names `streamText`
   * takes. Spread them into the call to honor them.
   */
  readonly settings?: {
    readonly temperature?: number;
    readonly topP?: number;
    readonly presencePenalty?: number;
    readonly frequencyPenalty?: number;
    readonly maxOutputTokens?: number;
  };
  /** The `state` of an AG-UI run input. */
  readonly state?: unknown;
  /** The `context` entries of an AG-UI run input. */
  readonly context?: readonly {
    readonly description: string;
    readonly value: string;
  }[];
  /** The `forwardedProps` of an AG-UI run input. */
  readonly forwardedProps?: unknown;
}

/** What `run` gets to generate one answer. */
export interface AssistantRunOptions<UI_MESSAGE extends UIMessage = UIMessage> {
  readonly chat: AiChatRecord;
  /** The model to call, after the catalog check and the budget's tiers. */
  readonly model: string;
  /** Set when the budget moved this answer to a cheaper model. */
  readonly downgrade?: GatewayModelDowngrade;
  readonly messages: ModelMessage[];
  /** The history the model sees, as UI messages. */
  readonly uiMessages: UI_MESSAGE[];
  /** Aborted by `stop()`; pass it to `streamText` or `agent.stream`. */
  readonly abortSignal: AbortSignal;
  /** Spend attribution for the AI Gateway (`gatewayOptions`). */
  readonly providerOptions: { readonly gateway: GatewayOptions };
  /**
   * The app's `toolApprovalSecret`, for `experimental_toolApprovalSecret` of
   * `streamText` or the agent, so a replayed approval is verified.
   */
  readonly toolApprovalSecret?: string | Uint8Array;
  /**
   * The assistant message this turn continues after a tool approval,
   * `undefined` for a new user turn.
   */
  readonly continuationOf?: string;
  /**
   * The tools a protocol caller runs itself. Put them before the app's own, so
   * a caller can't replace one: `{ ...args.clientTools, ...tools }`.
   */
  readonly clientTools?: ToolSet;
  /** What a protocol caller sent beside its message. */
  readonly caller?: AssistantCaller;
  readonly context: AssistantContext;
}

/** The options the assistant passes to `toUIMessageStream`. */
interface UIStreamOptions<
  UI_MESSAGE extends UIMessage,
> extends AssistantStreamOptions<UI_MESSAGE> {
  originalMessages: UI_MESSAGE[];
  generateMessageId: () => string;
  onEnd: UIMessageStreamOnEndCallback<UI_MESSAGE>;
  onError?: (error: unknown) => string;
}

/**
 * The part of a `streamText` or `agent.stream` result the assistant reads. A
 * result of `streamText({ experimental_streamTextLowMemory: true })` fits too;
 * it has no `finalStep`, so the gateway's cost and generation id stay unknown.
 */
export interface AssistantRunResult {
  /** The full stream; the assistant turns it into UI message chunks. */
  readonly stream?: ReadableStream<TextStreamPart<ToolSet>>;
  /** The usage of every step together. */
  readonly usage?: PromiseLike<LanguageModelUsage>;
  /** The last step, whose `providerMetadata` carries the gateway's cost. */
  readonly finalStep?: PromiseLike<{ readonly providerMetadata?: unknown }>;
  /**
   * The tools of the run. `toUIMessageStream` reads them to mark a call
   * `dynamic` and to set its `title`, so pass `agent.tools` or the `streamText`
   * tools.
   */
  readonly tools?: ToolSet;
}

/** The verdict of a moderation hook. */
export interface AssistantModeration {
  readonly action: AiModerationAction;
  readonly category: string;
  readonly score?: number;
}

/** What `onFinish` gets once the answer is stored. */
export interface AssistantFinish<UI_MESSAGE extends UIMessage = UIMessage> {
  readonly chat: AiChatRecord;
  readonly message: UI_MESSAGE;
  readonly status: AiRunStatus;
  readonly model: string;
  readonly downgrade?: GatewayModelDowngrade;
  readonly usage: AiUsage | undefined;
  readonly context: AssistantContext;
}

/**
 * The `toUIMessageStream` options an app may set: what the client receives
 * beside the text. `originalMessages`, `generateMessageId` and the end
 * callbacks stay with the assistant, which stores the answer.
 */
export type AssistantStreamOptions<UI_MESSAGE extends UIMessage = UIMessage> =
  Pick<
    UIMessageStreamOptions<UI_MESSAGE>,
    | "messageMetadata"
    | "sendReasoning"
    | "sendSources"
    | "sendStart"
    | "sendFinish"
  >;

/**
 * The schemas `safeValidateUIMessages` checks the user's message against before
 * it is stored. A message that fails answers 422.
 */
export type AssistantValidation<UI_MESSAGE extends UIMessage = UIMessage> =
  Pick<
    Parameters<typeof safeValidateUIMessages<UI_MESSAGE>>[0],
    "metadataSchema" | "dataSchemas" | "tools"
  >;

/** What `assistantMetadata` attaches to an answer. */
export interface AssistantMessageMetadata {
  readonly model?: string;
  /** The model the user asked for, when the budget chose a cheaper one. */
  readonly downgradedFrom?: string;
  /** When the answer started, as an ISO string. */
  readonly createdAt?: string;
  readonly finishReason?: FinishReason;
  readonly usage?: LanguageModelUsage;
}

/**
 * A `stream` option that sends the model, the model the budget replaced and the
 * start time with the first chunk and the finish reason and usage with the
 * last, as message metadata.
 */
export function assistantMetadata<UI_MESSAGE extends UIMessage = UIMessage>(
  args: Pick<AssistantRunOptions<UI_MESSAGE>, "model" | "downgrade">,
): AssistantStreamOptions<UI_MESSAGE> {
  const messageMetadata = ({
    part,
  }: {
    part: TextStreamPart<ToolSet>;
  }): AssistantMessageMetadata | undefined => {
    if (part.type === "start") {
      return {
        model: args.model,
        ...(args.downgrade === undefined
          ? {}
          : { downgradedFrom: args.downgrade.from }),
        createdAt: new Date().toISOString(),
      };
    }

    if (part.type === "finish") {
      return { finishReason: part.finishReason, usage: part.totalUsage };
    }

    return undefined;
  };

  // SAFETY: the app's metadata type is expected to accept AssistantMessageMetadata, as the docs say.
  return { messageMetadata } as AssistantStreamOptions<UI_MESSAGE>;
}

export interface AssistantOptions<UI_MESSAGE extends UIMessage = UIMessage> {
  /** Where the answer's stream is kept, so a reload resumes it. */
  readonly streams: StreamStore;
  /** Starts the generation: `agent.stream(...)` or `streamText(...)`. */
  readonly run: (
    args: AssistantRunOptions<UI_MESSAGE>,
  ) => AssistantRunResult | PromiseLike<AssistantRunResult>;
  /** The model when neither the request nor the chat names an allowed one. */
  readonly defaultModel: string;
  /**
   * The quota check before a generation (`usageQuota(usage, meter)`); an error
   * answers 429.
   */
  readonly quota?: (organizationId: string) => Promise<DbError | undefined>;
  /**
   * The organization's AI budget (`createGatewayBudget`). An error answers 429.
   * With `tiers` an answer can run on a cheaper model the organization may use:
   * `run` and `onFinish` get it as `model` with a `downgrade`, the run row
   * keeps the model that answered, and `assistantMetadata` tells the client.
   */
  readonly budget?: Pick<GatewayBudget, "check">;
  /** Checks the user's message; `block` answers 403, others are recorded. */
  readonly moderate?: (input: {
    readonly message: AiMessage;
    readonly chat: AiChatRecord;
  }) => Promise<AssistantModeration | undefined>;
  /**
   * Called with the cost backfill payload when the gateway hasn't reported a
   * cost yet.
   */
  readonly enqueueCostBackfill?: (
    payload: CostBackfillPayload,
  ) => Promise<unknown>;
  /** Called after the answer is stored, such as to record usage. */
  readonly onFinish?: (
    finish: AssistantFinish<UI_MESSAGE>,
  ) => void | Promise<void>;
  /**
   * What the stream is kept for: seconds or a Postgres interval. Defaults to
   * one day.
   */
  readonly streamTtl?: number | string;
  /** The `feature` tag of the gateway options. Defaults to `chat`. */
  readonly feature?: string;
  /**
   * Turns a stream error into the message the client sees. Defaults to
   * `aiErrorMessage`, a fixed message per error kind.
   */
  readonly onError?: (error: unknown) => string;
  /**
   * What the client receives beside the text, such as `assistantMetadata` or
   * `sendReasoning: false`. A function gets the run's arguments.
   */
  readonly stream?:
    | AssistantStreamOptions<UI_MESSAGE>
    | ((
        args: AssistantRunOptions<UI_MESSAGE>,
      ) => AssistantStreamOptions<UI_MESSAGE>);
  /** Checks the user's message against schemas before it is stored. */
  readonly validate?: AssistantValidation<UI_MESSAGE>;
  /**
   * The secret the run signs tool approvals with
   * (`experimental_toolApprovalSecret` of `streamText` or the agent). The
   * assistant passes it to `run` and refuses an approval continuation whose
   * `signature` differs from the stored one; the AI SDK verifies the HMAC
   * itself when the history is replayed.
   */
  readonly toolApprovalSecret?: string | Uint8Array;
  /** Makes message and stream ids. Defaults to `crypto.randomUUID()`. */
  readonly generateId?: () => string;
  /**
   * Changes the answer before it is stored and passed to `onFinish`. The client
   * still receives the full stream. `collapseSpecParts` from
   * `better-supabase/json-render` folds streamed spec patches into one part.
   */
  readonly parts?: { readonly compact?: (message: UI_MESSAGE) => UI_MESSAGE };
}

/** The body `useAssistant` sends. */
export interface AssistantRequestBody<
  UI_MESSAGE extends UIMessage = UIMessage,
> {
  /** The chat id; the client may make it, and the chat is created on first use. */
  readonly id: string;
  /**
   * The user's message, or, to continue after a tool approval, the stored
   * assistant message with `approval-responded` parts. Only the decisions are
   * read from that one.
   */
  readonly message: UI_MESSAGE;
  readonly trigger?: AiUserMessageTrigger;
  /** For `regenerate-message`, the answer to write again. */
  readonly messageId?: string;
  readonly model?: string;
}

/** A checked and stored user turn, ready for a model: what `prepare` returns. */
export interface AssistantTurn<UI_MESSAGE extends UIMessage = UIMessage> {
  readonly chat: AiChatRecord;
  /** The model to call, after the catalog check and the budget's tiers. */
  readonly model: string;
  /** Set when the budget moved this answer to a cheaper model. */
  readonly downgrade?: GatewayModelDowngrade;
  /** The stored user message, which the answer is saved under. */
  readonly parentId: string;
  /**
   * The assistant message this turn continues after a tool approval. The answer
   * is saved under the same id, so the approval and the output end up in one
   * message.
   */
  readonly continuationOf?: string;
  /** The history the model sees, as UI messages. */
  readonly uiMessages: UI_MESSAGE[];
  readonly messages: ModelMessage[];
  /** Spend attribution for the AI Gateway (`gatewayOptions`). */
  readonly providerOptions: { readonly gateway: GatewayOptions };
}

/** What one `start` call adds to the request body. */
export interface AssistantStartOptions {
  /**
   * Stops the run when it aborts, such as when the client leaves. Without it
   * the answer is finished and stored after the client left.
   */
  readonly signal?: AbortSignal;
  /** The columns of the chat, when this turn makes it. */
  readonly newChat?: {
    readonly agentId?: string;
    readonly temporary?: boolean;
  };
  /**
   * Continues a stored answer with approval decisions and the outputs of the
   * caller's own tools, in place of a message in the body.
   */
  readonly continue?: AssistantContinuation;
  /**
   * Answers 409 with `AI_APPROVAL_PENDING` when the chat's last answer still
   * waits for an approval.
   */
  readonly requireSettled?: boolean;
  /** Passed to `run` as `clientTools`. */
  readonly clientTools?: ToolSet;
  /** Passed to `run` as `caller`. */
  readonly caller?: AssistantCaller;
}

/** A started answer: what `start` returns. */
export interface AssistantAnswer<UI_MESSAGE extends UIMessage = UIMessage> {
  readonly chat: AiChatRecord;
  readonly model: string;
  readonly runId: string | undefined;
  /** The id the answer is stored under. */
  readonly messageId: string;
  /** The stored answer this one continues, with what was decided on it. */
  readonly continues: UI_MESSAGE | undefined;
  /** The answer as it is written. Read it to the end or cancel it. */
  readonly chunks: ReadableStream<UIMessageChunk>;
  /**
   * What was stored, once the answer and its usage are; call it after `chunks`
   * ended. `undefined` when the stream broke before an answer.
   */
  readonly finished: () => Promise<AssistantFinish<UI_MESSAGE> | undefined>;
}

export interface Assistant<UI_MESSAGE extends UIMessage = UIMessage> {
  /** Stores the user's message, starts the answer and streams it (SSE). */
  respond(request: Request, context: AssistantContext): Promise<Response>;
  /**
   * `respond` without HTTP: the same checks, claim, storage and usage, with the
   * answer as UI message chunks. `better-supabase/ai-sdk/protocols` builds its
   * endpoints on it.
   */
  start(
    body: unknown,
    context: AssistantContext,
    options?: AssistantStartOptions,
  ): Promise<AssistantAnswer<UI_MESSAGE> | Response>;
  /**
   * The checks and writes before a generation, without one: parses the body
   * `useAssistant` sends, creates the chat on first use, picks the model,
   * moderates, checks the quota, stores the user's message and loads the
   * history. Returns a problem response when one of them fails.
   */
  prepare(
    body: unknown,
    context: AssistantContext,
  ): Promise<AssistantTurn<UI_MESSAGE> | Response>;
  /** The running answer of `chatId` from the start, or 204 when none runs. */
  resume(
    chatId: string,
    context: AssistantContext,
    options?: { readonly fromIdx?: number; readonly signal?: AbortSignal },
  ): Promise<Response>;
  /**
   * Asks the running answer to stop: 204 whether or not one runs, a problem
   * when the user may not.
   */
  stop(chatId: string, context: AssistantContext): Promise<Response>;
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
function parseTurn(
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

function parseBody<UI_MESSAGE extends UIMessage>(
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

/** The stored answer a turn continues. */
interface ContinuedTurn {
  readonly chatId: string;
  /** Defaults to the chat's leaf. */
  readonly messageId: string | undefined;
  readonly model: string | undefined;
}

/** The model of one answer, with what the budget changed about it. */
interface ChosenModel {
  readonly model: string;
  readonly downgrade?: GatewayModelDowngrade;
}

const settled = async <T>(
  value: PromiseLike<T> | undefined,
): Promise<T | undefined> => {
  try {
    return await value;
  } catch {
    return undefined;
  }
};

const uiChunksOf = <UI_MESSAGE extends UIMessage>(
  result: AssistantRunResult,
  options: UIStreamOptions<UI_MESSAGE>,
): ReadableStream<UIMessageChunk> | undefined =>
  result.stream === undefined
    ? undefined
    : toUIMessageStream({
        stream: result.stream,
        ...(result.tools === undefined ? {} : { tools: result.tools }),
        ...options,
      });

/**
 * A chat route for the AI SDK on the `ai-chat` block: `respond` stores the
 * user's message, picks an allowed model, checks the quota, claims the chat's
 * answer, runs the model and streams it while keeping a copy in the stream
 * store; the answer and its usage are stored when it ends, even after the
 * client left. `resume` replays it after a reload, `stop` ends it.
 */
export function createAssistant<UI_MESSAGE extends UIMessage = UIMessage>(
  options: AssistantOptions<UI_MESSAGE>,
): Assistant<UI_MESSAGE> {
  const newId = options.generateId ?? (() => crypto.randomUUID());

  async function chatOf(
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

  async function modelOf(
    context: AssistantContext,
    chat: AiChatRecord,
    requested: string | undefined,
  ): Promise<{ id: string; allowed: ReadonlySet<string> } | Response> {
    const allowed = await context.chats.models.allowed(chat.organizationId);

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

    if (fits(options.defaultModel)) {
      return { id: options.defaultModel, allowed: ids };
    }

    const first = allowed.data[0];

    return {
      id: first === undefined ? options.defaultModel : first.id,
      allowed: ids,
    };
  }

  /** The model the organization can still pay for, or the 429 answer. */
  async function affordable(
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

  async function moderated(
    context: AssistantContext,
    chat: AiChatRecord,
    message: AiMessage,
  ): Promise<Response | undefined> {
    const verdict = await options.moderate?.({ message, chat });

    if (verdict === undefined || verdict.action === "allow") {
      return undefined;
    }

    await context.chats.moderation.record({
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

    return verdict.action === "block"
      ? problemResponse(
          dbError("forbidden", "The message was blocked.", {
            code: "AI_MODERATION_BLOCKED",
          }),
        )
      : undefined;
  }

  const historyOf = (path: readonly AiStoredMessage[]): UI_MESSAGE[] => {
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
  };

  async function turnOf(
    context: AssistantContext,
    chat: AiChatRecord,
    { model, downgrade }: ChosenModel,
    parentId: string,
    uiMessages: UI_MESSAGE[],
    continuationOf?: string,
  ): Promise<AssistantTurn<UI_MESSAGE>> {
    const { gateway } = gatewayOptions({
      userId: context.userId,
      ...tenantOf(chat),
      chatId: chat.id,
      feature: options.feature ?? "chat",
    });

    return {
      chat,
      model,
      ...(downgrade === undefined ? {} : { downgrade }),
      parentId,
      ...(continuationOf === undefined ? {} : { continuationOf }),
      uiMessages,
      messages: await convertToModelMessages(uiMessages, {
        ignoreIncompleteToolCalls: true,
      }),
      providerOptions: {
        gateway: downgradedGatewayOptions(gateway, downgrade),
      },
    };
  }

  /**
   * Continues the stored answer `messageId` with what `apply` changes on it: an
   * approval decision, or the output of a tool the caller runs.
   */
  async function continued(
    context: AssistantContext,
    { chatId, messageId: named, model: requested }: ContinuedTurn,
    apply: (stored: UIMessage, complete: boolean) => UIMessage | DbError,
  ): Promise<AssistantTurn<UI_MESSAGE> | Response> {
    const found = await context.chats.chats.get(chatId);

    if (!found.ok) {
      return problemResponse(found.error);
    }

    const chat = found.data;
    const model = await modelOf(context, chat, requested);

    if (model instanceof Response) {
      return model;
    }

    const chosen = await affordable(chat, model);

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

    return turnOf(
      context,
      chat,
      chosen,
      stored.parentId,
      // SAFETY: a stored message is the app's UI_MESSAGE; apply only changed the state of tool parts.
      [...historyOf(path.data.slice(0, -1)), next as UI_MESSAGE],
      stored.id,
    );
  }

  /** The 409 for a chat whose last answer still waits for an approval. */
  async function unsettled(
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

  async function prepare(
    value: unknown,
    context: AssistantContext,
    start: AssistantStartOptions = {},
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
      );
    }

    const chat = await chatOf(context, body, start.newChat);

    if (chat instanceof Response) {
      return chat;
    }

    if (start.requireSettled === true && chat.leafId !== undefined) {
      const waiting = await unsettled(context, chat.id);

      if (waiting) {
        return waiting;
      }
    }

    const model = await modelOf(context, chat, body.model);

    if (model instanceof Response) {
      return model;
    }

    const userMessage = fromUIMessage(body.message);
    const blocked = await moderated(context, chat, userMessage);

    if (blocked) {
      return blocked;
    }

    const chosen = await affordable(chat, model);

    if (chosen instanceof Response) {
      return chosen;
    }

    const appended = await context.chats.messages.appendUser({
      chatId: chat.id,
      message: userMessage,
      ...(body.trigger === undefined ? {} : { trigger: body.trigger }),
      ...(body.messageId === undefined ? {} : { messageId: body.messageId }),
      native: body.message,
    });

    if (!appended.ok) {
      return problemResponse(appended.error);
    }

    const parentId = appended.data.messageId;

    const path = await context.chats.messages.path({
      chatId: chat.id,
      leafId: parentId,
      native: true,
    });

    if (!path.ok) {
      return problemResponse(path.error);
    }

    return turnOf(context, chat, chosen, parentId, historyOf(path.data));
  }

  async function start(
    body: unknown,
    context: AssistantContext,
    startOptions: AssistantStartOptions = {},
  ): Promise<AssistantAnswer<UI_MESSAGE> | Response> {
    const turn = await prepare(body, context, startOptions);

    if (turn instanceof Response) {
      return turn;
    }

    const { signal } = startOptions;

    if (signal?.aborted === true) {
      return problemResponse(
        dbError("aborted", "The client left before the answer started."),
      );
    }

    const { chat, model, parentId, uiMessages } = turn;

    const streamId = newId();
    const assistantId = turn.continuationOf ?? newId();

    const claim = await context.chats.runs.claim({
      chatId: chat.id,
      streamId,
      model,
      messageId: assistantId,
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

    const runId = claim.data.runId;
    const abort = new AbortController();

    signal?.addEventListener(
      "abort",
      () => {
        abort.abort(signal.reason);
      },
      { once: true },
    );

    const release = (status: AiRunStatus, usage?: AiUsage, error?: string) =>
      context.chats.runs.release({
        chatId: chat.id,
        streamId,
        ...runRelease(status, usage, error),
      });

    if (context.actor !== undefined && runId !== undefined) {
      const recorded = await context.chats.runs.update({
        runId,
        patch: { actorKind: context.actor.kind, actorId: context.actor.id },
      });

      if (!recorded.ok) {
        await release("failed", undefined, recorded.error.message);

        return problemResponse(recorded.error);
      }
    }

    const runArgs: AssistantRunOptions<UI_MESSAGE> = {
      chat,
      model,
      ...(turn.downgrade === undefined ? {} : { downgrade: turn.downgrade }),
      messages: turn.messages,
      uiMessages,
      abortSignal: abort.signal,
      providerOptions: turn.providerOptions,
      ...(options.toolApprovalSecret === undefined
        ? {}
        : { toolApprovalSecret: options.toolApprovalSecret }),
      ...(turn.continuationOf === undefined
        ? {}
        : { continuationOf: turn.continuationOf }),
      ...(startOptions.clientTools === undefined
        ? {}
        : { clientTools: startOptions.clientTools }),
      ...(startOptions.caller === undefined
        ? {}
        : { caller: startOptions.caller }),
      context,
    };

    let result: AssistantRunResult;

    try {
      result = await options.run(runArgs);
    } catch (cause) {
      await release("failed", undefined, String(cause));

      const mapped = aiErrorToDbError(cause);

      return problemResponse(
        mapped.kind === "unexpected"
          ? dbError("unexpected", "The answer could not be started.", {
              code: "AI_CHAT_RUN_FAILED",
            })
          : mapped,
      );
    }

    let finished: Promise<AssistantFinish<UI_MESSAGE>> | undefined;
    let streamError: unknown;

    const onEnd: UIMessageStreamOnEndCallback<UI_MESSAGE> = (event) => {
      const responseMessage =
        options.parts?.compact?.(event.responseMessage) ??
        event.responseMessage;

      const ending = (async () => {
        const stopped = event.isAborted || abort.signal.aborted;
        const { outcome } = event;

        // A stream that failed after it started still ends with a message.
        const failed =
          !stopped &&
          (outcome.status === "failed" || event.finishReason === "error");

        const failure = failed
          ? errorText(
              outcome.status === "failed" && outcome.error !== undefined
                ? outcome.error
                : streamError,
            )
          : undefined;

        const status: AiRunStatus = stopped
          ? "cancelled"
          : failed
            ? "failed"
            : "completed";

        const saved = await context.chats.messages.saveAssistant({
          chatId: chat.id,
          message: fromUIMessage(responseMessage),
          options: {
            parentId,
            status: stopped ? "aborted" : failed ? "error" : "complete",
            model,
            format: AI_SDK_UI_FORMAT,
            native: responseMessage,
            runId,
          },
        });

        const usage = usageOf({
          usage: await settled(result.usage),
          finalStep: await settled(result.finalStep),
        });

        await release(
          saved.ok ? status : "failed",
          usage,
          saved.ok ? failure : saved.error.message,
        );

        if (
          usage.costMicroUsd === undefined &&
          usage.generationId !== undefined &&
          options.enqueueCostBackfill
        ) {
          await options.enqueueCostBackfill({
            generationId: usage.generationId,
            ...tenantOf(chat),
          });
        }

        const finish: AssistantFinish<UI_MESSAGE> = {
          chat,
          message: responseMessage,
          status,
          model,
          ...(turn.downgrade === undefined
            ? {}
            : { downgrade: turn.downgrade }),
          usage,
          context,
        };

        await options.onFinish?.(finish);

        return finish;
      })();

      finished = ending;

      return ending.then(() => undefined);
    };

    const extra =
      typeof options.stream === "function"
        ? options.stream(runArgs)
        : (options.stream ?? {});

    const streamOptions = {
      ...extra,
      originalMessages: uiMessages,
      generateMessageId: () => assistantId,
      onEnd,
      onError: (error: unknown) => {
        streamError ??= error;

        return (options.onError ?? aiErrorMessage)(error);
      },
    };

    const chunks = uiChunksOf(result, streamOptions);

    if (chunks === undefined) {
      await release("failed", undefined, "The run returned no stream.");

      return problemResponse(
        dbError("unexpected", "The answer could not be started.", {
          code: "AI_CHAT_RUN_FAILED",
        }),
      );
    }

    const [live, copy] = chunks.tee();

    const persisted = writeToStore(
      options.streams,
      streamId,
      copy.pipeThrough(new JsonToSseTransformStream()),
      {
        owner: chat.ownerId,
        ...(chat.organizationId === undefined
          ? {}
          : { tenant: chat.organizationId }),
        kind: "chat",
        ...(options.streamTtl === undefined ? {} : { ttl: options.streamTtl }),
        onCancel: () => {
          abort.abort();
        },
      },
    );

    context.waitUntil?.(
      (async () => {
        await persisted;
        await finished;
      })(),
    );

    return {
      chat,
      model,
      runId,
      messageId: assistantId,
      continues:
        turn.continuationOf === undefined ? undefined : uiMessages.at(-1),
      chunks: live,
      finished: async () => finished,
    };
  }

  async function respond(
    request: Request,
    context: AssistantContext,
  ): Promise<Response> {
    const answer = await start(await getJson(request), context);

    return answer instanceof Response
      ? answer
      : sse(answer.chunks.pipeThrough(new JsonToSseTransformStream()));
  }

  async function resume(
    chatId: string,
    context: AssistantContext,
    resumeOptions: {
      readonly fromIdx?: number;
      readonly signal?: AbortSignal;
    } = {},
  ): Promise<Response> {
    const chat = await context.chats.chats.get(chatId);

    if (!chat.ok) {
      return chat.error.kind === "not_found"
        ? new Response(null, { status: 204 })
        : problemResponse(chat.error);
    }

    const { activeStreamId } = chat.data;

    if (activeStreamId === undefined) {
      return new Response(null, { status: 204 });
    }

    const stream = await resumeFromStore(options.streams, activeStreamId, {
      ...(resumeOptions.fromIdx === undefined
        ? {}
        : { fromIdx: resumeOptions.fromIdx }),
      ...(resumeOptions.signal === undefined
        ? {}
        : { signal: resumeOptions.signal }),
    });

    if (!stream.ok) {
      return problemResponse(stream.error);
    }

    return stream.data === undefined
      ? new Response(null, { status: 204 })
      : sse(stream.data);
  }

  async function stop(
    chatId: string,
    context: AssistantContext,
  ): Promise<Response> {
    const stopped = await context.chats.runs.stop(chatId);

    if (!stopped.ok) {
      return problemResponse(stopped.error);
    }

    return new Response(null, { status: 204 });
  }

  return {
    respond,
    start,
    prepare: (body, context) => prepare(body, context),
    resume,
    stop,
  };
}
