import type {
  ModelMessage,
  TextStreamPart,
  ToolSet,
  UIMessage,
  UIMessageChunk,
  UIMessageStreamOnEndCallback,
} from "ai";

import {
  convertToModelMessages,
  isToolUIPart,
  JsonToSseTransformStream,
  safeValidateUIMessages,
  toUIMessageStream,
} from "ai";

import type {
  AiChatRecord,
  AiRunRelease,
  AiRunStatus,
} from "../../blocks/ai-chat/ai-chat.ts";
import type { AiMessage } from "../../blocks/ai-chat/message.ts";
import type {
  AiDisplacedRun,
  AiStoredMessage,
} from "../../blocks/ai-chat/records.ts";
import type { DbError } from "../../core/errors.ts";
import type { GatewayModelDowngrade } from "../gateway-budget.ts";
import type { AiUsage } from "../gateway.ts";
import type {
  Assistant,
  AssistantAnswer,
  AssistantContext,
  AssistantFinish,
  AssistantMessageMetadata,
  AssistantOptions,
  AssistantPrepareOptions,
  AssistantRequestBody,
  AssistantRunOptions,
  AssistantRunResult,
  AssistantStartOptions,
  AssistantStoreWrite,
  AssistantStreamOptions,
  AssistantTurn,
  UIStreamOptions,
} from "./assistant-types.ts";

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

/** The chat's answer, held by one turn. */
interface RunClaim {
  readonly streamId: string;
  readonly runId: string | undefined;
  readonly messageId: string;
  readonly displaced: AiDisplacedRun | undefined;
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

  async function moderated(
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

  const releaseRun = async (
    context: AssistantContext,
    chatId: string,
    streamId: string,
    release: AiRunRelease,
  ): Promise<void> => {
    const released = await context.chats.runs.release({
      chatId,
      streamId,
      ...release,
    });

    if (!released.ok) {
      reportStoreError(released.error, "release");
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

  /**
   * Claims the chat's answer for one turn and records who asked on the run.
   * Called after every check and before the first write to the chat's messages,
   * so a busy chat keeps them as they were.
   */
  async function claimRun(
    context: AssistantContext,
    chat: AiChatRecord,
    model: string,
    continuationOf: string | undefined,
    engine: string | undefined,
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
        await releaseClaim(
          context,
          chat.id,
          streamId,
          "failed",
          recorded.error.message,
        );

        return problemResponse(recorded.error);
      }
    }

    return { streamId, runId, messageId, displaced: claim.data.displaced };
  }

  async function turnOf(
    context: AssistantContext,
    chat: AiChatRecord,
    { model, downgrade }: ChosenModel,
    claim: RunClaim,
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

    let messages: ModelMessage[];

    try {
      const tools =
        typeof options.tools === "function"
          ? await options.tools({ chat, context })
          : options.tools;

      messages = await convertToModelMessages(uiMessages, {
        ignoreIncompleteToolCalls: true,
        ...(tools === undefined ? {} : { tools }),
      });
    } catch (cause) {
      await releaseClaim(
        context,
        chat.id,
        claim.streamId,
        "failed",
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
    engine: string | undefined,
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

    return turnOf(
      context,
      chat,
      chosen,
      claim,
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

    return turnOf(context, chat, chosen, claim, parentId, historyOf(path.data));
  }

  async function start(
    body: unknown,
    context: AssistantContext,
    startOptions: AssistantStartOptions = {},
  ): Promise<AssistantAnswer<UI_MESSAGE> | Response> {
    const { signal } = startOptions;

    const left = (): Response =>
      problemResponse(
        dbError("aborted", "The client left before the answer started."),
      );

    // Read through a function: the signal can fire during any await below.
    const aborted = (): boolean => signal?.aborted === true;

    if (aborted()) {
      return left();
    }

    const turn = await prepare(body, context, startOptions);

    if (turn instanceof Response) {
      return turn;
    }

    const { chat, model, parentId, uiMessages, streamId, runId } = turn;
    const assistantId = turn.messageId;

    if (aborted()) {
      await releaseClaim(context, chat.id, streamId, "cancelled");

      return left();
    }

    const abort = new AbortController();

    signal?.addEventListener(
      "abort",
      () => {
        abort.abort(signal.reason);
      },
      { once: true },
    );

    const release = (
      status: AiRunStatus,
      usage?: AiUsage,
      error?: string,
    ): Promise<void> =>
      releaseRun(context, chat.id, streamId, runRelease(status, usage, error));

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
          steps: await settled(result.steps),
        });

        await release(
          saved.ok ? status : "failed",
          usage,
          saved.ok ? failure : saved.error.message,
        );

        if (
          usage.costMicroUsd === undefined &&
          usage.generationIds.length > 0 &&
          options.enqueueCostBackfill
        ) {
          await options.enqueueCostBackfill({
            generationIds: usage.generationIds,
            ...(runId === undefined ? {} : { runId }),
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
    prepare: (body, context, prepareOptions) =>
      prepare(body, context, {}, prepareOptions),
    resume,
    stop,
  };
}
