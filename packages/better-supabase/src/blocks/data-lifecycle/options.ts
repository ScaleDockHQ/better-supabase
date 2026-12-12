import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.data-lifecycle.options`. */
export type DataLifecycleSqlOptions = {
  readonly bucket?: string;
  readonly grace?: string;
  readonly exportTtl?: string;
  readonly tables?: unknown;
  readonly autoTables?: unknown;
  readonly tenantRow?: unknown;
  readonly anonymize?: unknown;
  readonly omitPattern?: unknown;
  /**
   * Tables of your own a restore never writes, such as your billing or
   * membership tables: `"table"` or `"schema.table"`. The tables of the access,
   * billing, usage and key blocks are always left out.
   */
  readonly restoreExclude?: readonly string[];
  /**
   * The month (1 to 12) a fiscal year ends in, which fiscal retention counts
   * from. Default 12: the calendar year.
   */
  readonly fiscalYearEnd?: number;
  /**
   * Read permissions organization exports check per table: `{ "schema.table":
   * "permission key" }`. An export leaves out a table whose key its requester
   * (`requested_by`) doesn't hold in the organization, and an export without a
   * requester leaves out every table listed here. The exporter writes the
   * tables it left out to `skipped.json`.
   */
  readonly exportRequires?: Readonly<Record<string, string>>;
  /**
   * Retention bound to a record type of `config.recordTypes`: per rule, the
   * `recordType`, the `action` (`anonymize` or `delete`), the reference date
   * `from` (a timestamp column, `{ sql }`, `"applications"` for a hiring
   * candidate or `"activity"` for the latest linked activity), the retention
   * `kind` (default the record type), a fallback `keep` interval, the `set`
   * values of an anonymization and an `unless` condition on `{row}`.
   * `apply_record_retention` applies them.
   */
  readonly recordRetention?: unknown;
};

export const dataLifecycleSqlOptions: BlockOptionsSchema<DataLifecycleSqlOptions> =
  blockOptions<DataLifecycleSqlOptions>({
    bucket: option.string({ default: "data-exports" }),
    grace: option.string({ default: "30 days" }),
    exportTtl: option.string({ default: "7 days" }),
    tables: option.unknown(),
    autoTables: option.unknown(),
    tenantRow: option.unknown(),
    anonymize: option.unknown(),
    omitPattern: option.unknown(),
    restoreExclude: option.strings(),
    fiscalYearEnd: option.number({ default: 12 }),
    exportRequires: option.unknown<Readonly<Record<string, string>>>(),
    recordRetention: option.unknown(),
  });
