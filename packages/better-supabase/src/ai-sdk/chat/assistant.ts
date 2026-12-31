import type {
  TextStreamPart,
  ToolSet,
  UIMessage,
  UIMessageChunk,
  UIMessageStreamOnEndCallback,
} from "ai";

import { JsonToSseTransformStream, toUIMessageStream } from "ai";

import type { AiRunStatus } from "../../blocks/ai-chat/ai-chat.ts";
import type { AiUsage } from "../usage.ts";
import type {
  Assistant,
  AssistantAnswer,
  AssistantContext,
  AssistantFinish,
  AssistantMessageMetadata,
  AssistantOptions,
  AssistantRunOptions,
  AssistantRunResult,
  AssistantStartOptions,
  AssistantStreamOptions,
  UIStreamOptions,
} from "./assistant-types.ts";

import { errorText } from "../../core/error-text.ts";
import { dbError } from "../../core/errors.ts";
import { problemResponse } from "../../core/problem.ts";
import { resumeFromStore, writeToStore } from "../../streams/tee.ts";
import { aiErrorMessage, aiErrorToDbError } from "../errors.ts";
import { getJson, sse } from "../http.ts";
import { AI_SDK_UI_FORMAT, fromUIMessage } from "../messages.ts";
import { emitTurnTiming, roundTimingMs } from "../turn-timing.ts";
import { runRelease, usageOf } from "../usage.ts";
import { assistantTurns, tenantOf } from "./assistant-turn.ts";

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
  const { prepare, releaseRun, releaseClaim } = assistantTurns(options);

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
      ...(turn.toolOrder === undefined ? {} : { toolOrder: turn.toolOrder }),
      ...(turn.tools === undefined ? {} : { tools: turn.tools }),
      ...(turn.promptCache === undefined
        ? {}
        : { promptCache: turn.promptCache }),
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

        const saveStartedAt = performance.now();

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

        emitTurnTiming(options.onTurnTiming, {
          phase: "save",
          durationMs: roundTimingMs(performance.now() - saveStartedAt),
          ok: saved.ok,
          chatId: chat.id,
          streamId,
          ...(runId === undefined ? {} : { runId }),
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
