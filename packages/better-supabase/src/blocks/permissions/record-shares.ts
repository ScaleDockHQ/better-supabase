import type { AsyncResult } from "../../core/result.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { AccessCallOptions } from "./permissions.ts";

import {
  enumOrThrow,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

/** What a share allows on its record: `write` includes `read`, never delete. */
export const RECORD_SHARE_LEVELS = ["read", "write"] as const;

export type RecordShareLevel = (typeof RECORD_SHARE_LEVELS)[number];

/** One internal share of a record with one member of the organization. */
export interface RecordShare {
  readonly id: string;
  readonly organizationId: string;
  readonly record: RecordRef;
  /** The member the record is shared with. */
  readonly userId: string;
  readonly level: RecordShareLevel;
  readonly grantedBy?: string;
  /** After this instant the share grants nothing. */
  readonly expiresAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
}

export interface ShareRecordInput {
  readonly record: RecordRef;
  /** The member to share with; they must belong to the organization. */
  readonly userId: string;
  /** Default `read`. */
  readonly level?: RecordShareLevel;
  /** Default: the share does not expire. */
  readonly expiresAt?: Temporal.Instant;
}

/**
 * Internal per-record shares (`share_record` and its siblings): a member reads
 * or changes one record without holding the role that would let them. A share
 * never deletes and never crosses organizations. Needs the record type's share
 * permission (`tasks.share` for a task).
 */
export interface RecordShares {
  /**
   * Shares a record with a member. Sharing it again replaces the level and the
   * expiry.
   */
  shareRecord(
    input: ShareRecordInput & AccessCallOptions,
  ): AsyncResult<RecordShare>;
  /** Takes a share back; `false` when it is gone or not the caller's to remove. */
  revokeRecordShare(shareId: string): AsyncResult<boolean>;
  /** The shares on one record, expired ones included. */
  recordShares(record: RecordRef): AsyncResult<readonly RecordShare[]>;
  /** The live shares the caller holds, optionally of one record type. */
  sharedWithMe(input?: {
    readonly type?: string;
  }): AsyncResult<readonly RecordShare[]>;
}

export function recordShareOf(value: unknown, fn: string): RecordShare {
  const row = recordOf(value, fn);
  const grantedBy = optionalText(row["grantedBy"]);
  const expiresAt = optionalInstant(row["expiresAt"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    record: { type: textOf(row["subjectType"]), id: textOf(row["subjectId"]) },
    userId: textOf(row["userId"]),
    level: enumOrThrow(row["level"], RECORD_SHARE_LEVELS, "share level"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(grantedBy === undefined ? {} : { grantedBy }),
    ...(expiresAt === undefined ? {} : { expiresAt }),
  };
}

export const recordSharesOf = (
  value: unknown,
  fn: string,
): readonly RecordShare[] =>
  recordsOf(value, fn).map((row) => recordShareOf(row, fn));
