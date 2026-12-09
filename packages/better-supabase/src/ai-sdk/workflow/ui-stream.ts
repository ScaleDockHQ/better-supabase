import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { UIMessage, UIMessageChunk } from "ai";

import {
  createModelCallToUIChunkTransform,
  normalizeUIMessageStreamParts,
} from "@ai-sdk/workflow";
import { createUIMessageStreamResponse } from "ai";
import { getRun } from "workflow/api";

import { STREAM_TAIL_INDEX_HEADER } from "../../workflow-sdk/runs.ts";
import { sse } from "../http.ts";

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
 * A segment's World stream as UI chunks from `uiStartIndex`, with the answer's
 * id on `start`. `onError` maps a run's error before
 * `createModelCallToUIChunkTransform` turns it into text, so it sees the error
 * the run wrote.
 */
export function segmentChunks(
  workflowRunId: string,
  streamId: string | undefined,
  messageId: string | undefined,
  uiStartIndex: number,
  signal?: AbortSignal,
  onError?: (error: unknown) => string,
): ReadableStream<UIMessageChunk> {
  const parts = getRun(workflowRunId).getReadable<ModelCallStreamPart>(
    namespaceOf(streamId),
  );

  const mapped =
    onError === undefined
      ? parts
      : parts.pipeThrough(
          new TransformStream<ModelCallStreamPart, ModelCallStreamPart>({
            transform(part, controller) {
              controller.enqueue(
                part.type === "error"
                  ? { ...part, error: onError(part.error) }
                  : part,
              );
            },
          }),
        );

  const chunks = mapped
    .pipeThrough(createModelCallToUIChunkTransform())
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
 * The index of the newest UI chunk a segment holds, or -1 when it holds none.
 * The World counts raw parts, and one part can make several UI chunks, so the
 * raw prefix is converted. `undefined` when the stream can't be read.
 */
export async function uiTailIndex(
  workflowRunId: string,
  streamId: string | undefined,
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

    let count = 0;

    for await (const _ of streamAsync(
      prefix.pipeThrough(createModelCallToUIChunkTransform()),
    )) {
      count += 1;
    }

    return count - 1;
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
   * The text the client sees for an error: called with each error the run wrote
   * to its stream, as the World returns it, before the AI SDK turns it into
   * text, and with the error when reading the World's stream fails, which then
   * ends the stream with an `error` chunk. Its return value is the `errorText`
   * the client gets. Without it, a run's error message passes through and a
   * read failure aborts the response body.
   */
  readonly onError?: (error: unknown) => string;
  /**
   * Sends an SSE comment every `keepAliveMs` while the stream is idle, and one
   * at once, through `createUIMessageStreamResponse`. The AI SDK's parser skips
   * comments.
   */
  readonly keepAliveMs?: number;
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
 * newest UI chunk's index. The response comes from
 * `createUIMessageStreamResponse` as soon as the stream's tail is known, before
 * the run writes its next chunk. `resumeStreamResponse` from
 * `better-supabase/workflow-sdk` answers in raw positions instead.
 */
export async function resumeUIStreamResponse<
  UI_MESSAGE extends UIMessage = UIMessage,
>(
  workflowRunId: string,
  options: ResumeUIStreamOptions<UI_MESSAGE> = {},
): Promise<Response> {
  const missing = (): Response =>
    new Response(null, { status: options.missingStatus ?? 204 });

  const tail = await uiTailIndex(workflowRunId, options.namespace);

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
