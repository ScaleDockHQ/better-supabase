import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { UIMessageChunk } from "ai";

import {
  createModelCallToUIChunkTransform,
  normalizeUIMessageStreamParts,
} from "@ai-sdk/workflow";
import { JsonToSseTransformStream } from "ai";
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

/** A segment's World stream as UI chunks, with the answer's id on `start`. */
export function segmentChunks(
  workflowRunId: string,
  streamId: string | undefined,
  messageId: string | undefined,
  uiStartIndex: number,
  signal?: AbortSignal,
): ReadableStream<UIMessageChunk> {
  const parts = getRun(workflowRunId).getReadable<ModelCallStreamPart>(
    namespaceOf(streamId),
  );

  const chunks = parts
    .pipeThrough(createModelCallToUIChunkTransform({ uiStartIndex }))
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

  return streamOf(normalizeUIMessageStreamParts(chunksOf(chunks, signal)));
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

export interface ResumeUIStreamOptions {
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
}

/**
 * A workflow run's model-call stream as an SSE UI message stream, from a UI
 * chunk position. The World counts raw parts and one part can make several UI
 * chunks, so the stream is read from its start and converted with
 * `createModelCallToUIChunkTransform({ uiStartIndex })`, and the
 * `x-workflow-stream-tail-index` header reports the newest UI chunk's index.
 * `resumeStreamResponse` from `better-supabase/workflow-sdk` answers in raw
 * positions instead.
 */
export async function resumeUIStreamResponse(
  workflowRunId: string,
  options: ResumeUIStreamOptions = {},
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

  let live: ReadableStream<string> | undefined;

  try {
    live = await opened(
      segmentChunks(
        workflowRunId,
        options.namespace,
        options.messageId,
        startIndex,
        options.signal,
      ).pipeThrough(new JsonToSseTransformStream()),
    );
  } catch {
    live = undefined;
  }

  if (live === undefined) {
    return missing();
  }

  const response = runSse(live, workflowRunId, tail);

  for (const [name, value] of Object.entries(options.headers ?? {})) {
    response.headers.set(name, value);
  }

  return response;
}
