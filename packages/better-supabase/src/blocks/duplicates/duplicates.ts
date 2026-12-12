import type { BlockHooks } from "../../core/block-hooks.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { BlockOptions, CursorPageOptions, RecordRef } from "../shared.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

/** Options for {@link createDuplicates}. */
export interface DuplicatesOptions extends BlockOptions {
  /** `before` and `after` hooks per method (ADR 0015). */
  readonly hooks?: NoInfer<BlockHooks<Duplicates>>;
  /** Receives an error a hook throws. */
  readonly logger?: Logger;
}

/**
 * Where a candidate pair stands: `open` waits for a decision, `rejected` was
 * dismissed, `merged` was folded together and `stale` named a record another
 * merge folded away.
 */
export type DuplicateCandidateStatus = "open" | "rejected" | "merged" | "stale";

/** Two records of one type that agree on a match key. */
export interface DuplicateCandidate {
  readonly id: string;
  readonly organizationId: string;
  readonly subjectType: string;
  /** The two records, in id order. */
  readonly recordA: string;
  readonly recordB: string;
  /** The match columns that agree. */
  readonly reasons: readonly string[];
  readonly status: DuplicateCandidateStatus;
  readonly decidedBy?: string;
  readonly decidedAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
}

/** The audit row of one merge, and the redirect from the merged id. */
export interface DuplicateMerge {
  readonly id: string;
  readonly organizationId: string;
  readonly subjectType: string;
  readonly survivorId: string;
  readonly mergedId: string;
  /**
   * The merged record as it was. Only a caller with `duplicates.merge` sees it,
   * in a list.
   */
  readonly snapshot?: Readonly<Record<string, unknown>>;
  readonly mergedBy?: string;
  readonly mergedAt: Temporal.Instant;
}

/** Where a record id leads once merges are followed. */
export interface ResolvedRecord {
  readonly record: RecordRef;
  /** `true` when the requested id was merged into another. */
  readonly merged: boolean;
  /** The id that was asked about. */
  readonly requestedId: string;
}

/** Options for {@link Duplicates.scan}. */
export interface ScanDuplicatesOptions {
  /** One record type; all configured types when absent. */
  readonly subjectType?: string;
  /** The most pairs one match key adds in one call. Default 1000. */
  readonly maxPairs?: number;
}

/**
 * Options for {@link Duplicates.candidates}. `limit` defaults to 50 and is at
 * most 200; `cursor` is the previous page's `nextCursor`.
 */
export interface DuplicateCandidatesOptions extends CursorPageOptions<string> {
  readonly subjectType?: string;
  /** Default `open`. */
  readonly status?: DuplicateCandidateStatus;
}

/**
 * Options for {@link Duplicates.merges}. `limit` defaults to 50 and is at most
 * 200; `cursor` is the previous page's `nextCursor`.
 */
export interface DuplicateMergesOptions extends CursorPageOptions<string> {
  readonly subjectType?: string;
}

/** One page of a duplicates list, newest first. */
export interface DuplicatesPage<T> {
  readonly items: readonly T[];
  /** The opaque cursor of the next page, or null on the last one. */
  readonly nextCursor: string | null;
}

/**
 * Duplicate detection and merge: scan record types for pairs that agree on a
 * match key, decide each pair, and fold one record into the other with every
 * reference moved in one transaction.
 */
export interface Duplicates {
  /**
   * Queues a candidate for each pair that agrees on a match key. Pairs already
   * decided stay decided. Returns how many candidates it added or widened.
   */
  scan(
    input: { organizationId: string } & ScanDuplicatesOptions,
  ): AsyncResult<number>;
  /** The candidate pairs the caller can read both records of, a page at a time. */
  candidates(
    input: { organizationId: string } & DuplicateCandidatesOptions,
  ): AsyncResult<DuplicatesPage<DuplicateCandidate>>;
  /** Marks a candidate as not a duplicate, so a scan does not queue it again. */
  dismiss(candidateId: string): AsyncResult<DuplicateCandidate>;
  /**
   * Folds `drop` into `keep`: declared references, installed modules' rows and
   * `fill` columns move to `keep`, and the merge is recorded with a redirect
   * from `drop`.
   */
  merge(input: {
    organizationId: string;
    keep: RecordRef;
    drop: string;
  }): AsyncResult<DuplicateMerge>;
  /** Merges an open candidate into `keep`, one of its two records. */
  mergeCandidate(input: {
    candidateId: string;
    keep: string;
  }): AsyncResult<DuplicateMerge>;
  /** Follows a merged id to the record that survived. */
  resolve(input: {
    organizationId: string;
    record: RecordRef;
  }): AsyncResult<ResolvedRecord>;
  /** The merges of an organization, newest first, a page at a time. */
  merges(
    input: { organizationId: string } & DuplicateMergesOptions,
  ): AsyncResult<DuplicatesPage<DuplicateMerge>>;
}

const STATUSES: readonly DuplicateCandidateStatus[] = [
  "open",
  "rejected",
  "merged",
  "stale",
];

function candidateOf(value: unknown, fn: string): DuplicateCandidate {
  const row = recordOf(value, fn);
  const decidedBy = optionalText(row["decidedBy"]);
  const decidedAt = optionalInstant(row["decidedAt"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    subjectType: textOf(row["subjectType"]),
    recordA: textOf(row["recordA"]),
    recordB: textOf(row["recordB"]),
    reasons: Array.isArray(row["reasons"]) ? row["reasons"].map(textOf) : [],
    status: enumOrThrow(row["status"], STATUSES, "candidate status"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(decidedBy === undefined ? {} : { decidedBy }),
    ...(decidedAt === undefined ? {} : { decidedAt }),
  };
}

function mergeOf(value: unknown, fn: string): DuplicateMerge {
  const row = recordOf(value, fn);
  const snapshot = row["snapshot"];
  const mergedBy = optionalText(row["mergedBy"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    subjectType: textOf(row["subjectType"]),
    survivorId: textOf(row["survivorId"]),
    mergedId: textOf(row["mergedId"]),
    mergedAt: requiredInstant(row["mergedAt"], "mergedAt"),
    ...(snapshot === null || snapshot === undefined
      ? {}
      : { snapshot: recordOf(snapshot, fn) }),
    ...(mergedBy === undefined ? {} : { mergedBy }),
  };
}

function pageOf<T>(
  value: unknown,
  fn: string,
  itemOf: (row: unknown) => T,
): DuplicatesPage<T> {
  const row = recordOf(value, fn);

  return {
    items: recordsOf(row["items"], fn).map((item) => itemOf(item)),
    nextCursor: optionalText(row["nextCursor"]) ?? null,
  };
}

/**
 * Creates the `duplicates` client over the module's functions.
 *
 * @example
 *   ```ts
 *   const duplicates = createDuplicates({
 *     transport: sqlTransport(ctx.postgres),
 *   });
 *   await duplicates.scan({
 *     organizationId: orgId,
 *     subjectType: "customer",
 *   });
 *   const queue = await duplicates.candidates({ organizationId: orgId });
 *   await duplicates.mergeCandidate({
 *     candidateId: queue.value.items[0].id,
 *     keep: keepId,
 *   });
 *   ```;
 */
export function createDuplicates(options: DuplicatesOptions): Duplicates {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const client: Duplicates = {
    scan: ({ organizationId, ...scan }) =>
      call(
        "scan_duplicates",
        {
          tenant: organizationId,
          subject_type: scan.subjectType ?? null,
          max_pairs: scan.maxPairs ?? null,
        },
        (value) => {
          const added = recordOf(value, "scan_duplicates")["added"];

          return typeof added === "number" ? added : Number(added);
        },
      ),
    candidates: ({ organizationId, ...list }) =>
      call(
        "list_duplicate_candidates",
        {
          tenant: organizationId,
          subject_type: list.subjectType ?? null,
          status: list.status ?? null,
          page_size: list.limit ?? null,
          cursor: list.cursor ?? null,
        },
        (value) =>
          pageOf(value, "list_duplicate_candidates", (row) =>
            candidateOf(row, "list_duplicate_candidates"),
          ),
      ),
    dismiss: (candidateId) =>
      call("dismiss_duplicate", { candidate_id: candidateId }, (value) =>
        candidateOf(value, "dismiss_duplicate"),
      ),
    merge: ({ organizationId, keep, drop }) =>
      call(
        "merge_duplicates",
        {
          tenant: organizationId,
          subject_type: keep.type,
          keep: keep.id,
          drop,
        },
        (value) => mergeOf(value, "merge_duplicates"),
      ),
    mergeCandidate: ({ candidateId, keep }) =>
      call(
        "merge_duplicate_candidate",
        { candidate_id: candidateId, keep },
        (value) => mergeOf(value, "merge_duplicate_candidate"),
      ),
    resolve: ({ organizationId, record }) =>
      call(
        "resolve_merged_record",
        {
          tenant: organizationId,
          subject_type: record.type,
          subject_id: record.id,
        },
        (value) => {
          const row = recordOf(value, "resolve_merged_record");

          return {
            record: {
              type: textOf(row["subjectType"]),
              id: textOf(row["subjectId"]),
            },
            merged: row["merged"] === true,
            requestedId: textOf(row["requestedId"]),
          };
        },
      ),
    merges: ({ organizationId, ...list }) =>
      call(
        "list_duplicate_merges",
        {
          tenant: organizationId,
          subject_type: list.subjectType ?? null,
          page_size: list.limit ?? null,
          cursor: list.cursor ?? null,
        },
        (value) =>
          pageOf(value, "list_duplicate_merges", (row) =>
            mergeOf(row, "list_duplicate_merges"),
          ),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "duplicates",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
