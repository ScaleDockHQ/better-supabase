import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { RETENTION_KINDS } from "../../sql/modules/data-lifecycle-retention.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import {
  applyTemporal,
  blockCall,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
  toInstant,
} from "../shared.ts";

/** A kind the modules' purges look up; an app's own purges may use any other. */
export type RetentionKind = (typeof RETENTION_KINDS)[number] | (string & {});

export interface RetentionPolicy {
  readonly id: string;
  readonly kind: RetentionKind;
  /** Postgres interval text, such as `7 years`. */
  readonly keep: string;
  /** Set for one tenant's policy. */
  readonly organizationId: string | undefined;
  /** Set for the policy of a plan's tenants. */
  readonly plan: string | undefined;
  readonly updatedAt: Temporal.Instant;
}

export interface LegalHold {
  readonly id: string;
  /** Absent for a hold on every tenant. */
  readonly organizationId: string | undefined;
  /** Absent for a hold on every kind. */
  readonly kind: RetentionKind | undefined;
  readonly reason: string;
  readonly placedBy: string | undefined;
  readonly placedAt: Temporal.Instant;
  readonly releasedBy: string | undefined;
  readonly releasedAt: Temporal.Instant | undefined;
}

/**
 * Who a policy applies to: one tenant, a plan's tenants, or every tenant
 * (neither).
 */
export type RetentionScope =
  | { readonly organizationId: string; readonly plan?: never }
  | { readonly plan: string; readonly organizationId?: never }
  | { readonly organizationId?: never; readonly plan?: never };

/** What `purgeExpired` deleted. */
export interface ExpiredPurge {
  /**
   * Rows deleted per storage limitation kind (`applications`, `mail_tracking`,
   * `recordings`, `enrichments`), for the kinds whose module is installed and
   * that a policy names.
   */
  readonly deleted: Readonly<Record<string, number>>;
  /**
   * The Storage objects of the deleted recordings. Remove them with
   * `storage.from(bucket).remove([path])`: SQL cannot delete Storage objects.
   */
  readonly objects: readonly {
    readonly bucket: string;
    readonly path: string;
  }[];
}

/** What `applyRecordRetention` did, by record type. */
export interface RecordRetentionRun {
  /** Records anonymized or deleted per record type of `options.recordRetention`. */
  readonly applied: Readonly<Record<string, number>>;
  /**
   * Records a constraint stopped per record type, such as a deletion a foreign
   * key refused. They stay due and are tried again on the next run.
   */
  readonly skipped: Readonly<Record<string, number>>;
}

export interface RetentionOptions extends BlockTemporalOptions {
  /** A service-role transport: the functions are granted to `service_role` only. */
  readonly transport: BlockTransport;
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
}

export interface Retention {
  /**
   * Keeps `kind` for `keep` (an interval such as `7 years` or a
   * `Temporal.Duration`), replacing the scope's earlier policy. A purge keeps
   * rows for the policy whatever its own `older_than`.
   */
  setPolicy(input: {
    kind: RetentionKind;
    keep: Temporal.Duration | string;
    scope?: RetentionScope | undefined;
  }): AsyncResult<RetentionPolicy>;
  /** `false` when the scope had no policy for `kind`. */
  removePolicy(input: {
    kind: RetentionKind;
    scope?: RetentionScope | undefined;
  }): AsyncResult<boolean>;
  policies(kind?: RetentionKind): AsyncResult<readonly RetentionPolicy[]>;
  /**
   * Stops every purge (and the organization purge) from deleting what the hold
   * covers: one tenant or all, one kind or all.
   */
  placeHold(hold: {
    readonly reason: string;
    readonly organizationId?: string;
    readonly kind?: RetentionKind;
  }): AsyncResult<LegalHold>;
  /** `undefined` when no active hold has this id. */
  releaseHold(id: string): AsyncResult<LegalHold | undefined>;
  holds(options?: {
    readonly includeReleased?: boolean;
  }): AsyncResult<readonly LegalHold[]>;
  /**
   * Storage limitation (GDPR Art. 5(1)(e)): deletes at most `batch` (default 1000)
   * expired rows per kind of the `applications`, `mail_tracking`, `recordings`
   * and `enrichments` kinds whose module is installed. A kind without a policy
   * keeps its rows; a legal hold on the kind or a restriction of processing on
   * the row's record keeps the row. Run it from a cron.
   */
  purgeExpired(options?: {
    readonly batch?: number;
  }): AsyncResult<ExpiredPurge>;
  /**
   * Applies `blocks.data-lifecycle.options.recordRetention`: anonymizes or
   * deletes at most `batch` (default 1000) records per rule whose reference
   * date is older than the tenant's retention policy for the rule's kind, and
   * writes one `retention_log` row per record. A legal hold on the kind, the
   * record type's `held` column and a restriction of processing keep a record.
   * Run it from a cron until it returns zeros.
   */
  applyRecordRetention(options?: {
    readonly batch?: number;
  }): AsyncResult<RecordRetentionRun>;
}

function countsOf(value: unknown, at: string): Record<string, number> {
  const counts: Record<string, number> = {};

  for (const [key, item] of Object.entries(recordOf(value ?? {}, at))) {
    counts[key] = Number(item);
  }

  return counts;
}

function recordRunOf(value: unknown): RecordRetentionRun {
  const row = recordOf(value, "apply_record_retention");

  return {
    applied: countsOf(row["applied"], "apply_record_retention.applied"),
    skipped: countsOf(row["skipped"], "apply_record_retention.skipped"),
  };
}

function purgeOf(value: unknown): ExpiredPurge {
  const row = recordOf(value, "purge_expired_records");
  const deleted: Record<string, number> = {};
  const objects: { bucket: string; path: string }[] = [];

  for (const [key, item] of Object.entries(row)) {
    if (key === "objects") {
      if (Array.isArray(item)) {
        for (const object of item) {
          const entry = recordOf(object, "purge_expired_records.objects");

          objects.push({
            bucket: textOf(entry["bucket"]),
            path: textOf(entry["path"]),
          });
        }
      }
    } else {
      deleted[key] = Number(item);
    }
  }

  return { deleted, objects };
}

function policyOf(value: unknown): RetentionPolicy {
  const row = recordOf(value, "retention_policies");

  return {
    id: textOf(row["id"]),
    kind: textOf(row["kind"]),
    keep: textOf(row["keep"]),
    organizationId: optionalText(row["tenant_id"]),
    plan: optionalText(row["plan"]),
    updatedAt: toInstant(textOf(row["updated_at"])),
  };
}

function holdOf(value: unknown): LegalHold {
  const row = recordOf(value, "legal_holds");

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]),
    kind: optionalText(row["kind"]),
    reason: textOf(row["reason"]),
    placedBy: optionalText(row["placed_by"]),
    placedAt: toInstant(textOf(row["placed_at"])),
    releasedBy: optionalText(row["released_by"]),
    releasedAt: optionalInstant(row["released_at"]),
  };
}

/** Retention policies and legal holds, as the service role. */
export function createRetention(options: RetentionOptions): Retention {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const scoped = (scope: RetentionScope = {}) => ({
    tenant: scope.organizationId,
    plan: scope.plan,
  });

  return {
    setPolicy: ({ kind, keep, scope }) =>
      call(
        "set_retention_policy",
        { kind, keep: String(keep), ...scoped(scope) },
        policyOf,
      ),
    removePolicy: ({ kind, scope }) =>
      call(
        "delete_retention_policy",
        { kind, ...scoped(scope) },
        (value) => value === true,
      ),
    policies: (kind) =>
      call("list_retention_policies", { kind }, (value) =>
        recordsOf(value, "list_retention_policies").map(policyOf),
      ),
    placeHold: (hold) =>
      call(
        "place_legal_hold",
        { reason: hold.reason, tenant: hold.organizationId, kind: hold.kind },
        holdOf,
      ),
    releaseHold: (id) =>
      call("release_legal_hold", { id }, (value) =>
        isRecord(value) ? holdOf(value) : undefined,
      ),
    holds: (request = {}) =>
      call(
        "list_legal_holds",
        { include_released: request.includeReleased ?? false },
        (value) => recordsOf(value, "list_legal_holds").map(holdOf),
      ),
    purgeExpired: (request = {}) =>
      call("purge_expired_records", { batch: request.batch ?? 1000 }, purgeOf),
    applyRecordRetention: (request = {}) =>
      call(
        "apply_record_retention",
        { batch: request.batch ?? 1000 },
        recordRunOf,
      ),
  };
}
