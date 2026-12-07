import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.audit.options.ipHeader`. */
/**
 * A table, or a class of tables, left out of audit coverage, with the reason
 * doctor shows. `{ class: "no-tenant-column" }` leaves out every table that has
 * no tenant column, which the audit helpers can't register.
 */
export type AuditExemption =
  | {
      /** A glob: `*` matches any run of characters. */
      readonly table: string;
      readonly reason: string;
    }
  | { readonly class: "no-tenant-column"; readonly reason: string };

/** `blocks.audit.options.retention`. */
export interface AuditRetentionOptions {
  /** An interval such as `"90 days"` or `"1 year"`. */
  readonly keep: string;
  /**
   * What happens to expired entries: `delete` (default) deletes them in batches
   * and drops whole months of a partitioned log; `detach` detaches a whole
   * month of a partitioned log the block owns and leaves the table for the app
   * to archive.
   */
  readonly onExpire?: "delete" | "detach";
  /** Entries deleted per maintenance run. Defaults to 10,000. */
  readonly batch?: number;
}

export interface AuditIpHeader {
  /** The request header that carries the client address. */
  readonly name: string;
  /** Which hop of a comma-separated list to take. Defaults to `"last"`. */
  readonly hop?: "first" | "last";
}

/** One entry of `blocks.audit.options.subjectColumns`. */
export interface AuditSubjectColumn {
  readonly type: "text" | "uuid" | "bigint";
  /**
   * The key in the row (or the event metadata) to read. Defaults to the column
   * name.
   */
  readonly from?: string;
  /**
   * The key to read for rows of one table, by `schema.table`, over `from`: `{
   * "public.jobs": "id" }` fills `job_id` with the job's own id on the jobs
   * table, whose rows have no `job_id`.
   */
  readonly tables?: Readonly<Record<string, string>>;
}

/** `blocks.audit.options`. */
export type AuditSqlOptions = {
  readonly appendOnly?: boolean;
  /**
   * Which block tables get a row trigger: `entities` (default), `all` or
   * `none`. A row a block function already recorded is not audited twice.
   */
  readonly blockTables?: "all" | "entities" | "none";
  readonly chain?: boolean;
  readonly correlationIdHeader?: string;
  readonly eventCategory?: string;
  readonly eventRoles?: readonly string[];
  readonly trustedRoles?: readonly string[];
  readonly eventSource?: string;
  /**
   * Tables left out of audit coverage: `{ table, reason }` where `table` is a
   * glob such as `public.*_archive`. A bare glob string still works, but doctor
   * reports it as a BS315 error.
   */
  readonly exempt?: readonly (string | AuditExemption)[];
  readonly impersonators?: unknown;
  /**
   * `act.session_kind` to the actor kind stored for a support session. Unlisted
   * kinds stay `support`.
   */
  readonly actorKinds?: unknown;
  /**
   * The header `request_ip()` reads; defaults to the last `x-forwarded-for`
   * hop.
   */
  readonly ipHeader?: string | AuditIpHeader;
  readonly keepMappedMetadata?: boolean;
  readonly metadataColumns?: unknown;
  readonly partitioned?: boolean;
  readonly readPolicy?: boolean;
  readonly requestIdHeader?: string;
  readonly restricted?: boolean;
  /**
   * How long entries stay. Unset keeps every entry. With it set, the
   * `audit_retention` job of `maintenance()` purges them.
   */
  readonly retention?: AuditRetentionOptions;
  /** A dotted JWT claim path; a caller that carries it is recorded as `staff`. */
  readonly staffClaim?: string;
  /** Indexed columns generated from a key of the row or event metadata. */
  readonly subjectColumns?: Readonly<Record<string, AuditSubjectColumn>>;
  readonly tenantColumn?: string;
  readonly tenantLabel?: unknown;
  readonly tenantLabelKey?: string;
  readonly values?: unknown;
};

export const auditSqlOptions: BlockOptionsSchema<AuditSqlOptions> =
  blockOptions<AuditSqlOptions>({
    appendOnly: option.boolean(),
    blockTables: option.string({ default: "entities" }),
    chain: option.boolean({ default: false }),
    correlationIdHeader: option.string({ default: "x-correlation-id" }),
    eventCategory: option.string({ default: "system" }),
    eventRoles: option.strings({ default: ["service_role"] }),
    trustedRoles: option.strings({ default: [] }),
    eventSource: option.string({ default: "app" }),
    exempt: option.unknown(),
    impersonators: option.unknown(),
    actorKinds: option.unknown(),
    ipHeader: option.unknown(),
    keepMappedMetadata: option.boolean({ default: false }),
    metadataColumns: option.unknown(),
    partitioned: option.boolean({ default: false }),
    readPolicy: option.boolean({ default: false }),
    requestIdHeader: option.string({ default: "x-request-id" }),
    restricted: option.boolean({ default: false }),
    retention: option.unknown(),
    staffClaim: option.string(),
    subjectColumns: option.unknown(),
    tenantColumn: option.string(),
    tenantLabel: option.unknown(),
    tenantLabelKey: option.string({ default: "id" }),
    values: option.unknown(),
  });
