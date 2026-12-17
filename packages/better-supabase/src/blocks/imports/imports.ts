import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { JobSource } from "../../core/jobs.ts";
import type { Logger } from "../../core/logger.ts";
import type { ImportChunkProgress, ImportChunks } from "./chunks.ts";
import type { ImportBatchReply, ImportItem } from "./define-import.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { jobResultOf } from "../../core/jobs.ts";
import { AsyncResult, ok } from "../../core/result.ts";
import {
  blockCall,
  nullableInstant,
  nullableText,
  optionalText,
  recordOf,
  recordOrEmpty,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { importRunListSurface } from "./lists.ts";

export interface ImportsOptions {
  readonly transport: BlockTransport;
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /** `withBlockHooks` hooks around the methods (ADR 0015). */
  readonly hooks?: NoInfer<BlockHooks<Imports>>;
  /** Receives the errors `after` hooks throw. */
  readonly logger?: Logger;
}

export type ImportRunStatus =
  | "pending"
  | "running"
  | "completed"
  | "failed"
  | "canceled";

/** What a run did to one entity. */
export interface ImportEntityCounts {
  readonly inserted: number;
  readonly updated: number;
  readonly unchanged: number;
  readonly conflicted: number;
  /** Records of a full run the source no longer sends. */
  readonly missing: number;
}

export interface ImportRunError {
  readonly entity: string;
  readonly key: string | null;
  /** A hint code, such as `IMPORT_ITEM_INVALID` or `IMPORT_TARGET_UNKNOWN`. */
  readonly code: string;
  readonly message: string;
}

/** Lets a scope reuse another scope's records for some entities. */
export interface ImportScopeAlias {
  readonly scope: string;
  readonly of: string;
  readonly entities: readonly string[];
}

export interface ImportRun {
  readonly id: string;
  readonly organizationId: string;
  readonly source: string;
  readonly status: ImportRunStatus;
  readonly mapping: Readonly<Record<string, string>>;
  readonly counts: Readonly<Record<string, ImportEntityCounts>>;
  readonly errors: readonly ImportRunError[];
  readonly dryRun: boolean;
  readonly full: boolean;
  readonly inputChecksum: string | null;
  readonly correlationId: string | null;
  /** The version of the mapping code that produced the run's items. */
  readonly mapperVersion: string | null;
  readonly scopeAliases: readonly ImportScopeAlias[];
  readonly createdBy: string | null;
  readonly createdAt: Temporal.Instant;
  readonly startedAt: Temporal.Instant | null;
  readonly finishedAt: Temporal.Instant | null;
  /**
   * The run's stored chunks per status, and the bytes of items they still hold
   * (a done chunk drops its items).
   */
  readonly chunks: ImportChunkProgress & { readonly bytes: number };
  /** Set while the run can be reverted, or was (`options.revert`). */
  readonly revert?: ImportRevert;
}

/** How far the revert of a run is (`options.revert`). */
export interface ImportRevert {
  /** `reverting` when a revert stopped halfway; `revert` goes on from there. */
  readonly status: "available" | "reverting" | "reverted";
  /** Rows the run created, deleted again. */
  readonly removed: number;
  /** Rows the run created, archived because their record type can be. */
  readonly archived: number;
  /** Rows the run updated, with their old values back. */
  readonly restored: number;
  /** Changes with nothing left to undo. */
  readonly unchanged: number;
  /** Changes left as they are; `runs.conflicts` lists why. */
  readonly conflicted: number;
  readonly revertedBy: string | null;
  readonly startedAt: Temporal.Instant | null;
  readonly finishedAt: Temporal.Instant | null;
}

/** One conflict of a run, as `runs.conflicts` pages them. */
export interface ImportConflict {
  readonly entity: string;
  readonly key: string;
  readonly code: string;
  readonly message: string;
  readonly createdAt: Temporal.Instant;
  readonly resolvedAt: Temporal.Instant | null;
}

/** A tenant's stored mapping of one source, as `mappings.get` reads it. */
export interface ImportMapping {
  readonly organizationId: string;
  readonly source: string;
  readonly mapping: Readonly<Record<string, unknown>>;
  /** Rises by one on each save; pass it back to `upsert` or `delete`. */
  readonly version: number;
  readonly updatedBy: string | null;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface StartImportRunOptions {
  /** CSV header to field, for runs that come from a file. */
  readonly mapping?: Readonly<Record<string, string>>;
  /** Run every write, then roll it back and report only the counts. */
  readonly dryRun?: boolean;
  /** The run sends the source's whole data; `finish` marks what it left out. */
  readonly full?: boolean;
  /** Identifies the input, so a caller can tell a repeated file. */
  readonly inputChecksum?: string;
  readonly correlationId?: string;
  /**
   * The version of the mapping code, such as `2026-11-09`. After a mapper fix,
   * `reapplyRecords` makes the next run rewrite what older versions imported.
   */
  readonly mapperVersion?: string;
  readonly scopeAliases?: readonly ImportScopeAlias[];
}

export interface ListImportRunsOptions {
  readonly source?: string;
  readonly status?: ImportRunStatus;
  /** At most 200; defaults to 50. */
  readonly limit?: number;
}

/** One key of `resolve`: the key, or the key within a scope. */
export type ImportKey =
  | string
  | { readonly key: string; readonly scope?: string; readonly role?: string };

export interface ResolvedImportKey {
  readonly key: string;
  readonly scope: string;
  readonly role: string;
  readonly subjectType: string;
  readonly subjectId: string;
}

/** What a dry run would do with one key of a batch. */
export type ImportDryRunAction =
  | "create"
  | "update"
  | "unchanged"
  | "conflict"
  | "error";

/** One key of a dry-run batch's key map. */
export interface ImportDryRunKey {
  readonly key: string;
  readonly scope: string;
  readonly action: ImportDryRunAction;
  readonly subjectType: string | null;
  /**
   * The key's subject: the one it already had, or for `create` a placeholder
   * from the rolled-back write that later entities of the run resolve to.
   */
  readonly subjectId: string | null;
}

export interface UpsertBatchResult extends ImportBatchReply {
  /** True when the run is a dry run: nothing was written. */
  readonly dryRun: boolean;
  /** A dry run's key map: what each key of the batch would do. */
  readonly keys?: readonly ImportDryRunKey[];
}

const DRY_RUN_ACTIONS: readonly ImportDryRunAction[] = [
  "create",
  "update",
  "unchanged",
  "conflict",
  "error",
];

function dryRunKeysOf(
  value: unknown,
): { readonly keys: readonly ImportDryRunKey[] } | Record<string, never> {
  if (value === undefined || value === null) {
    return {};
  }

  return {
    keys: recordsOf(value, "import_upsert_batch").map((row) => ({
      key: textOf(row["key"]),
      scope: optionalText(row["scope"]) ?? "",
      action:
        DRY_RUN_ACTIONS.find((action) => action === row["action"]) ?? "error",
      subjectType: nullableText(row["subjectType"]),
      subjectId: nullableText(row["subjectId"]),
    })),
  };
}

/** One entity's items for `run`, in the order runs must write them. */
export interface ImportRunEntity {
  readonly entity: string;
  readonly items: Iterable<ImportItem> | AsyncIterable<ImportItem>;
}

export interface RunImportsOptions extends StartImportRunOptions {
  /** Items per `upsertBatch` call. Default 200. */
  readonly batchSize?: number | undefined;
  /**
   * Upper bound for the adaptive batch size. A batch that took under half of
   * `targetBatchMs` doubles the next one up to this size; a batch over
   * `targetBatchMs` halves it. Without it the size only shrinks.
   */
  readonly maxBatchSize?: number | undefined;
  /** The batch duration the size aims at, in milliseconds. Default 30,000. */
  readonly targetBatchMs?: number | undefined;
  /** Called after each batch with the entity's running totals. */
  readonly onBatch?:
    | ((progress: {
        readonly entity: string;
        readonly items: number;
        readonly errors: number;
      }) => void)
    | undefined;
}

/** What `run` answers: the finished run's counts and what the batches reported. */
export interface ImportRunResult {
  readonly id: string;
  readonly dryRun: boolean;
  readonly counts: Readonly<Record<string, ImportEntityCounts>>;
  /** Rejected items, by entity, with the batch's hint code. */
  readonly errors: readonly ImportRunError[];
  /** The batch size to start the next run of this source with. */
  readonly suggestedBatchSize: number;
  readonly warnings: readonly {
    readonly entity: string;
    readonly key: string | null;
    readonly code: string;
    readonly message: string;
  }[];
}

export interface Imports {
  /** The `import` kind of `createJobs`: a run as a `JobResult` (ADR 0852). */
  readonly jobs: JobSource;
  /**
   * Runs a whole import in one call, for the service role: `runs.start`,
   * `markRunning`, one `upsertBatch` per `batchSize` items of each entity in
   * the order given, then `finish`. Item errors do not stop the run; they come
   * back in `errors`. When a call fails (the run could not start, a batch
   * threw), the run is cancelled and the error returned.
   */
  run(
    input: {
      organizationId: string;
      source: string;
      entities: readonly ImportRunEntity[];
    } & RunImportsOptions,
  ): AsyncResult<ImportRunResult>;
  /** Starts a run and returns its id. Prefer `runs.start`. */
  start(input: {
    organizationId: string;
    source: string;
    mapping?: Readonly<Record<string, string>> | undefined;
  }): AsyncResult<{ readonly id: string }>;
  /**
   * Stored chunks of an entity's items, so a worker writes a large import in
   * batches that each survive a retry; see \`runImportWorker\`.
   */
  readonly chunks: ImportChunks;
  /**
   * The mapping a user confirmed per tenant and source, with an optimistic
   * version (`options.mappingProfiles: true`; needs `imports.manage`). A save
   * or delete that names an older version fails with `IMPORT_MAPPING_CHANGED`.
   */
  readonly mappings: {
    /** The stored mapping of the source, or `null`. */
    get(input: {
      organizationId: string;
      source: string;
    }): AsyncResult<ImportMapping | null>;
    /**
     * Saves the mapping. `expectedVersion` is the version read, or `null` for a
     * source with no stored mapping.
     */
    upsert(input: {
      organizationId: string;
      source: string;
      mapping: Readonly<Record<string, unknown>>;
      expectedVersion: number | null;
    }): AsyncResult<ImportMapping>;
    /** Deletes the stored mapping; `false` when none is stored. */
    delete(input: {
      organizationId: string;
      source: string;
      expectedVersion: number;
    }): AsyncResult<boolean>;
  };
  readonly runs: {
    /**
     * Starts a pending run. Fails with `IMPORT_RUN_ACTIVE` while another is
     * open.
     */
    start(
      input: { organizationId: string; source: string } & StartImportRunOptions,
    ): AsyncResult<{ readonly id: string }>;
    get(id: string): AsyncResult<ImportRun>;
    /** A capped convenience; `page` pages by keyset (ADR 1077). */
    list(
      input: { organizationId: string } & ListImportRunsOptions,
    ): AsyncResult<readonly ImportRun[]>;
    /**
     * One keyset page of the organization's runs, newest first. Filter by
     * `source` and `status`. Needs the manage permission.
     */
    page(
      options: PageOptions & RequiredTenantOption,
    ): AsyncResult<ListPage<ImportRun>>;
    /**
     * The values of each facet (`source`, `status`) and how many runs hold
     * each.
     */
    facets(
      options: FacetOptions & RequiredTenantOption,
    ): AsyncResult<readonly FacetResult[]>;
    /** How many runs match the page's filters. */
    count(options: CountOptions & RequiredTenantOption): AsyncResult<Count>;
    /** Cancels a pending or running run; `false` when it already ended. */
    cancel(id: string): AsyncResult<boolean>;
    /**
     * Undoes a finished run, newest write first (`options.revert`; needs
     * `imports.manage`): rows it created are archived or deleted, rows it
     * updated get their old values back. A row that changed since the import
     * stays as it is and counts as `conflicted`. It calls the database once per
     * `batchSize` changes (default 500) and goes on where an earlier call
     * stopped; on a reverted run it changes nothing.
     */
    revert(input: {
      readonly id: string;
      readonly batchSize?: number;
    }): AsyncResult<ImportRevert>;
    /**
     * Every conflict of a run, oldest first, where a batch's `conflictKeys`
     * stops at 100. Pass `nextCursor` as `after` for the next page; `limit` is
     * at most 1,000 (default 100).
     */
    conflicts(input: {
      runId: string;
      entity?: string;
      after?: string;
      limit?: number;
    }): AsyncResult<{
      readonly rows: readonly ImportConflict[];
      readonly nextCursor: string | null;
    }>;
  };
  /** Marks a pending run running (service role). */
  markRunning(id: string): AsyncResult<boolean>;
  /**
   * Writes one batch of an entity through its `importTarget` (service role).
   * Each item inserts, is unchanged, updates, or is `conflicted`.
   */
  upsertBatch(input: {
    runId: string;
    entity: string;
    items: readonly ImportItem[];
  }): AsyncResult<UpsertBatchResult>;
  /**
   * Looks up the subjects keys imported to; a key never imported is left out
   * (service role).
   */
  resolve(input: {
    runId: string;
    entity: string;
    keys: readonly ImportKey[];
  }): AsyncResult<readonly ResolvedImportKey[]>;
  /**
   * Ends a running run, marks missing records on a full run and emits the
   * import events (service role).
   */
  finish(
    runId: string,
  ): AsyncResult<Readonly<Record<string, ImportEntityCounts>>>;
}

/** One stored mapping row as `get_import_mapping` answers it. */
function mappingOf(value: unknown, where: string): ImportMapping {
  const row = recordOf(value, where);

  return {
    organizationId: textOf(row["organizationId"]),
    source: textOf(row["source"]),
    mapping: recordOrEmpty(row["mapping"]),
    version: Number(row["version"] ?? 0),
    updatedBy: nullableText(row["updatedBy"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

const toCount = (value: unknown): number =>
  typeof value === "number" ? value : Number(value ?? 0);

const conflictKeysOf = (
  value: unknown,
): { readonly conflictKeys: readonly string[] } | Record<never, never> => {
  const keys = (Array.isArray(value) ? value : []).flatMap((key) =>
    typeof key === "string" ? [key] : [],
  );

  return keys.length > 0 ? { conflictKeys: keys } : {};
};

const entityCounts = (value: unknown): ImportEntityCounts => {
  const row = recordOrEmpty(value);

  return {
    inserted: toCount(row["inserted"]),
    updated: toCount(row["updated"]),
    unchanged: toCount(row["unchanged"]),
    conflicted: toCount(row["conflicted"]),
    missing: toCount(row["missing"]),
  };
};

const countsOf = (value: unknown): Record<string, ImportEntityCounts> =>
  Object.fromEntries(
    Object.entries(recordOrEmpty(value)).map(([entity, counts]) => [
      entity,
      entityCounts(counts),
    ]),
  );

const STATUSES: readonly ImportRunStatus[] = [
  "pending",
  "running",
  "completed",
  "failed",
  "canceled",
];

function revertOf(value: unknown, fn: string): ImportRevert {
  const row = recordOf(value, fn);
  const counts = recordOrEmpty(row["counts"]);
  const { status } = row;

  return {
    status:
      status === "reverting" || status === "reverted" ? status : "available",
    removed: toCount(counts["removed"]),
    archived: toCount(counts["archived"]),
    restored: toCount(counts["restored"]),
    unchanged: toCount(counts["unchanged"]),
    conflicted: toCount(counts["conflicted"]),
    revertedBy: nullableText(row["revertedBy"]),
    startedAt: nullableInstant(row["startedAt"]),
    finishedAt: nullableInstant(row["finishedAt"]),
  };
}

function runOf(value: unknown, fn: string): ImportRun {
  const row = recordOf(value, fn);
  const status = textOf(row["status"]);
  const found = STATUSES.find((item) => item === status);

  if (found === undefined) {
    throw new TypeError(`${fn} returned the status "${status}"`);
  }

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    source: textOf(row["source"]),
    status: found,
    mapping: Object.fromEntries(
      Object.entries(recordOrEmpty(row["mapping"])).map(([key, item]) => [
        key,
        textOf(item),
      ]),
    ),
    counts: countsOf(row["counts"]),
    errors: recordsOf(row["errors"], fn).map((error) => ({
      entity: textOf(error["entity"]),
      key: nullableText(error["key"]),
      code: textOf(error["code"]),
      message: textOf(error["message"]),
    })),
    dryRun: row["dryRun"] === true,
    full: row["full"] === true,
    inputChecksum: nullableText(row["inputChecksum"]),
    correlationId: nullableText(row["correlationId"]),
    mapperVersion: nullableText(row["mapperVersion"]),
    scopeAliases: recordsOf(row["scopeAliases"], fn).map((alias) => ({
      scope: textOf(alias["scope"]),
      of: textOf(alias["of"]),
      entities: Array.isArray(alias["entities"])
        ? alias["entities"].map(textOf)
        : [],
    })),
    createdBy: nullableText(row["createdBy"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    startedAt: nullableInstant(row["startedAt"]),
    finishedAt: nullableInstant(row["finishedAt"]),
    chunks: chunkCountsOf(row["chunks"]),
    ...(isRecord(row["revert"]) ? { revert: revertOf(row["revert"], fn) } : {}),
  };
}

function chunkCountsOf(value: unknown): ImportRun["chunks"] {
  const row = recordOrEmpty(value);

  return {
    pending: toCount(row["pending"]),
    claimed: toCount(row["claimed"]),
    done: toCount(row["done"]),
    failed: toCount(row["failed"]),
    bytes: toCount(row["bytes"]),
  };
}

const itemArg = (item: ImportItem): Record<string, unknown> => ({
  key: item.key,
  scope: item.scope ?? "",
  data: item.data,
  refs: item.refs ?? {},
});

const keyArg = (key: ImportKey): Record<string, unknown> =>
  typeof key === "string"
    ? { key }
    : {
        key: key.key,
        ...(key.scope === undefined ? {} : { scope: key.scope }),
        ...(key.role === undefined ? {} : { role: key.role }),
      };

const startArg = (start: StartImportRunOptions): Record<string, unknown> => ({
  ...(start.mapping ? { mapping: start.mapping } : {}),
  ...(start.dryRun === undefined ? {} : { dryRun: start.dryRun }),
  ...(start.full === undefined ? {} : { full: start.full }),
  ...(start.inputChecksum === undefined
    ? {}
    : { inputChecksum: start.inputChecksum }),
  ...(start.correlationId === undefined
    ? {}
    : { correlationId: start.correlationId }),
  ...(start.mapperVersion === undefined
    ? {}
    : { mapperVersion: start.mapperVersion }),
  ...(start.scopeAliases === undefined
    ? {}
    : { scopeAliases: start.scopeAliases }),
});

export function createImports(options: ImportsOptions): Imports {
  const call = blockCall(options.transport, options.schema, options.mappers);

  const runEntries = entityList<ImportRun, RequiredTenantOption>({
    entity: "import",
    surface: importRunListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "list_import_runs",
    rowOf: runOf,
  });

  const idOf = (value: unknown, fn: string): { readonly id: string } => ({
    id: textOf(recordOf(value, fn)["id"]),
  });

  const jobs: JobSource = {
    get: (id) =>
      AsyncResult.from(async () => {
        const run = await call("get_import_run", { id }, (value) =>
          runOf(value, "get_import_run"),
        );

        if (!run.ok) {
          return run;
        }

        const found = run.data;
        const counts = Object.values(found.counts);

        const total = counts.reduce(
          (sum, c) => sum + c.inserted + c.updated + c.unchanged + c.conflicted,
          0,
        );

        const status = found.status === "canceled" ? "failed" : found.status;

        return ok(
          jobResultOf("import", found.id, {
            status,
            progress: { done: total, total },
            ...(found.status === "completed"
              ? { result: { counts: found.counts, errors: found.errors } }
              : {}),
            ...(status === "failed"
              ? {
                  error: dbError(
                    "raised",
                    found.status === "canceled"
                      ? "The import was canceled"
                      : "The import failed",
                    { hint: "IMPORT_RUN_FAILED" },
                  ),
                }
              : {}),
          }),
        );
      }),
  };

  const client: Imports = {
    jobs,
    run: ({
      organizationId,
      source,
      entities,
      batchSize,
      maxBatchSize,
      targetBatchMs,
      onBatch,
      ...start
    }) =>
      AsyncResult.from(async () => {
        const tuning = { size: Math.max(1, batchSize ?? 200) };
        const target = Math.max(1, targetBatchMs ?? 30_000);
        const ceiling = maxBatchSize ?? 0;

        const started = await hooked.runs.start({
          organizationId,
          source,
          ...start,
        });

        if (!started.ok) {
          return started;
        }

        const { id } = started.data;
        const errors: ImportRunError[] = [];
        const warnings: ImportRunResult["warnings"][number][] = [];

        const stop = async <T>(failure: T): Promise<T> => {
          await hooked.runs.cancel(id);

          return failure;
        };

        const running = await hooked.markRunning(id);

        if (!running.ok) {
          return stop(running);
        }

        for (const { entity, items } of entities) {
          let batch: ImportItem[] = [];
          let sent = 0;
          let rejected = 0;

          // A batch that hits the statement timeout (57014) is split in two
          // and each half is sent again, down to one item.
          const send = async (
            part: readonly ImportItem[],
          ): Promise<Awaited<ReturnType<typeof hooked.upsertBatch>>> => {
            const reply = await hooked.upsertBatch({
              runId: id,
              entity,
              items: part,
            });

            if (reply.ok || reply.error.code !== "57014" || part.length < 2) {
              return reply;
            }

            tuning.size = Math.max(1, Math.floor(part.length / 2));

            const middle = Math.ceil(part.length / 2);
            const first = await send(part.slice(0, middle));

            if (!first.ok) {
              return first;
            }

            const second = await send(part.slice(middle));

            if (!second.ok) {
              return second;
            }

            return ok({
              inserted: first.data.inserted + second.data.inserted,
              updated: first.data.updated + second.data.updated,
              unchanged: first.data.unchanged + second.data.unchanged,
              conflicted: first.data.conflicted + second.data.conflicted,
              ...conflictKeysOf(
                [
                  ...(first.data.conflictKeys ?? []),
                  ...(second.data.conflictKeys ?? []),
                ].slice(0, 100),
              ),
              errors: [...first.data.errors, ...second.data.errors],
              warnings: [
                ...(first.data.warnings ?? []),
                ...(second.data.warnings ?? []),
              ],
              dryRun: first.data.dryRun,
            });
          };

          const flush = async () => {
            const started = performance.now();
            const reply = await send(batch);

            if (!reply.ok) {
              return reply;
            }

            const took = performance.now() - started;

            if (took > target) {
              tuning.size = Math.max(1, Math.floor(tuning.size / 2));
            } else if (took < target / 2 && tuning.size < ceiling) {
              tuning.size = Math.min(ceiling, tuning.size * 2);
            }

            sent += batch.length;
            rejected += reply.data.errors.length;
            batch = [];

            for (const error of reply.data.errors) {
              errors.push({ entity, ...error });
            }

            for (const warning of reply.data.warnings ?? []) {
              warnings.push({ entity, ...warning });
            }

            onBatch?.({ entity, items: sent, errors: rejected });

            return reply;
          };

          for await (const item of items) {
            batch.push(item);

            if (batch.length >= tuning.size) {
              const flushed = await flush();

              if (!flushed.ok) {
                return stop(flushed);
              }
            }
          }

          if (batch.length > 0) {
            const flushed = await flush();

            if (!flushed.ok) {
              return stop(flushed);
            }
          }
        }

        const finished = await hooked.finish(id);

        if (!finished.ok) {
          return stop(finished);
        }

        return ok({
          id,
          dryRun: start.dryRun === true,
          counts: finished.data,
          errors,
          warnings,
          suggestedBatchSize: tuning.size,
        });
      }),
    start: ({ organizationId, source, mapping }) =>
      call(
        "start_import",
        { tenant: organizationId, source, mapping: mapping ?? {} },
        (value) => idOf(value, "start_import"),
      ),
    mappings: {
      get: ({ organizationId, source }) =>
        call(
          "get_import_mapping",
          { tenant: organizationId, source },
          (value) =>
            value === null || value === undefined
              ? null
              : mappingOf(value, "get_import_mapping"),
        ),
      upsert: ({ organizationId, source, mapping, expectedVersion }) =>
        call(
          "save_import_mapping",
          {
            tenant: organizationId,
            source,
            mapping,
            expected_version: expectedVersion,
          },
          (value) => mappingOf(value, "save_import_mapping"),
        ),
      delete: ({ organizationId, source, expectedVersion }) =>
        call(
          "delete_import_mapping",
          { tenant: organizationId, source, expected_version: expectedVersion },
          (value) => value === true,
        ),
    },
    runs: {
      start: ({ organizationId, source, ...startOptions }) =>
        call(
          "start_import_run",
          { tenant: organizationId, source, options: startArg(startOptions) },
          (value) => idOf(value, "start_import_run"),
        ),
      get: (id) =>
        call("get_import_run", { id }, (value) =>
          runOf(value, "get_import_run"),
        ),
      list: ({ organizationId, ...listOptions }) =>
        call(
          "list_import_runs",
          {
            tenant: organizationId,
            filters: {
              ...(listOptions.source === undefined
                ? {}
                : { source: listOptions.source }),
              ...(listOptions.status === undefined
                ? {}
                : { status: listOptions.status }),
              limit: listOptions.limit ?? 50,
            },
          },
          (value) =>
            (Array.isArray(value) ? value : []).map((row) =>
              runOf(row, "list_import_runs"),
            ),
        ),
      page: runEntries.page,
      facets: runEntries.facets,
      count: runEntries.count,
      cancel: (id) =>
        call("cancel_import_run", { id }, (value) => value === true),
      revert: ({ id, batchSize = 500 }) => {
        const next = (): AsyncResult<ImportRevert> =>
          call("revert_import_run", { id, batch_size: batchSize }, (value) =>
            revertOf(value, "revert_import_run"),
          ).andThen(async (state) =>
            state.status === "reverting" ? next() : ok(state),
          );

        return next();
      },
      conflicts: ({ runId, entity, after, limit }) =>
        call(
          "list_import_conflicts",
          {
            run: runId,
            entity: entity ?? null,
            after: after ?? null,
            row_limit: limit ?? 100,
          },
          (value) => {
            const page = recordOf(value, "list_import_conflicts");

            return {
              rows: recordsOf(page["rows"], "list_import_conflicts").map(
                (row): ImportConflict => ({
                  entity: textOf(row["entity"]),
                  key: textOf(row["key"]),
                  code: textOf(row["code"]),
                  message: textOf(row["message"]),
                  createdAt: requiredInstant(row["createdAt"], "createdAt"),
                  resolvedAt: nullableInstant(row["resolvedAt"]),
                }),
              ),
              nextCursor: nullableText(page["next_cursor"]),
            };
          },
        ),
    },
    chunks: {
      store: ({ runId, entity, chunk, items }) =>
        call(
          "store_import_chunk",
          { run: runId, entity, chunk, items: items.map(itemArg) },
          (value) => value === true,
        ),
      process: ({ runId, entity, chunk }) =>
        call("process_import_chunk", { run: runId, entity, chunk }, (value) => {
          const row = recordOf(value, "process_import_chunk");

          if (row["skipped"] === true) {
            return { status: "skipped" as const };
          }

          if (row["waiting"] === true) {
            return { status: "waiting" as const };
          }

          return row["failed"] === true
            ? {
                status: "failed" as const,
                message: textOf(row["message"] ?? ""),
              }
            : {
                status: row["done"] === true ? "done" : "processed",
                inserted: toCount(row["inserted"]),
                updated: toCount(row["updated"]),
                unchanged: toCount(row["unchanged"]),
                conflicted: toCount(row["conflicted"]),
                errors: recordsOf(
                  row["errors"] ?? [],
                  "process_import_chunk",
                ).map((error) => ({
                  key: nullableText(error["key"]),
                  code: textOf(error["code"]),
                  message: textOf(error["message"]),
                })),
              };
        }),
      fail: ({ runId, entity, chunk, message, final }) =>
        call(
          "fail_import_chunk",
          { run: runId, entity, chunk, message, final: final === true },
          (value) => value === true,
        ),
      processDryRun: (runId) =>
        call("process_import_dry_run", { run: runId }, (value) => {
          const row = recordOf(value, "process_import_dry_run");

          return {
            processed: toCount(row["processed"]),
            failed: toCount(row["failed"]),
          };
        }),
      progress: (runId) =>
        call("import_chunk_progress", { run: runId }, (value) => {
          const row = recordOf(value, "import_chunk_progress");

          return {
            pending: toCount(row["pending"]),
            claimed: toCount(row["claimed"]),
            done: toCount(row["done"]),
            failed: toCount(row["failed"]),
            stagingClosed: row["stagingClosed"] === true,
          };
        }),
      closeStaging: (runId) =>
        call("close_import_staging", { run: runId }, (value) =>
          requiredInstant(value, "close_import_staging"),
        ),
    },
    markRunning: (id) =>
      call("mark_import_running", { id }, (value) => value === true),
    upsertBatch: ({ runId, entity, items }) =>
      call(
        "import_upsert_batch",
        { run: runId, entity, items: items.map(itemArg) },
        (value) => {
          const row = recordOf(value, "import_upsert_batch");

          return {
            inserted: toCount(row["inserted"]),
            updated: toCount(row["updated"]),
            unchanged: toCount(row["unchanged"]),
            conflicted: toCount(row["conflicted"]),
            ...conflictKeysOf(row["conflictKeys"]),
            errors: recordsOf(row["errors"], "import_upsert_batch").map(
              (error) => ({
                key: nullableText(error["key"]),
                code: textOf(error["code"]),
                message: textOf(error["message"]),
              }),
            ),
            warnings: recordsOf(
              row["warnings"] ?? [],
              "import_upsert_batch",
            ).map((warning) => ({
              key: nullableText(warning["key"]),
              code: textOf(warning["code"]),
              message: textOf(warning["message"]),
            })),
            dryRun: row["dryRun"] === true,
            ...dryRunKeysOf(row["keys"]),
          };
        },
      ),
    resolve: ({ runId, entity, keys }) =>
      call(
        "import_resolve",
        { run: runId, entity, keys: keys.map(keyArg) },
        (value) =>
          recordsOf(value, "import_resolve").map((row): ResolvedImportKey => ({
            key: textOf(row["key"]),
            scope: optionalText(row["scope"]) ?? "",
            role: optionalText(row["role"]) ?? "primary",
            subjectType: textOf(row["subjectType"]),
            subjectId: textOf(row["subjectId"]),
          })),
      ),
    finish: (runId) =>
      call("finish_import_run", { run: runId }, (value) => countsOf(value)),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Imports = withBlockHooks(client, options.hooks, {
    block: "imports",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
