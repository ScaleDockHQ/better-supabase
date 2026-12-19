import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { UIMessage, UIMessageChunk } from "ai";

import {
  createModelCallToUIChunkTransform,
  normalizeUIMessageStreamParts,
} from "@ai-sdk/workflow";
import { createUIMessageStreamResponse } from "ai";
import { getRun } from "workflow/api";

import { isRecord } from "../../core/block-helpers.ts";
import { STREAM_TAIL_INDEX_HEADER } from "../../workflow-sdk/runs.ts";
import { sse } from "../http.ts";

/**
 * Whether `part` is already a UI chunk that `@ai-sdk/workflow`'s
 * `createModelCallToUIChunkTransform` rejects (`data-*` and `message-metadata`,
 * vercel/ai#24978, vercel/ai#25873).
 */
export function isDirectUIChunk(part: unknown): part is UIMessageChunk {
  if (!isRecord(part) || typeof part["type"] !== "string") {
    return false;
  }

  return (
    (part["type"] === "message-metadata" && "messageMetadata" in part) ||
    (part["type"].startsWith("data-") && "data" in part)
  );
}

/**
 * Shared model-call-to-UI-chunk transform that lets `data-*` and
 * `message-metadata` chunks pass through in exact stream order without hitting
 * `createModelCallToUIChunkTransform`, which rejects them.
 */
export function createWorkflowToUIChunkTransform(
  options?: Parameters<typeof createModelCallToUIChunkTransform>[0],
): TransformStream<ModelCallStreamPart, UIMessageChunk> {
  let inner: TransformStream<ModelCallStreamPart, UIMessageChunk> | undefined;
  let innerWriter: WritableStreamDefaultWriter<ModelCallStreamPart> | undefined;
  let pumpPromise: Promise<void> | undefined;
  let pumpError: Error | undefined;

  let outerController:
    | TransformStreamDefaultController<UIMessageChunk>
    | undefined;

  const ensureInner = (): WritableStreamDefaultWriter<ModelCallStreamPart> => {
    if (innerWriter !== undefined) {
      return innerWriter;
    }

    inner = createModelCallToUIChunkTransform(options);
    innerWriter = inner.writable.getWriter();

    const innerReader = inner.readable.getReader();

    pumpPromise = (async () => {
      try {
        for (;;) {
          const next = await innerReader.read();

          if (next.done) {
            return;
          }

          outerController?.enqueue(next.value);
        }
      } catch (error) {
        pumpError = error instanceof Error ? error : new Error(String(error));
      } finally {
        innerReader.releaseLock();
      }
    })();

    return innerWriter;
  };

  return new TransformStream<ModelCallStreamPart, UIMessageChunk>({
    start(controller) {
      outerController = controller;
    },
    async transform(part, controller) {
      if (isDirectUIChunk(part)) {
        if (inner !== undefined) {
          // Let microtasks draining `inner.readable` enqueue before this direct chunk.
          await new Promise((resolve) => {
            setTimeout(resolve, 0);
          });

          if (pumpError !== undefined) {
            throw pumpError;
          }
        }

        controller.enqueue(part);

        return;
      }

      const writer = ensureInner();

      await writer.write(part);

      if (pumpError !== undefined) {
        throw pumpError;
      }
    },
    async flush() {
      if (innerWriter !== undefined) {
        await innerWriter.close();
        await pumpPromise;

        if (pumpError !== undefined) {
          throw pumpError;
        }
      }
    },
  });
}

/** The response header that names the workflow run. */
export const WORKFLOW_RUN_ID_HEADER = "x-workflow-run-id";

function namespaceOf(streamId: string | undefined): { namespace?: string } {
  return streamId === undefined ? {} : { namespace: streamId };
}

function streamOf<T>(iterable: AsyncIterable<T>): ReadableStream<T> {
  const iterator = iterable[Symbol.asyncIterator]();

  return new ReadableStream<T>({
    async pull(controller) {
      const next = await iterator.next();

      if (next.done === true) {
        controller.close();
      } else {
        controller.enqueue(next.value);
      }
    },
    async cancel(reason) {
      await iterator.return?.(reason);
    },
  });
}

async function* chunksOf(
  stream: ReadableStream<UIMessageChunk>,
  signal?: AbortSignal,
): AsyncGenerator<UIMessageChunk> {
  const reader = stream.getReader();

  // getReadable takes no signal: cancelling the reader closes the World's stream.
  const cancel = (): void => {
    reader.cancel(signal?.reason).catch(() => undefined);
  };

  if (signal?.aborted === true) {
    cancel();
  } else {
    signal?.addEventListener("abort", cancel, { once: true });
  }

  try {
    for (;;) {
      const next = await reader.read();

      if (next.done) {
        return;
      }

      yield next.value;
    }
  } finally {
    signal?.removeEventListener("abort", cancel);
    reader.releaseLock();
  }
}

/**
 * The chunks a resume sends: the normalized stream from `uiStartIndex` on.
 * `normalizeUIMessageStreamParts` runs over the whole stream, so it knows the
 * parts the client already holds and adds no `*-start` for them. A chunk the
 * normalizer adds goes with the chunk that follows it.
 *
 * @yields {UIMessageChunk} The normalized chunks from `uiStartIndex` on.
 */
async function* fromIndex(
  normalized: AsyncIterable<UIMessageChunk>,
  positions: WeakMap<UIMessageChunk, number>,
  uiStartIndex: number,
): AsyncGenerator<UIMessageChunk> {
  let added: UIMessageChunk[] = [];

  for await (const chunk of normalized) {
    const position = positions.get(chunk);

    if (position === undefined) {
      added.push(chunk);
    } else {
      if (position >= uiStartIndex) {
        yield* added;
        yield chunk;
      }

      added = [];
    }
  }

  yield* added;
}

async function* numbered(
  chunks: AsyncIterable<UIMessageChunk>,
  positions: WeakMap<UIMessageChunk, number>,
): AsyncGenerator<UIMessageChunk> {
  let position = 0;

  for await (const chunk of chunks) {
    positions.set(chunk, position);
    position += 1;
    yield chunk;
  }
}

/**
 * The text a client gets for an error when the caller passes no `onError`. ai
 * 7.1's `toUIMessageChunk` defaults its `onError` to this text, so that
 * server-side error details don't reach the client, and `@ai-sdk/workflow`
 * 2.0.123 sends it through that default. `ai` doesn't export the text.
 */
const DEFAULT_ERROR_TEXT = "An error occurred.";

/**
 * Replaces the error of every part that carries one, a run's error, a tool's
 * error and an invalid tool call, with the text `onError` returns for it.
 */
function errorsAsText(
  onError: (error: unknown) => string,
): TransformStream<ModelCallStreamPart, ModelCallStreamPart> {
  return new TransformStream<ModelCallStreamPart, ModelCallStreamPart>({
    transform(part, controller) {
      const carries =
        part.type === "error" ||
        part.type === "tool-error" ||
        (part.type === "tool-call" && part.invalid === true);

      controller.enqueue(
        carries ? { ...part, error: onError(part.error) } : part,
      );
    },
  });
}

/**
 * Options for extracting the UI chunks `createModelCallToUIChunkTransform`
 * emits for an in-memory prefix of model-call parts before the stream closes.
 */
export interface PreFlushUIChunksOptions {
  /** Maps errors before the transform runs. Defaults to masking errors. */
  readonly onError?: (error: unknown) => string;
  /** Whether to emit source parts. Defaults to `true`. */
  readonly sendSources?: boolean;
}

function chunkOptionsOf(sendSources?: boolean): {
  readonly sendSources: boolean;
} {
  return { sendSources: sendSources ?? true };
}

function transformOptionsOf(sendSources?: boolean): {
  readonly uiStartIndex: number;
  readonly onError: (error: unknown) => string;
  readonly sendSources: boolean;
} {
  return { ...chunkOptionsOf(sendSources), uiStartIndex: 0, onError: String };
}

async function collectPreFlushUIChunks(
  parts: AsyncIterable<ModelCallStreamPart> | readonly ModelCallStreamPart[],
  transformOptions: ReturnType<typeof chunkOptionsOf>,
  errorMapper?: (error: unknown) => string,
): Promise<UIMessageChunk[]> {
  if (Array.isArray(parts) && parts.length === 0) {
    return [];
  }

  const transform = createWorkflowToUIChunkTransform(transformOptions);

  const reader = transform.readable.getReader();
  const writer = transform.writable.getWriter();
  const emitted: UIMessageChunk[] = [];

  const collecting = (async () => {
    for (;;) {
      const next = await reader.read();

      if (next.done) {
        return;
      }

      emitted.push(next.value);
    }
  })();

  try {
    for await (const part of parts) {
      const carries =
        errorMapper !== undefined &&
        (part.type === "error" ||
          part.type === "tool-error" ||
          (part.type === "tool-call" && part.invalid === true));

      await writer.write(
        carries ? { ...part, error: errorMapper(part.error) } : part,
      );
    }

    await new Promise((resolve) => {
      setTimeout(resolve, 0);
    });

    return [...emitted];
  } finally {
    await writer.abort().catch(() => undefined);
    await collecting.catch(() => undefined);
  }
}

/**
 * The UI chunks `createModelCallToUIChunkTransform` emits for `parts` before
 * the stream closes: `start`, `start-step` and the chunks of each part, without
 * end-of-stream flush chunks (`finish-step`, `finish` and withheld error
 * parts). Callers that already hold the raw parts in memory can use this
 * directly without rereading the World stream.
 */
export async function preFlushUIChunks(
  parts: readonly ModelCallStreamPart[],
  options: PreFlushUIChunksOptions = {},
): Promise<UIMessageChunk[]> {
  return collectPreFlushUIChunks(
    parts,
    transformOptionsOf(options.sendSources),
    options.onError ?? (() => DEFAULT_ERROR_TEXT),
  );
}

/**
 * Counts the pre-flush UI chunks `createModelCallToUIChunkTransform` emits for
 * `parts`, which is the `uiStartIndex` a client resumes from.
 */
export async function preFlushUIChunkCount(
  parts: readonly ModelCallStreamPart[],
  options: PreFlushUIChunksOptions = {},
): Promise<number> {
  return (await preFlushUIChunks(parts, options)).length;
}

/**
 * A segment's World stream as UI chunks from `uiStartIndex`, with the answer's
 * id on `start`. `onError` turns each error the run wrote into the text the
 * client gets, before `createModelCallToUIChunkTransform` sees it, so it is
 * called with the error as the World returns it, once per error, whichever
 * `@ai-sdk/workflow` release is installed. Without it the client gets
 * `DEFAULT_ERROR_TEXT`.
 */
export function segmentChunks(
  workflowRunId: string,
  streamId: string | undefined,
  messageId: string | undefined,
  uiStartIndex: number,
  signal?: AbortSignal,
  onError?: (error: unknown) => string,
  sendSources?: boolean,
): ReadableStream<UIMessageChunk> {
  const parts = getRun(workflowRunId).getReadable<ModelCallStreamPart>(
    namespaceOf(streamId),
  );

  const chunks = parts
    .pipeThrough(errorsAsText(onError ?? (() => DEFAULT_ERROR_TEXT)))
    .pipeThrough(
      createWorkflowToUIChunkTransform(transformOptionsOf(sendSources)),
    )
    .pipeThrough(
      new TransformStream<UIMessageChunk, UIMessageChunk>({
        transform(chunk, controller) {
          controller.enqueue(
            chunk.type === "start" && messageId !== undefined
              ? { ...chunk, messageId }
              : chunk,
          );
        },
      }),
    );

  const positions = new WeakMap<UIMessageChunk, number>();

  return streamOf(
    fromIndex(
      normalizeUIMessageStreamParts(
        numbered(chunksOf(chunks, signal), positions),
      ),
      positions,
      uiStartIndex,
    ),
  );
}

/** `stream` once its first chunk arrives, or `undefined` when reading it fails. */
export async function opened<T>(
  stream: ReadableStream<T>,
): Promise<ReadableStream<T> | undefined> {
  const reader = stream.getReader();
  let first: ReadableStreamReadResult<T>;

  try {
    first = await reader.read();
  } catch {
    return undefined;
  }

  let pending: ReadableStreamReadResult<T> | undefined = first;

  return new ReadableStream<T>({
    async pull(controller) {
      const next = pending ?? (await reader.read());
      pending = undefined;

      if (next.done) {
        controller.close();
      } else {
        controller.enqueue(next.value);
      }
    },
    async cancel(reason) {
      await reader.cancel(reason);
    },
  });
}

export function runSse(
  stream: ReadableStream<string>,
  workflowRunId?: string,
  tailIndex?: number,
): Response {
  return sse(stream, {
    ...(workflowRunId === undefined
      ? {}
      : { [WORKFLOW_RUN_ID_HEADER]: workflowRunId }),
    ...(tailIndex === undefined
      ? {}
      : { [STREAM_TAIL_INDEX_HEADER]: String(tailIndex) }),
  });
}

/**
 * How many UI chunks `createModelCallToUIChunkTransform` makes from `parts`
 * before the stream ends: `start`, `start-step` and the chunks of each part,
 * without what the transform sends only once its input ends (`finish-step`,
 * `finish` and any parts it withholds until then). A live client holds exactly
 * these while the run is still writing.
 */
async function chunksBeforeEnd(
  parts: ReadableStream<ModelCallStreamPart>,
  sendSources?: boolean,
): Promise<number> {
  return (
    await collectPreFlushUIChunks(
      streamAsync(parts),
      chunkOptionsOf(sendSources),
    )
  ).length;
}

/**
 * The index of the newest UI chunk a segment holds, or -1 when it holds none.
 * The World counts raw parts, and one part can make several UI chunks, so the
 * raw prefix is converted. The chunks the transform adds when a stream ends are
 * not counted: while the run writes, a client holds the chunks up to this
 * index, and once the stream ends, `finish-step` and `finish` follow it.
 * `undefined` when the stream can't be read.
 */
export async function uiTailIndex(
  workflowRunId: string,
  streamId: string | undefined,
  sendSources?: boolean,
): Promise<number | undefined> {
  try {
    const raw = getRun(workflowRunId).getReadable<ModelCallStreamPart>(
      namespaceOf(streamId),
    );

    const rawTail = await raw.getTailIndex();

    if (rawTail < 0) {
      return -1;
    }

    const reader = raw.getReader();
    let seen = 0;

    const prefix = new ReadableStream<ModelCallStreamPart>({
      async pull(controller) {
        if (seen > rawTail) {
          controller.close();
          await reader.cancel().catch(() => undefined);

          return;
        }

        const next = await reader.read();

        if (next.done) {
          controller.close();
        } else {
          seen += 1;
          controller.enqueue(next.value);
        }
      },
    });

    return (await chunksBeforeEnd(prefix, sendSources)) - 1;
  } catch {
    return undefined;
  }
}

async function* streamAsync<T>(stream: ReadableStream<T>): AsyncGenerator<T> {
  const reader = stream.getReader();

  try {
    for (;;) {
      const next = await reader.read();

      if (next.done) {
        return;
      }

      yield next.value;
    }
  } finally {
    reader.releaseLock();
  }
}

/** The metadata type of a UI message, as `start` and `finish` chunks carry it. */
type MetadataOf<UI_MESSAGE extends UIMessage> = UI_MESSAGE["metadata"];

export interface ResumeUIStreamOptions<
  UI_MESSAGE extends UIMessage = UIMessage,
> {
  /** The run's named stream (`getWritable({ namespace })`). */
  readonly namespace?: string;
  /**
   * The UI chunk to start from, in the positions the tail header reports: a
   * client that reconnects passes the index after the last chunk it read. A
   * negative value counts back from the newest UI chunk.
   */
  readonly startIndex?: number;
  /** The answer's message id, set on the `start` chunk. */
  readonly messageId?: string;
  readonly headers?: Readonly<Record<string, string>>;
  /**
   * The status for a run whose stream can't be read, such as one that no longer
   * exists. Defaults to 204, which `useChat` reads as nothing to resume.
   */
  readonly missingStatus?: number;
  /** Cancels the World's stream when the client leaves. */
  readonly signal?: AbortSignal;
  /**
   * The message metadata to send with a chunk, as in `toUIMessageStream`:
   * called for every chunk the resumed stream sends, the value goes on a
   * `start` or `finish` chunk, and after any other chunk it is sent as a
   * `message-metadata` chunk. `undefined` sends none.
   */
  readonly messageMetadata?: (options: {
    readonly part: UIMessageChunk;
  }) => MetadataOf<UI_MESSAGE> | undefined;
  /**
   * The text the client sees for an error. It is called once with each error
   * the run wrote to its stream, as the World returns it: a run's error, a
   * tool's error and an invalid tool call. Its return value is the `errorText`
   * of the `error`, `tool-output-error` or `tool-input-error` chunk, whichever
   * `@ai-sdk/workflow` release is installed. It is also called when reading the
   * World's stream fails, which then ends the stream with an `error` chunk.
   * Without it, error text is masked: every error the run wrote reaches the
   * client as "An error occurred.", the AI SDK's own default, and a read
   * failure aborts the response body. Raw error text reaches a client only when
   * `onError` returns it.
   */
  readonly onError?: (error: unknown) => string;
  /**
   * Sends an SSE comment every `keepAliveMs` while the stream is idle, and one
   * at once, through `createUIMessageStreamResponse`. The AI SDK's parser skips
   * comments.
   */
  readonly keepAliveMs?: number;
  /**
   * Whether source parts are emitted by `createModelCallToUIChunkTransform`.
   * Defaults to `true` so citations stay visible; set explicitly to match the
   * live stream when a surface hides sources.
   */
  readonly sendSources?: boolean;
}

/**
 * The resumed chunks with the options applied: message metadata, mapped error
 * texts, a read failure as an `error` chunk, and a closing `finish` chunk when
 * the stream ends before it sent anything, such as a client that resumes after
 * the run's last chunk.
 */
function resumedChunks<UI_MESSAGE extends UIMessage>(
  source: ReadableStream<UIMessageChunk>,
  options: ResumeUIStreamOptions<UI_MESSAGE>,
): ReadableStream<UIMessageChunk> {
  const reader = source.getReader();
  const { messageMetadata, onError } = options;
  let sent = false;

  const send = (
    controller: ReadableStreamDefaultController<UIMessageChunk>,
    chunk: UIMessageChunk,
  ): void => {
    sent = true;

    const metadata = messageMetadata?.({ part: chunk });

    if (metadata === undefined) {
      controller.enqueue(chunk);
    } else if (chunk.type === "start" || chunk.type === "finish") {
      controller.enqueue({ ...chunk, messageMetadata: metadata });
    } else {
      controller.enqueue(chunk);
      controller.enqueue({
        type: "message-metadata",
        messageMetadata: metadata,
      });
    }
  };

  return new ReadableStream<UIMessageChunk>({
    async pull(controller) {
      let next: ReadableStreamReadResult<UIMessageChunk>;

      try {
        next = await reader.read();
      } catch (error) {
        if (onError === undefined) {
          throw error;
        }

        controller.enqueue({ type: "error", errorText: onError(error) });
        controller.close();

        return;
      }

      if (next.done) {
        if (!sent) {
          send(controller, { type: "finish" });
        }

        controller.close();
      } else {
        send(controller, next.value);
      }
    },
    async cancel(reason) {
      await reader.cancel(reason);
    },
  });
}

/**
 * A workflow run's model-call stream as an SSE UI message stream, from a UI
 * chunk position. The World counts raw parts and one part can make several UI
 * chunks, so the stream is read from its start, converted with
 * `createModelCallToUIChunkTransform` and `normalizeUIMessageStreamParts`, and
 * sent from the UI chunk at `startIndex`: no part start the client already
 * holds is sent again. The `x-workflow-stream-tail-index` header reports the
 * index of the newest UI chunk the run's parts have made so far, without the
 * `finish-step` and `finish` chunks that follow once its stream ends. The
 * response comes from `createUIMessageStreamResponse` as soon as the stream's
 * tail is known, before the run writes its next chunk. `resumeStreamResponse`
 * from `better-supabase/workflow-sdk` answers in raw positions instead.
 */
export async function resumeUIStreamResponse<
  UI_MESSAGE extends UIMessage = UIMessage,
>(
  workflowRunId: string,
  options: ResumeUIStreamOptions<UI_MESSAGE> = {},
): Promise<Response> {
  const missing = (): Response =>
    new Response(null, { status: options.missingStatus ?? 204 });

  const tail = await uiTailIndex(
    workflowRunId,
    options.namespace,
    options.sendSources,
  );

  if (tail === undefined) {
    return missing();
  }

  const requested = Math.trunc(options.startIndex ?? 0);

  const startIndex = Math.max(
    0,
    requested < 0 ? tail + 1 + requested : requested,
  );

  let chunks: ReadableStream<UIMessageChunk>;

  try {
    chunks = segmentChunks(
      workflowRunId,
      options.namespace,
      options.messageId,
      startIndex,
      options.signal,
      options.onError,
      options.sendSources,
    );
  } catch {
    return missing();
  }

  return createUIMessageStreamResponse({
    stream: resumedChunks(chunks, options),
    headers: {
      [WORKFLOW_RUN_ID_HEADER]: workflowRunId,
      [STREAM_TAIL_INDEX_HEADER]: String(tail),
      ...options.headers,
    },
    ...(options.keepAliveMs === undefined
      ? {}
      : { keepAliveMs: options.keepAliveMs }),
  });
}
