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
import type { JobRef, JobSource } from "../../core/jobs.ts";
import type { Logger } from "../../core/logger.ts";
import type { StorageBucketApi } from "../../storage/storage-api.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { jobRef, jobResultOf } from "../../core/jobs.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { sleep } from "../../core/sleep.ts";
import { temporal } from "../../core/temporal-required.ts";
import { fromStorageError } from "../../storage/errors.ts";
import {
  applyTemporal,
  blockCall,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  stringsOf,
  textOf,
  toInstant,
} from "../shared.ts";
import { subjectRequestListSurface } from "./lists.ts";

interface StorageReply<T> {
  readonly data: T | null;
  readonly error: unknown;
}

/** An entry of `storage.from(bucket).list(prefix)`; folders have no `id`. */
export interface StorageEntry {
  readonly name: string;
  readonly id: string | null;
}

/** The `supabase.storage.from(bucket)` methods the lifecycle blocks use. */
export interface LifecycleBucket {
  upload(
    path: string,
    body: Blob,
    options?: { contentType?: string; upsert?: boolean },
  ): PromiseLike<StorageReply<unknown>>;
  createSignedUrl(
    path: string,
    expiresIn: number,
    options?: { download?: string | boolean },
  ): PromiseLike<StorageReply<{ readonly signedUrl: string }>>;
  list(
    path?: string,
    options?: { limit?: number; offset?: number },
  ): PromiseLike<StorageReply<readonly StorageEntry[]>>;
  /**
   * Storage-js's list v2. When present, the purger walks folders with it, by
   * cursor, instead of `list` with offsets.
   */
  listV2?: StorageBucketApi["listV2"];
  remove(paths: string[]): PromiseLike<StorageReply<unknown>>;
}

/** `supabase.storage`, typed structurally. */
export interface LifecycleStorage {
  from(bucket: string): LifecycleBucket;
}

export type DataExportStatus = "pending" | "running" | "ready" | "failed";

export type DataExportFormat = "ndjson" | "csv";

export interface DataExport {
  readonly id: string;
  /** `record` is one `config.recordTypes` record, from `requestSubjectExport`. */
  readonly subject: "user" | "organization" | "record";
  readonly userId: string | undefined;
  readonly organizationId: string | undefined;
  /** Subject `record`: its `config.recordTypes` type and id. */
  readonly subjectType: string | undefined;
  readonly subjectId: string | undefined;
  /** The file format the export asked for; `undefined` uses the export job's. */
  readonly format: DataExportFormat | undefined;
  readonly status: DataExportStatus;
  readonly bucket: string;
  /**
   * Object paths, one file per table: `{id}/{schema.table}.ndjson` (or `.csv`),
   * then the metadata files and `skipped.json` when the exporter wrote them.
   */
  readonly files: readonly string[];
  readonly error: string | undefined;
  readonly requestedBy: string | undefined;
  readonly requestedAt: Temporal.Instant;
  readonly completedAt: Temporal.Instant | undefined;
  /** After this the files are no longer served. */
  readonly expiresAt: Temporal.Instant | undefined;
}

export interface OrganizationDeletion {
  readonly organizationId: string;
  readonly requestedBy: string | undefined;
  readonly requestedAt: Temporal.Instant;
  readonly purgeAfter: Temporal.Instant;
  readonly cancelledAt: Temporal.Instant | undefined;
  readonly purgedAt: Temporal.Instant | undefined;
}

export interface DataExportDownload {
  readonly export: DataExport;
  /**
   * One signed URL per file, keyed by the table it holds. `table` is the file
   * name for `skipped.json` and the metadata files.
   */
  readonly files: readonly { readonly table: string; readonly url: string }[];
}

export interface DataLifecycleOptions extends BlockTemporalOptions {
  /** The caller's transport (`rpcTransport(supabase)`). */
  readonly transport: BlockTransport;
  /** The caller's `supabase.storage`, for `download`. */
  readonly storage?: LifecycleStorage;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`. Default `better_supabase`.
   */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /** Lifetime of a signed download URL in seconds. Default 300. */
  readonly downloadTtl?: number;
  /** `withBlockHooks` hooks around the methods (ADR 0015). */
  readonly hooks?: NoInfer<BlockHooks<DataLifecycle>>;
  /** Receives the errors `after` hooks throw. */
  readonly logger?: Logger;
}

/**
 * The kind of a data subject request (GDPR Arts. 15 to 18, 20 and 21):
 * `restriction` asks to restrict processing (Art. 18), `objection` objects to
 * processing (Art. 21).
 */
export type DataSubjectRequestKind =
  | "access"
  | "erasure"
  | "rectification"
  | "portability"
  | "restriction"
  | "objection";

/**
 * What an erasure did, by `schema.table`, as the number of rows (ADR 0903):
 * `removed` were deleted, `blanked` kept their row and lost their personal
 * columns, `kept` were left because a legal duty requires the record, and
 * `held` were left because a legal hold covers them.
 */
export interface ErasureResult {
  readonly removed: Readonly<Record<string, number>>;
  readonly blanked: Readonly<Record<string, number>>;
  readonly kept: Readonly<Record<string, number>>;
  readonly held: Readonly<Record<string, number>>;
}

/** Where a data subject request stands. */
export type DataSubjectRequestStatus =
  | "received"
  | "verified"
  | "fulfilled"
  | "refused";

const REQUEST_KINDS: readonly DataSubjectRequestKind[] = [
  "access",
  "erasure",
  "rectification",
  "portability",
  "restriction",
  "objection",
];

const REQUEST_STATUSES: readonly DataSubjectRequestStatus[] = [
  "received",
  "verified",
  "fulfilled",
  "refused",
];

/** One data subject request with its deadline. */
export interface DataSubjectRequest {
  readonly id: string;
  readonly organizationId: string;
  readonly kind: DataSubjectRequestKind;
  /** Who asked: an email address or a name. */
  readonly requester: string;
  /** The record the request is about, when it names one. */
  readonly subjectType: string | undefined;
  readonly subjectId: string | undefined;
  readonly details: string | undefined;
  readonly status: DataSubjectRequestStatus;
  readonly receivedAt: Temporal.Instant;
  /** One calendar month after receipt, or three months after it once extended. */
  readonly dueAt: Temporal.Instant;
  readonly extendedAt: Temporal.Instant | undefined;
  readonly extensionReason: string | undefined;
  readonly verifiedAt: Temporal.Instant | undefined;
  readonly verifiedBy: string | undefined;
  readonly verificationMethod: string | undefined;
  /** The record export an access or portability request started. */
  readonly exportId: string | undefined;
  /** What was done, or why the request was refused. */
  readonly resolution: string | undefined;
  readonly closedAt: Temporal.Instant | undefined;
  /**
   * When a fulfilled restriction request restricted its record (Art. 18).
   * Erasure and the module's purges leave the record alone until `liftedAt`.
   */
  readonly restrictedAt: Temporal.Instant | undefined;
  /** When the restriction was lifted. */
  readonly liftedAt: Temporal.Instant | undefined;
  /** When the subject was told the restriction ends (Art. 18(3)). */
  readonly subjectNotifiedAt: Temporal.Instant | undefined;
  /** Why the restriction was lifted. */
  readonly liftReason: string | undefined;
  /** Only on `subjectRequestPage` rows: open and past its due date. */
  readonly overdue: boolean | undefined;
}

export interface DataLifecycle {
  /**
   * Exports the caller's data, or a tenant's with `organizationId` (needs
   * `data_lifecycle.export`).
   */
  requestExport(options?: {
    readonly organizationId?: string;
  }): AsyncResult<DataExport>;
  /**
   * Exports one `config.recordTypes` record: its row, with encrypted columns
   * decrypted as the caller (and audited when the table audits reads), and
   * every installed block's rows attached to it. Needs `data_lifecycle.export`
   * in the record's tenant or the record's `manage` action.
   */
  requestSubjectExport(
    input: { subjectType: string; subjectId: string } & {
      readonly format?: DataExportFormat;
    },
  ): AsyncResult<DataExport>;
  /**
   * `requestExport` as a job (ADR 0852): `{ jobId: "export:<id>" }`, read back
   * with `jobs.get`.
   */
  startExportJob(options?: {
    readonly organizationId?: string;
  }): AsyncResult<JobRef>;
  /**
   * The `export` job kind for `createJobs`: an export the caller can see, as a
   * job result. `result` holds the export once it is `ready` (fetch the files
   * with `download`), `error` the reason it failed. `null` for an id the caller
   * cannot see.
   */
  readonly jobs: JobSource;
  /** The caller's exports, or a tenant's, newest first. */
  exports(organizationId?: string): AsyncResult<readonly DataExport[]>;
  /** Signed URLs for a ready export's files. */
  download(exportId: string): AsyncResult<DataExportDownload>;
  /**
   * Requests an export, waits until it is ready and returns its signed URLs: a
   * "download my data" button in one call. It polls `exports` every
   * `intervalMs` (default 1000) for at most `timeoutMs` (default 30000), and
   * fails with `invalid_request` and the hint `DATA_EXPORT_FAILED` or
   * `DATA_EXPORT_NOT_READY`. The export keeps running after a timeout; fetch it
   * later with `exports` and `download`.
   */
  exportNow(options?: {
    readonly organizationId?: string;
    readonly timeoutMs?: number;
    readonly intervalMs?: number;
  }): AsyncResult<DataExportDownload>;
  /**
   * Disables the tenant and schedules its purge after `grace` (an interval such
   * as `30 days` or a `Temporal.Duration`; default the module's `grace`
   * option). Needs `organization.delete`.
   */
  requestOrganizationDeletion(input: {
    organizationId: string;
    options?: { readonly grace?: Temporal.Duration | string } | undefined;
  }): AsyncResult<OrganizationDeletion>;
  /** The requester or an owner cancels; `undefined` when nothing is pending. */
  cancelOrganizationDeletion(
    organizationId: string,
  ): AsyncResult<OrganizationDeletion | undefined>;
  /** The pending deletion, for members of the organization. */
  organizationDeletion(
    organizationId: string,
  ): AsyncResult<OrganizationDeletion | undefined>;
  /**
   * The pending deletions of several organizations in one call, for their
   * members, soonest purge first. Organizations without a pending deletion, or
   * that the caller is not a member of, are left out. At most 1000
   * organizations per call.
   */
  organizationDeletions(
    organizationIds: readonly string[],
  ): AsyncResult<OrganizationDeletion[]>;
  /**
   * Opens a data subject request due one calendar month after receipt. Needs
   * `data_lifecycle.export`. Name the record in `subject` for an access or
   * portability request, which is fulfilled through its record export, and for
   * a restriction request, which restricts that record.
   */
  openDataSubjectRequest(request: {
    readonly organizationId: string;
    readonly kind: DataSubjectRequestKind;
    readonly requester: string;
    readonly subject?: { readonly type: string; readonly id: string };
    readonly details?: string;
  }): AsyncResult<DataSubjectRequest>;
  /** Records how the requester's identity was checked. */
  verifyDataSubjectRequest(input: {
    requestId: string;
    method: string;
  }): AsyncResult<DataSubjectRequest>;
  /** Extends the due date to three months after receipt; once per request. */
  extendDataSubjectRequest(input: {
    requestId: string;
    reason: string;
  }): AsyncResult<DataSubjectRequest>;
  /**
   * Fulfils a verified request. Access and portability start the NDJSON export
   * of the named record. Erasure, rectification, restriction and objection need
   * a `resolution`. An erasure fails while a legal hold covers every kind of
   * record or the record's processing is restricted (`DSAR_RESTRICTED`). A
   * restriction marks the named record restricted until
   * `liftDataSubjectRestriction`.
   */
  fulfilDataSubjectRequest(input: {
    requestId: string;
    resolution?: string | undefined;
  }): AsyncResult<DataSubjectRequest>;
  /**
   * Runs a verified, open erasure request over every installed module's tables
   * that declare an erase mode, and returns what was removed, blanked, kept and
   * held. A table under a legal hold is left untouched and listed in `held`. A
   * record under an active restriction fails with a `conflict` and the hint
   * `DSAR_RESTRICTED`. The request stays open: close it with
   * `fulfilDataSubjectRequest`.
   */
  executeErasure(input: { requestId: string }): AsyncResult<ErasureResult>;
  /**
   * Lifts the restriction a fulfilled restriction request placed (Art. 18(3)).
   * `notifiedAt` is when the subject was told the restriction ends and may not
   * be in the future (`DSAR_NOT_NOTIFIED`); `reason` says which ground ended.
   */
  liftDataSubjectRestriction(input: {
    requestId: string;
    notifiedAt: Temporal.Instant;
    reason: string;
  }): AsyncResult<DataSubjectRequest>;
  /** Refuses a request with the reason the requester receives. */
  refuseDataSubjectRequest(input: {
    requestId: string;
    reason: string;
  }): AsyncResult<DataSubjectRequest>;
  /**
   * One keyset page of the data subject requests. `filters` takes `status` and
   * `kind` as lists, `open` and `overdue`; `q` searches the subject id and
   * requester.
   */
  subjectRequestPage(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<DataSubjectRequest>>;
  /** The values of each facet (`status`, `kind`) and how many rows hold each. */
  subjectRequestFacets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many rows match the page's filters. */
  subjectRequestCount(
    options: CountOptions & RequiredTenantOption,
  ): AsyncResult<Count>;
  /** One data subject request by id, or a `not_found` error. */
  getSubjectRequest(requestId: string): AsyncResult<DataSubjectRequest>;
}

function counts(value: unknown): Readonly<Record<string, number>> {
  const out: Record<string, number> = {};

  if (isRecord(value)) {
    for (const [table, count] of Object.entries(value)) {
      out[table] = Number(count);
    }
  }

  return out;
}

function erasureOf(row: Record<string, unknown>): ErasureResult {
  return {
    removed: counts(row["removed"]),
    blanked: counts(row["blanked"]),
    kept: counts(row["kept"]),
    held: counts(row["held"]),
  };
}

const EXPORT_SUBJECTS: readonly DataExport["subject"][] = [
  "user",
  "organization",
  "record",
];

const EXPORT_FORMATS: readonly DataExportFormat[] = ["ndjson", "csv"];

const EXPORT_STATUSES: readonly DataExportStatus[] = [
  "pending",
  "running",
  "ready",
  "failed",
];

export function exportOf(value: unknown): DataExport {
  const row = recordOf(value, "data_exports");

  const status = EXPORT_STATUSES.find(
    (candidate) => candidate === row["status"],
  );

  if (status === undefined) {
    throw new TypeError(
      `Unknown export status ${JSON.stringify(row["status"])}`,
    );
  }

  return {
    id: textOf(row["id"]),
    subject:
      EXPORT_SUBJECTS.find((candidate) => candidate === row["subject"]) ??
      "user",
    userId: optionalText(row["user_id"]),
    organizationId: optionalText(row["tenant_id"]),
    subjectType: optionalText(row["subject_type"]),
    subjectId: optionalText(row["subject_id"]),
    format: EXPORT_FORMATS.find((candidate) => candidate === row["format"]),
    status,
    bucket: textOf(row["bucket"]),
    files: stringsOf(row["files"]),
    error: optionalText(row["error"]),
    requestedBy: optionalText(row["requested_by"]),
    requestedAt: toInstant(textOf(row["requested_at"])),
    completedAt: optionalInstant(row["completed_at"]),
    expiresAt: optionalInstant(row["expires_at"]),
  };
}

export function deletionOf(value: unknown): OrganizationDeletion {
  const row = recordOf(value, "organization_deletions");

  return {
    organizationId: textOf(row["tenant_id"]),
    requestedBy: optionalText(row["requested_by"]),
    requestedAt: toInstant(textOf(row["requested_at"])),
    purgeAfter: toInstant(textOf(row["purge_at"])),
    cancelledAt: optionalInstant(row["cancelled_at"]),
    purgedAt: optionalInstant(row["purged_at"]),
  };
}

function enumOf<T extends string>(
  value: unknown,
  allowed: readonly T[],
  what: string,
): T {
  const found = allowed.find((candidate) => candidate === value);

  if (found === undefined) {
    throw new TypeError(`Unknown ${what} ${JSON.stringify(value)}`);
  }

  return found;
}

function requestOf(value: unknown): DataSubjectRequest {
  const row = recordOf(value, "data_subject_requests");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["tenant_id"]),
    kind: enumOf(row["kind"], REQUEST_KINDS, "request kind"),
    requester: textOf(row["requester"]),
    subjectType: optionalText(row["subject_type"]),
    subjectId: optionalText(row["subject_id"]),
    details: optionalText(row["details"]),
    status: enumOf(row["status"], REQUEST_STATUSES, "request status"),
    receivedAt: toInstant(textOf(row["received_at"])),
    dueAt: toInstant(textOf(row["due_at"])),
    extendedAt: optionalInstant(row["extended_at"]),
    extensionReason: optionalText(row["extension_reason"]),
    verifiedAt: optionalInstant(row["verified_at"]),
    verifiedBy: optionalText(row["verified_by"]),
    verificationMethod: optionalText(row["verification_method"]),
    exportId: optionalText(row["export_id"]),
    resolution: optionalText(row["resolution"]),
    closedAt: optionalInstant(row["closed_at"]),
    restrictedAt: optionalInstant(row["restricted_at"]),
    liftedAt: optionalInstant(row["lifted_at"]),
    subjectNotifiedAt: optionalInstant(row["subject_notified_at"]),
    liftReason: optionalText(row["lift_reason"]),
    overdue: typeof row["overdue"] === "boolean" ? row["overdue"] : undefined,
  };
}

const optionalDeletion = (value: unknown): OrganizationDeletion | undefined =>
  isRecord(value) ? deletionOf(value) : undefined;

export function stored<T>(
  reply: PromiseLike<StorageReply<T>>,
): AsyncResult<NonNullable<T>> {
  return AsyncResult.from(async () => {
    try {
      const { data, error } = await reply;

      if (error) {
        return err(fromStorageError(error, "storage.objects"));
      }

      if (data === null || data === undefined) {
        return err(dbError("network", "Storage returned no data"));
      }

      return ok(data);
    } catch (cause) {
      return err(fromStorageError(cause, "storage.objects"));
    }
  });
}

/**
 * The table a file holds: `{id}/public.projects.ndjson` gives
 * `public.projects`.
 */
const tableOf = (path: string): string =>
  path.slice(path.lastIndexOf("/") + 1).replace(/\.(ndjson|csv)$/, "");

/** Exports and organization deletion as the caller. */
export function createDataLifecycle(
  options: DataLifecycleOptions,
): DataLifecycle {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const ttl = options.downloadTtl ?? 300;

  const jobs: JobSource = {
    get: (id) =>
      call("get_data_export", { id }, (value) =>
        isRecord(value) ? exportOf(value) : null,
      ).map((found) =>
        found === null
          ? null
          : jobResultOf("export", found.id, {
              status: found.status === "ready" ? "completed" : found.status,
              ...(found.status === "ready" ? { result: found } : {}),
              ...(found.status === "failed"
                ? {
                    error: dbError(
                      "raised",
                      found.error ?? "The export failed",
                      { hint: "DATA_EXPORT_FAILED" },
                    ),
                  }
                : {}),
            }),
      ),
  };

  const subjectRequestList = entityList<
    DataSubjectRequest,
    RequiredTenantOption
  >({
    entity: "data subject request",
    surface: subjectRequestListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_data_subject_requests",
    rowOf: (row) => requestOf(row),
  });

  const client: DataLifecycle = {
    subjectRequestPage: (page) => subjectRequestList.page(page),
    subjectRequestFacets: (facets) => subjectRequestList.facets(facets),
    subjectRequestCount: (count) => subjectRequestList.count(count),
    getSubjectRequest: (requestId) =>
      call("get_data_subject_request", { request_id: requestId }, requestOf),
    startExportJob: (request = {}) =>
      call(
        "request_data_export",
        request.organizationId === undefined
          ? { subject: "user" }
          : { subject: "organization", tenant: request.organizationId },
        exportOf,
      ).map((started) => jobRef("export", started.id)),
    jobs,
    requestExport: (request = {}) =>
      call(
        "request_data_export",
        request.organizationId === undefined
          ? { subject: "user" }
          : { subject: "organization", tenant: request.organizationId },
        exportOf,
      ),
    requestSubjectExport: ({ subjectType, subjectId, ...request }) =>
      call(
        "request_subject_export",
        {
          subject_type: subjectType,
          subject_id: subjectId,
          format: request.format ?? "ndjson",
        },
        exportOf,
      ),
    exports: (organizationId) =>
      call("list_data_exports", { tenant: organizationId }, (value) =>
        recordsOf(value, "list_data_exports").map(exportOf),
      ),
    download: (exportId) =>
      call("get_data_export", { id: exportId }, (value) => value).andThen(
        async (value) => {
          if (!isRecord(value)) {
            return err(
              dbError("not_found", "No export you can see has this id", {
                hint: "DATA_EXPORT_NOT_FOUND",
              }),
            );
          }

          const found = exportOf(value);

          if (found.status !== "ready") {
            return err(
              dbError("invalid_request", "The export is not ready", {
                hint: "DATA_EXPORT_NOT_READY",
              }),
            );
          }

          if (!options.storage) {
            return err(
              dbError(
                "invalid_request",
                "Pass storage to createDataLifecycle to download exports",
              ),
            );
          }

          const bucket = options.storage.from(found.bucket);
          const files: { table: string; url: string }[] = [];

          for (const path of found.files) {
            const signed = await stored(
              bucket.createSignedUrl(path, ttl, { download: true }),
            );

            if (!signed.ok) {
              return signed;
            }

            files.push({ table: tableOf(path), url: signed.data.signedUrl });
          }

          return ok({ export: found, files });
        },
      ),
    requestOrganizationDeletion: ({ organizationId, options: request = {} }) =>
      call(
        "request_organization_deletion",
        {
          tenant: organizationId,
          grace:
            request.grace === undefined ? undefined : String(request.grace),
        },
        deletionOf,
      ),
    cancelOrganizationDeletion: (organizationId) =>
      call(
        "cancel_organization_deletion",
        { tenant: organizationId },
        optionalDeletion,
      ),
    organizationDeletion: (organizationId) =>
      call(
        "organization_deletion",
        { tenant: organizationId },
        optionalDeletion,
      ),
    organizationDeletions: (organizationIds) =>
      organizationIds.length === 0
        ? AsyncResult.ok([])
        : call(
            "organization_deletions_of",
            { tenants: [...organizationIds] },
            (value) =>
              recordsOf(value, "organization_deletions_of")
                .map(deletionOf)
                .toSorted((a, b) =>
                  temporal().Instant.compare(a.purgeAfter, b.purgeAfter),
                ),
          ),
    exportNow: ({ timeoutMs = 30_000, intervalMs = 1000, ...target } = {}) =>
      AsyncResult.from(async () => {
        const requested = await hooked.requestExport(target);

        if (!requested.ok) {
          return requested;
        }

        const deadline = Date.now() + timeoutMs;

        for (;;) {
          const listed = await hooked.exports(target.organizationId);

          if (!listed.ok) {
            return listed;
          }

          const current = listed.data.find(
            (each) => each.id === requested.data.id,
          );

          if (current?.status === "ready") {
            return hooked.download(current.id);
          }

          if (current?.status === "failed") {
            return err(
              dbError("invalid_request", "The export failed", {
                hint: "DATA_EXPORT_FAILED",
              }),
            );
          }

          if (Date.now() + intervalMs > deadline) {
            return err(
              dbError("invalid_request", "The export is not ready yet", {
                hint: "DATA_EXPORT_NOT_READY",
              }),
            );
          }

          await sleep(intervalMs);
        }
      }),
    openDataSubjectRequest: (request) =>
      call(
        "open_data_subject_request",
        {
          tenant: request.organizationId,
          kind: request.kind,
          requester: request.requester,
          subject_type: request.subject?.type ?? null,
          subject_id: request.subject?.id ?? null,
          details: request.details ?? null,
        },
        requestOf,
      ),
    verifyDataSubjectRequest: ({ requestId, method }) =>
      call("verify_data_subject_request", { id: requestId, method }, requestOf),
    extendDataSubjectRequest: ({ requestId, reason }) =>
      call("extend_data_subject_request", { id: requestId, reason }, requestOf),
    fulfilDataSubjectRequest: ({ requestId, resolution }) =>
      call(
        "fulfil_data_subject_request",
        { id: requestId, resolution: resolution ?? null },
        requestOf,
      ),
    executeErasure: ({ requestId }) =>
      call("erase_data_subject", { request_id: requestId }, (value) =>
        erasureOf(recordOf(value, "erase_data_subject")),
      ),
    refuseDataSubjectRequest: ({ requestId, reason }) =>
      call("refuse_data_subject_request", { id: requestId, reason }, requestOf),
    liftDataSubjectRestriction: ({ requestId, notifiedAt, reason }) =>
      call(
        "lift_data_subject_restriction",
        { id: requestId, notified_at: notifiedAt.toString(), reason },
        requestOf,
      ),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: DataLifecycle = withBlockHooks(client, options.hooks, {
    block: "data-lifecycle",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
