import type { StandardSchemaV1 } from "@standard-schema/spec";

import type { AsyncResult } from "../../core/result.ts";
import type { ImportItem } from "./define-import.ts";
import type { Imports } from "./imports.ts";

/** One batch of stored items as `process` reports it. */
export interface ImportChunkOutcome {
  /**
   * `processed` after this call wrote the chunk, `done` when an earlier call
   * had, `skipped` when the chunk is missing or another worker holds it, and
   * `failed` when `fail` marked it (store it again to retry). `skipped` also
   * covers a run that is no longer running. `waiting` means an earlier wave of
   * the run still has open chunks: the chunk went back on the `imports` queue
   * with a delay, so the job succeeded without spending an attempt.
   */
  readonly status: "processed" | "done" | "skipped" | "failed" | "waiting";
  /** The message `fail` gave, for a failed chunk. */
  readonly message?: string;
  readonly inserted?: number;
  readonly updated?: number;
  readonly unchanged?: number;
  readonly conflicted?: number;
  readonly errors?: readonly {
    readonly key: string | null;
    readonly code: string;
    readonly message: string;
  }[];
}

export interface ImportChunkProgress {
  readonly pending: number;
  readonly claimed: number;
  readonly done: number;
  readonly failed: number;
}

export interface ImportChunks {
  /**
   * Stores one chunk of an entity's items, from chunk 0. Storing it again
   * before it is done replaces its items; `false` means it was done already.
   */
  store(input: {
    runId: string;
    entity: string;
    chunk: number;
    items: readonly ImportItem[];
  }): AsyncResult<boolean>;
  /**
   * Claims the chunk, writes it with `upsertBatch` and marks it done in one
   * transaction. A failure leaves it pending, and a chunk that is done is not
   * written twice, so a queue can retry the call.
   */
  process(input: {
    runId: string;
    entity: string;
    chunk: number;
  }): AsyncResult<ImportChunkOutcome>;
  /**
   * Marks a chunk failed with a message, so the run reports it instead of a
   * queue retrying it. Storing the chunk again makes it pending. `false` means
   * the chunk is done or missing. `final` (the queue's last attempt) also fails
   * the run with the message.
   */
  fail(input: {
    runId: string;
    entity: string;
    chunk: number;
    message: string;
    final?: boolean;
  }): AsyncResult<boolean>;
  /** Chunk counts, and whether `closeStaging` ran for the run. */
  progress(
    runId: string,
  ): AsyncResult<ImportChunkProgress & { readonly stagingClosed: boolean }>;
  /**
   * Marks that every chunk of the run is stored: `store` refuses new chunks
   * with `IMPORT_STAGING_CLOSED`, and with `chunks.requireClosedStaging`
   * `finishRun` waits for it (`IMPORT_STAGING_OPEN`). Answers when staging
   * closed; closing again keeps the first time.
   */
  closeStaging(runId: string): AsyncResult<Temporal.Instant>;
  /**
   * Writes every pending chunk of a dry run in one transaction, in wave order,
   * and rolls it back at the end, so a later entity resolves the rows an
   * earlier one would create. Store all chunks first. It keeps the key map,
   * issues and counts and marks the chunks done (or failed); then call
   * `finishRun`. Fails with `IMPORT_NOT_DRY_RUN` for a real run.
   */
  processDryRun(runId: string): AsyncResult<ImportDryRunOutcome>;
}

/** What `chunks.processDryRun` wrote. */
export interface ImportDryRunOutcome {
  /** Chunks written and kept as done. */
  readonly processed: number;
  /** Chunks that failed; the run reports their messages. */
  readonly failed: number;
}

/** The payload `enqueue_import_chunks` puts on the `imports` queue. */
export interface ImportChunkJob {
  readonly run: string;
  readonly entity: string;
  readonly chunk: number;
}

/** The Standard Schema of `ImportChunkJob`, for the queue's schema map. */
export const importChunkSchema: StandardSchemaV1<unknown, ImportChunkJob> = {
  "~standard": {
    version: 1,
    vendor: "better-supabase",
    validate: (value) => {
      const record = typeof value === "object" && value !== null ? value : {};
      const run = "run" in record ? record.run : undefined;
      const entity = "entity" in record ? record.entity : undefined;
      const chunk = "chunk" in record ? record.chunk : undefined;

      return typeof run === "string" &&
        typeof entity === "string" &&
        typeof chunk === "number" &&
        Number.isInteger(chunk) &&
        chunk >= 0
        ? { value: { run, entity, chunk } }
        : {
            issues: [
              { message: "an import chunk job has run, entity and chunk" },
            ],
          };
    },
  },
};

/** The part of a queue `Job` the chunk handler reads. */
export interface ImportChunkAttempt {
  /** 1 on the first run. */
  readonly attempts: number;
  readonly maxAttempts: number;
}

/**
 * A queue job handler for the `imports` queue: it processes the chunk the job
 * names and throws a failure so the queue retries it. On the job's last attempt
 * it first marks the chunk failed with `final`, so the run fails instead of
 * waiting for a chunk no worker will write. A chunk that is done, held by
 * another worker or waiting for an earlier wave is a success.
 */
export function importChunkHandler(
  imports: Pick<Imports, "chunks">,
): (
  payload: ImportChunkJob,
  job?: ImportChunkAttempt,
) => Promise<ImportChunkOutcome> {
  return async (payload, job) => {
    const target = {
      runId: payload.run,
      entity: payload.entity,
      chunk: payload.chunk,
    };

    const processing = imports.chunks.process(target);
    const processed = await processing;

    if (!processed.ok && job !== undefined && job.attempts >= job.maxAttempts) {
      await imports.chunks.fail({
        ...target,
        message: processed.error.message,
        final: true,
      });
    }

    return processing.orThrow();
  };
}

/** The part of a `Queue` the worker uses. */
export interface ImportWorkerQueue {
  work(input: {
    queue: "imports";
    handler: (payload: ImportChunkJob, job: ImportChunkAttempt) => unknown;
    concurrency?: number;
    signal?: AbortSignal;
    pollInterval?: number;
    maxPollInterval?: number;
  }): Promise<{ readonly succeeded: number; readonly failed: number }>;
}

/**
 * Polls the `imports` queue and writes each chunk it names, `concurrency` at a
 * time, until `signal` aborts. Start it where the app's other workers run.
 */
export function runImportWorker(options: {
  readonly imports: Pick<Imports, "chunks">;
  readonly queue: ImportWorkerQueue;
  readonly concurrency?: number;
  readonly signal?: AbortSignal;
  readonly pollInterval?: number;
  readonly maxPollInterval?: number;
}): Promise<{ readonly succeeded: number; readonly failed: number }> {
  const { imports, queue, ...work } = options;

  return queue.work({
    queue: "imports",
    handler: importChunkHandler(imports),
    ...work,
  });
}
