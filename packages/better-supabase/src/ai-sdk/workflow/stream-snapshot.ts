import type { ModelCallStreamPart } from "@ai-sdk/workflow";
import type { UIMessageChunk } from "ai";

import { normalizeUIMessageStreamParts } from "@ai-sdk/workflow";
import { getRun } from "workflow/api";

import type {
  TurnStreamDataPart,
  TurnStreamExtras,
  TurnStreamTextPart,
} from "../turn-store.ts";

import { isRecord } from "../../core/block-helpers.ts";
import { createWorkflowToUIChunkTransform } from "./ui-stream.ts";

/** Empty stream extras seed for incremental snapshots. */
export const EMPTY_STREAM_EXTRAS: TurnStreamExtras = {
  data: [],
  metadata: {},
  unfinished: [],
};

/** Options for reading raw workflow stream parts from a starting index. */
export interface ReadStreamFromCursorOptions {
  /** World stream namespace (segment stream id). */
  readonly namespace?: string;
  /** First part index to read. Defaults to `0`. */
  readonly startIndex?: number;
  /**
   * When `true`, reads only chunks already written up to the stream's current
   * tail index (`getTailIndex()`) instead of waiting for stream close.
   */
  readonly uptoTail?: boolean;
  readonly signal?: AbortSignal;
}

/**
 * Parts read from a World stream starting at `startIndex`, plus the next
 * cursor.
 */
export interface ReadStreamFromCursorResult {
  readonly parts: readonly ModelCallStreamPart[];
  /** Next index to pass on a follow-up read so already-read parts are skipped. */
  readonly nextIndex: number;
  /** Last index observed on the stream (`-1` when empty). */
  readonly tailIndex: number;
}

/** Options for extracting UI extras from in-memory stream parts. */
export interface CollectExtrasFromPartsOptions {
  /** Earlier extras to seed and merge into, preserving first-seen data order. */
  readonly previous?: TurnStreamExtras;
  /** Collect text and reasoning of an open, unfinished step (for a failed pass). */
  readonly includeUnfinished?: boolean;
}

/** Options for reading a World stream from a cursor and folding its UI extras. */
export interface CollectStreamSnapshotOptions
  extends ReadStreamFromCursorOptions, CollectExtrasFromPartsOptions {
  /** Cursor index to resume from; alias for `startIndex`. */
  readonly cursor?: number;
}

/** Parts, next cursor and accumulated UI extras collected in one snapshot read. */
export interface StreamSnapshot extends ReadStreamFromCursorResult {
  readonly extras: TurnStreamExtras;
}

async function* chunksOf(
  stream: ReadableStream<UIMessageChunk>,
): AsyncGenerator<UIMessageChunk> {
  const reader = stream.getReader();

  for (;;) {
    const next = await reader.read();

    if (next.done) {
      return;
    }

    yield next.value;
  }
}

function recordUiExtra(
  chunk: Record<string, unknown>,
  data: Map<string, TurnStreamDataPart>,
  metadata: Record<string, unknown>,
): boolean {
  const type = typeof chunk["type"] === "string" ? chunk["type"] : "";

  if (type === "message-metadata" && isRecord(chunk["messageMetadata"])) {
    Object.assign(metadata, chunk["messageMetadata"]);

    return true;
  }

  if (type.startsWith("data-") && "data" in chunk) {
    if (chunk["transient"] === true) {
      return true;
    }

    const name = type.slice("data-".length);
    const id = typeof chunk["id"] === "string" ? chunk["id"] : undefined;

    // A later chunk with the same id replaces the earlier one, preserving
    // first-seen order in the Map.
    data.set(`${name}:${id ?? data.size}`, {
      type: "data",
      name,
      ...(id === undefined ? {} : { id }),
      data: chunk["data"],
    });

    return true;
  }

  return false;
}

function recordUnfinished(
  chunk: Record<string, unknown>,
  open: Map<string, TurnStreamTextPart>,
): void {
  const { type, id, delta } = chunk;

  if (type === "start-step" || type === "finish-step") {
    open.clear();

    return;
  }

  if (
    (type !== "text-delta" && type !== "reasoning-delta") ||
    typeof id !== "string" ||
    typeof delta !== "string" ||
    delta === ""
  ) {
    return;
  }

  const kind = type === "text-delta" ? "text" : "reasoning";
  const key = `${kind}:${id}`;

  open.set(key, { type: kind, text: (open.get(key)?.text ?? "") + delta });
}

function streamFromParts(
  parts: readonly ModelCallStreamPart[],
): ReadableStream<ModelCallStreamPart> {
  return new ReadableStream<ModelCallStreamPart>({
    start(controller) {
      for (const part of parts) {
        controller.enqueue(part);
      }

      controller.close();
    },
  });
}

interface ReadableWithTail<T> extends ReadableStream<T> {
  getTailIndex?: () => Promise<number>;
}

/**
 * Reads parts from a Workflow World stream starting at `startIndex` (default 0)
 * and returns the parts alongside `nextIndex` so callers can advance a cursor
 * without rereading earlier parts on subsequent steps or settle calls.
 */
export async function readStreamFromCursor(
  workflowRunId: string,
  options: ReadStreamFromCursorOptions = {},
): Promise<ReadStreamFromCursorResult> {
  const startIndex = Math.max(0, Math.trunc(options.startIndex ?? 0));

  const raw: ReadableWithTail<ModelCallStreamPart> = getRun(
    workflowRunId,
  ).getReadable<ModelCallStreamPart>({
    ...(options.namespace === undefined
      ? {}
      : { namespace: options.namespace }),
    ...(startIndex > 0 ? { startIndex } : {}),
  });

  let limit: number | undefined;
  let knownTail: number | undefined;

  if (options.uptoTail === true && typeof raw.getTailIndex === "function") {
    knownTail = await raw.getTailIndex();

    if (knownTail < startIndex) {
      await raw.cancel().catch(() => undefined);

      return { parts: [], nextIndex: startIndex, tailIndex: knownTail };
    }

    limit = knownTail - startIndex + 1;
  }

  const parts: ModelCallStreamPart[] = [];
  const reader = raw.getReader();

  try {
    for (;;) {
      if (limit !== undefined && parts.length >= limit) {
        break;
      }

      if (options.signal?.aborted === true) {
        break;
      }

      const next = await reader.read();

      if (next.done) {
        break;
      }

      parts.push(next.value);
    }
  } finally {
    if (limit !== undefined || options.signal?.aborted === true) {
      await reader.cancel().catch(() => undefined);
    } else {
      reader.releaseLock();
    }
  }

  const nextIndex = startIndex + parts.length;
  const tailIndex = knownTail ?? (nextIndex === 0 ? -1 : nextIndex - 1);

  return { parts, nextIndex, tailIndex };
}

/**
 * Extracts persistent `data-*` parts, `message-metadata`, and optionally
 * unfinished text/reasoning from in-memory `ModelCallStreamPart`s, seeded with
 * any `previous` extras. Performs no World stream I/O.
 */
export async function collectExtrasFromParts(
  parts: readonly ModelCallStreamPart[],
  options: CollectExtrasFromPartsOptions = {},
): Promise<TurnStreamExtras> {
  const data = new Map<string, TurnStreamDataPart>();
  const metadata: Record<string, unknown> = {};
  const open = new Map<string, TurnStreamTextPart>();

  if (options.previous !== undefined) {
    for (const part of options.previous.data) {
      data.set(`${part.name}:${part.id ?? data.size}`, part);
    }

    Object.assign(metadata, options.previous.metadata);

    if (options.includeUnfinished === true) {
      for (const [index, part] of options.previous.unfinished.entries()) {
        open.set(`prev:${part.type}:${index}`, part);
      }
    }
  }

  if (parts.length > 0) {
    const chunks = streamFromParts(parts).pipeThrough(
      createWorkflowToUIChunkTransform(),
    );

    for await (const chunk of normalizeUIMessageStreamParts(chunksOf(chunks))) {
      if (!isRecord(chunk)) {
        continue;
      }

      if (
        !recordUiExtra(chunk, data, metadata) &&
        options.includeUnfinished === true
      ) {
        recordUnfinished(chunk, open);
      }
    }
  }

  return { data: [...data.values()], metadata, unfinished: [...open.values()] };
}

/**
 * Reads only the unseen suffix of a World stream from `cursor` (or
 * `startIndex`) and folds its UI extras into `previous`, returning the new
 * cursor (`nextIndex`) and combined `extras`.
 */
export async function collectStreamSnapshot(
  workflowRunId: string,
  options: CollectStreamSnapshotOptions = {},
): Promise<StreamSnapshot> {
  const startIndex = options.cursor ?? options.startIndex ?? 0;

  const read = await readStreamFromCursor(workflowRunId, {
    ...(options.namespace === undefined
      ? {}
      : { namespace: options.namespace }),
    startIndex,
    ...(options.uptoTail === undefined ? {} : { uptoTail: options.uptoTail }),
    ...(options.signal === undefined ? {} : { signal: options.signal }),
  });

  const extras = await collectExtrasFromParts(read.parts, {
    ...(options.previous === undefined ? {} : { previous: options.previous }),
    ...(options.includeUnfinished === undefined
      ? {}
      : { includeUnfinished: options.includeUnfinished }),
  });

  return { ...read, extras };
}
