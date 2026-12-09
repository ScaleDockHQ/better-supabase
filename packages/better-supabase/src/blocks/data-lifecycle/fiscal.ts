import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Result } from "../../core/result.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { LifecycleStorage } from "./data-lifecycle.ts";

import { AsyncResult, ok } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  isRecord,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";
import { stored } from "./data-lifecycle.ts";

export interface FiscalRetentionOptions extends BlockTemporalOptions {
  /** A service-role transport: the functions are granted to `service_role` only. */
  readonly transport: BlockTransport;
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
}

/** An organization's fiscal retention. */
export interface FiscalRetentionStatus {
  readonly organizationId: string;
  /** `true` keeps rows for 10 years (real estate, OSS supplies), else 7. */
  readonly extended: boolean;
  readonly years: number;
  /** Rows stamped with a `retain_until` that still sit in their tables. */
  readonly held: number;
  /** Rows moved to the archive by an organization purge. */
  readonly archived: number;
  /** The last day any held or archived row must be kept (`YYYY-MM-DD`). */
  readonly retainUntil: string | undefined;
}

/** One row of the fiscal archive. */
export interface FiscalArchiveRow {
  readonly id: string;
  /** `schema.table` the row came from. */
  readonly table: string;
  readonly key: string;
  /** The row as the table's JSON. */
  readonly data: unknown;
  /** The last day the row must be kept (`YYYY-MM-DD`). */
  readonly retainUntil: string;
  readonly archivedAt: string;
}

export interface FiscalArchivePage {
  readonly rows: readonly FiscalArchiveRow[];
  /** Pass as `after` for the next page; absent on the last page. */
  readonly after: string | undefined;
}

export interface FiscalArchiveExportOptions {
  /** A service-role `supabase.storage`, to write the files. */
  readonly storage: LifecycleStorage;
  /** Default `data-exports`. */
  readonly bucket?: string;
}

/** What an archive export wrote. */
export interface FiscalArchiveExport {
  readonly organizationId: string;
  readonly bucket: string;
  /**
   * One NDJSON file per table:
   * `fiscal-archive/<organizationId>/<table>.ndjson`.
   */
  readonly files: readonly string[];
  readonly rows: number;
}

export interface FiscalRetention {
  /**
   * Sets the 10-year flag for an organization and restamps its held rows. Rows
   * already held only ever get a later `retain_until`.
   */
  setOrganization(input: {
    readonly organizationId: string;
    readonly extended: boolean;
  }): AsyncResult<{
    readonly organizationId: string;
    readonly extended: boolean;
  }>;
  organization(organizationId: string): AsyncResult<FiscalRetentionStatus>;
  /**
   * Stamps `retain_until` on the held rows of one organization, or of every
   * organization. Run it on a schedule: a row issued after the last run has no
   * stamp until then. Returns the rows stamped per table.
   */
  stamp(organizationId?: string): AsyncResult<Readonly<Record<string, number>>>;
  /**
   * Copies the organization's held rows to the archive (the purge does this
   * itself). Returns the rows copied per table.
   */
  archive(
    organizationId: string,
  ): AsyncResult<Readonly<Record<string, number>>>;
  /** A page of the archived rows of an organization. */
  archiveRows(
    organizationId: string,
    page?: {
      readonly table?: string;
      readonly after?: string;
      readonly pageSize?: number;
    },
  ): AsyncResult<FiscalArchivePage>;
  /**
   * Archives the organization's held rows, then writes them to Storage as one
   * NDJSON file per table. The organization purger does this before the purge;
   * call it again any time during the retention period.
   */
  exportArchive(
    organizationId: string,
    options: FiscalArchiveExportOptions,
  ): AsyncResult<FiscalArchiveExport>;
  /** Deletes archived rows whose period is over; returns how many. */
  purgeArchive(limit?: number): AsyncResult<number>;
}

const counts = (value: unknown): Readonly<Record<string, number>> =>
  Object.fromEntries(
    Object.entries(isRecord(value) ? value : {}).map(([table, count]) => [
      table,
      Number(count),
    ]),
  );

function archiveRowOf(value: unknown): FiscalArchiveRow {
  const row = recordOf(value, "fiscal_archive");

  return {
    id: textOf(row["id"]),
    table: textOf(row["table"]),
    key: textOf(row["key"]),
    data: row["data"],
    retainUntil: textOf(row["retainUntil"]),
    archivedAt: textOf(row["archivedAt"]),
  };
}

/**
 * Fiscal retention and the archive of a purged organization, as the service
 * role (ADR 1326).
 */
export function createFiscalRetention(
  options: FiscalRetentionOptions,
): FiscalRetention {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const archiveRows: FiscalRetention["archiveRows"] = (
    organizationId,
    page = {},
  ) =>
    call(
      "list_fiscal_archive",
      {
        tenant: organizationId,
        table_name: page.table,
        after: page.after,
        page_size: page.pageSize,
      },
      (value) => {
        const row = recordOf(value, "list_fiscal_archive");

        return {
          rows: recordsOf(row["rows"], "list_fiscal_archive").map(archiveRowOf),
          after: optionalText(row["after"]),
        };
      },
    );

  return {
    setOrganization: ({ organizationId, extended }) =>
      call(
        "set_fiscal_retention",
        { tenant: organizationId, extended },
        (value) => {
          const row = recordOf(value, "fiscal_retention_settings");

          return {
            organizationId: textOf(row["tenant_id"]),
            extended: row["extended"] === true,
          };
        },
      ),
    organization: (organizationId) =>
      call("get_fiscal_retention", { tenant: organizationId }, (value) => {
        const row = recordOf(value, "get_fiscal_retention");

        return {
          organizationId,
          extended: row["extended"] === true,
          years: Number(row["years"]),
          held: Number(row["held"]),
          archived: Number(row["archived"]),
          retainUntil: optionalText(row["retainUntil"]),
        };
      }),
    stamp: (organizationId) =>
      call("stamp_fiscal_retention", { tenant: organizationId }, counts),
    archive: (organizationId) =>
      call("archive_fiscal_rows", { tenant: organizationId }, counts),
    archiveRows,
    exportArchive: (organizationId, exportOptions) =>
      AsyncResult.from(async (): Promise<Result<FiscalArchiveExport>> => {
        const copied = await call(
          "archive_fiscal_rows",
          { tenant: organizationId },
          counts,
        );

        if (!copied.ok) {
          return copied;
        }

        const bucketName = exportOptions.bucket ?? "data-exports";
        const bucket = exportOptions.storage.from(bucketName);
        const lines = new Map<string, string[]>();
        let after: string | undefined;
        let rows = 0;

        do {
          const page = await archiveRows(
            organizationId,
            after === undefined ? {} : { after },
          );

          if (!page.ok) {
            return page;
          }

          for (const row of page.data.rows) {
            const list = lines.get(row.table) ?? [];

            list.push(
              JSON.stringify({
                key: row.key,
                retainUntil: row.retainUntil,
                archivedAt: row.archivedAt,
                data: row.data,
              }),
            );
            lines.set(row.table, list);
            rows += 1;
          }

          after = page.data.after;
        } while (after !== undefined);

        const files: string[] = [];

        for (const [table, list] of lines) {
          const path = `fiscal-archive/${organizationId}/${table}.ndjson`;

          const uploaded = await stored(
            bucket.upload(
              path,
              new Blob([`${list.join("\n")}\n`], {
                type: "application/x-ndjson",
              }),
              { contentType: "application/x-ndjson", upsert: true },
            ),
          );

          if (!uploaded.ok) {
            return uploaded;
          }

          files.push(path);
        }

        return ok({ organizationId, bucket: bucketName, files, rows });
      }),
    purgeArchive: (limit) =>
      call("purge_fiscal_archive", { max_rows: limit }, (value) =>
        Number(recordOf(value, "purge_fiscal_archive")["deleted"]),
      ),
  };
}
