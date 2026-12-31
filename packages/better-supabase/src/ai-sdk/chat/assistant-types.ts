import type {
  FinishReason,
  LanguageModelUsage,
  ModelMessage,
  safeValidateUIMessages,
  TextStreamPart,
  ToolSet,
  UIMessage,
  UIMessageChunk,
  UIMessageStreamOnEndCallback,
  UIMessageStreamOptions,
} from "ai";

import type {
  AiChat,
  AiChatRecord,
  AiModerationAction,
  AiRunStatus,
  AiUserMessageTrigger,
} from "../../blocks/ai-chat/ai-chat.ts";
import type { AiMessage } from "../../blocks/ai-chat/message.ts";
import type { AiDisplacedRun } from "../../blocks/ai-chat/records.ts";
import type { AiRunActorKind } from "../../blocks/ai-chat/run-evidence.ts";
import type { DbError } from "../../core/errors.ts";
import type { StreamStore } from "../../streams/store.ts";
import type { CostBackfillPayload } from "../cost-backfill.ts";
import type {
  GatewayBudget,
  GatewayModelDowngrade,
} from "../gateway-budget.ts";
import type { GatewayOptions } from "../gateway-options.ts";
import type { PromptCache, ResolvedPromptCache } from "../prompt-cache.ts";
import type { TurnTimingHook } from "../turn-timing.ts";
import type { AiUsage, UsageStep } from "../usage.ts";
import type { AssistantContinuation } from "./continuation.ts";
import type { AssistantSummaryOptions } from "./history.ts";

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
   * The pinned tool order of the assistant's `promptCache`. Pass it to
   * `streamText` or the agent as `toolOrder`.
   */
  readonly toolOrder?: readonly string[];
  /**
   * The resolved `tools` option, with the cache marker applied when
   * `promptCache.markers` and `toolOrder` are active.
   */
  readonly tools?: ToolSet;
  /**
   * The resolved prompt cache configuration for this turn, ready to pass to
   * `systemMessages` or `markTools`.
   */
  readonly promptCache?: ResolvedPromptCache;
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
export interface UIStreamOptions<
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
 * it has no `steps`, so the gateway's cost and generation ids stay unknown.
 */
export interface AssistantRunResult {
  /** The full stream; the assistant turns it into UI message chunks. */
  readonly stream?: ReadableStream<TextStreamPart<ToolSet>>;
  /** The usage of every step together. */
  readonly usage?: PromiseLike<LanguageModelUsage>;
  /**
   * Every step. Each one's `providerMetadata` carries the gateway's cost and
   * generation id of that step, and the run keeps their sum.
   */
  readonly steps?: PromiseLike<readonly UsageStep[]>;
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

/**
 * A write `onStoreError` reports: the run's release, a moderation record or the
 * chat's summary.
 */
export type AssistantStoreWrite = "release" | "moderation" | "summary";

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
   * The tools of the answers, or a function that builds them for a chat. The
   * stored history is converted to model messages with them, so a tool's
   * `toModelOutput` applies to a stored result as it did when the tool ran.
   * Without them a stored result reaches the model as its JSON.
   */
  readonly tools?:
    | ToolSet
    | ((input: {
        readonly chat: AiChatRecord;
        readonly context: AssistantContext;
      }) => ToolSet | PromiseLike<ToolSet>);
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
  /**
   * Checks the user's message; `block` answers 403, others are recorded. A
   * verdict that can't be recorded stops the turn with the database's error.
   */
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
   * Called when a write fails whose error the response can't carry: the release
   * of a run, after which the chat stays claimed until the claim goes stale, or
   * the moderation record of a message that is blocked anyway. It only
   * observes; a throw is dropped.
   */
  readonly onStoreError?: (error: DbError, write: AssistantStoreWrite) => void;
  /**
   * Observes the duration of each turn storage phase (`prepare`, `claim`,
   * `save`, `release`). It only observes; a throw is dropped.
   */
  readonly onTurnTiming?: TurnTimingHook;
  /**
   * What the stream is kept for: seconds or a Postgres interval. Defaults to
   * one day.
   */
  readonly streamTtl?: number | string;
  /** The `feature` tag of the gateway options. Defaults to `chat`. */
  readonly feature?: string;
  /**
   * Prompt caching for the answers: the gateway's `caching` and a `sessionId`
   * made from the chat id go into `providerOptions`, `toolOrder` reaches `run`
   * as `args.toolOrder`, and `markers` applies cache markers to `args.tools`
   * (when `tools` is configured) and exposes `args.promptCache` for
   * `systemMessages` and `markTools`.
   */
  readonly promptCache?: PromptCache;
  /**
   * Summarizes a long history once it passes a threshold and keeps the summary
   * on the chat, so the prompt's first bytes stay the same between summaries.
   * The chat block needs a service transport and the chats table its `summary`
   * columns.
   */
  readonly summary?: AssistantSummaryOptions<UI_MESSAGE>;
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

/** What `prepare` takes beside the request body. */
export interface AssistantPrepareOptions {
  /** The engine recorded on the claimed run. Defaults to `ai-sdk`. */
  readonly engine?: string;
}

/**
 * A checked, claimed and stored user turn, ready for a model: what `prepare`
 * returns. The turn holds the chat's answer (`runs.claim`), so whoever gets one
 * writes the answer under `streamId` or ends the claim with `runs.release`.
 */
export interface AssistantTurn<UI_MESSAGE extends UIMessage = UIMessage> {
  readonly chat: AiChatRecord;
  /** The claimed stream the answer is written to. */
  readonly streamId: string;
  /** The `ai_runs` row of the claim. */
  readonly runId: string | undefined;
  /** The id the answer is stored under: `continuationOf`, or a new one. */
  readonly messageId: string;
  /**
   * The run the claim took the chat over from, when that run had not ended. The
   * database cancelled its stream; a caller that can reach the run's engine
   * ends it there too.
   */
  readonly displaced?: AiDisplacedRun;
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
  /**
   * The history as model messages. With a stored summary (`summary`) the first
   * one is the summary and the messages it covers are left out.
   */
  readonly messages: ModelMessage[];
  /** Spend attribution for the AI Gateway (`gatewayOptions`). */
  readonly providerOptions: { readonly gateway: GatewayOptions };
  /** The pinned tool order of the assistant's `promptCache`. */
  readonly toolOrder?: readonly string[];
  /**
   * The resolved `tools`, marked with `markTools` when `promptCache.markers` is
   * active.
   */
  readonly tools?: ToolSet;
  /** The resolved `promptCache` for this turn. */
  readonly promptCache?: ResolvedPromptCache;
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
   * moderates, checks the quota, claims the chat's answer, stores the user's
   * message and loads the history. The claim comes before the message, so a
   * chat that is busy (409 `AI_CHAT_BUSY`) keeps its messages as they were.
   * Returns a problem response when one of them fails; the claim is released
   * when a later step does. The caller of a returned turn holds the claim.
   */
  prepare(
    body: unknown,
    context: AssistantContext,
    options?: AssistantPrepareOptions,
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
