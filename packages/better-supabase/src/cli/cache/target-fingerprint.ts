import { createHash } from "node:crypto";

import type { PgQueryable } from "../db.ts";

/**
 * Catalogs left out of the fingerprint: planner statistics and large object
 * data change without DDL, and pg-delta reads none of them (ADR 1317).
 */
export const SKIPPED_CATALOGS: readonly string[] = [
  "pg_largeobject",
  "pg_statistic",
  "pg_statistic_ext_data",
];

/**
 * The relations outside `pg_catalog` that pg-delta 1.0.0-alpha.62 reads, as
 * `tests/cli/cache/target-fingerprint.test.ts` finds them in its code
 * (`<schema>` is the extension's schema). `EXTENSION_TABLES` digests them.
 */
export const PG_DELTA_DATA_RELATIONS: readonly string[] = [
  "cron.job",
  "<schema>.meta",
  "<schema>.part_config",
  "<schema>.part_config_sub",
];

/**
 * Columns Postgres 17 writes in place, without a new row version, so the
 * fingerprint cannot see them change. pg-delta must read none of them.
 */
export const IN_PLACE_COLUMNS: readonly string[] = [
  "relpages",
  "reltuples",
  "relallvisible",
  "relfrozenxid",
  "relminmxid",
  "relhasindex",
  "relhasrules",
  "relhastriggers",
  "datfrozenxid",
  "datminmxid",
  "datconnlimit",
  "dathasloginevt",
];

const CURRENT_DATABASE =
  "(select oid from pg_catalog.pg_database where datname = current_database())";

/**
 * Shared catalogs whose rows belong to one database: only this database's rows
 * (and the cluster-wide ones, database 0) count, so the shadows and copies
 * other commands create on the cluster leave the fingerprint alone.
 */
const PER_DATABASE: Readonly<Record<string, string>> = {
  pg_database: `oid = ${CURRENT_DATABASE}`,
  pg_db_role_setting: `setdatabase in (0, ${CURRENT_DATABASE})`,
  pg_shdepend: `dbid in (0, ${CURRENT_DATABASE})`,
  pg_subscription: `subdbid = ${CURRENT_DATABASE}`,
};

/**
 * Catalogs digested by content instead of row versions. Planning on a Supabase
 * stack rewrites the `postgres` role's row with the same values on every run,
 * which would make every run miss. The table holds one row per role, so its
 * content costs no more than its row versions.
 */
export const CONTENT_CATALOGS: readonly string[] = ["pg_authid"];

/** A heap table of `pg_catalog`. */
interface CatalogTable {
  readonly name: string;
  readonly shared: boolean;
}

const LIST_CATALOGS = `select c.relname as name, c.relisshared as shared
from pg_catalog.pg_class c
where c.relnamespace = 'pg_catalog'::regnamespace and c.relkind = 'r'
order by c.relname`;

/**
 * The extension tables pg-delta reads, by the schema it reads them in:
 * `cron.job` always (pg_cron creates that schema wherever it is installed),
 * pg_partman's and pgmq's tables in their extension's schema.
 */
const EXTENSION_TABLES = `select r.oid::regclass::text as name
from (
  select 'cron'::text as nsp, 'job'::text as rel
  where exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron')
  union all
  select n.nspname, t.rel
  from pg_catalog.pg_extension e
  join pg_catalog.pg_namespace n on n.oid = e.extnamespace
  cross join (values ('part_config'), ('part_config_sub')) as t (rel)
  where e.extname = 'pg_partman'
  union all
  select n.nspname, 'meta'
  from pg_catalog.pg_extension e
  join pg_catalog.pg_namespace n on n.oid = e.extnamespace
  where e.extname = 'pgmq'
) as x
join pg_catalog.pg_namespace n on n.nspname = x.nsp
join pg_catalog.pg_class r on r.relnamespace = n.oid and r.relname = x.rel
order by 1`;

const quote = (text: string): string => `'${text.replaceAll("'", "''")}'`;

/** The row count and a digest of every row's content, for `CONTENT_CATALOGS`. */
const rowContents = (part: string, from: string): string =>
  `select ${quote(part)} as part, count(*)::text as rows, md5(coalesce(string_agg(t::text, ',' order by t::text), '')) as digest from ${from} as t`;

/** The row count and a digest of every visible row version of `from`. */
const rowVersions = (part: string, from: string): string =>
  `select ${quote(part)} as part, count(*)::text as rows, md5(coalesce(string_agg(ctid::text || ':' || xmin::text, ',' order by ctid), '')) as digest from ${from}`;

/**
 * One statement that reads, in one snapshot, the row versions of every catalog
 * and extension table, and the cluster state the shadow load depends on.
 *
 * @param catalogs - The heap tables of `pg_catalog`.
 * @param extensionTables - The extension tables pg-delta reads, quoted.
 * @returns The SQL.
 */
export function fingerprintSql(
  catalogs: readonly CatalogTable[],
  extensionTables: readonly string[],
): string {
  const parts = [
    ...catalogs
      .filter((catalog) => !SKIPPED_CATALOGS.includes(catalog.name))
      .map((catalog) => {
        const filter = PER_DATABASE[catalog.name];

        if (CONTENT_CATALOGS.includes(catalog.name)) {
          return rowContents(catalog.name, `pg_catalog.${catalog.name}`);
        }

        return rowVersions(
          catalog.name,
          `pg_catalog.${catalog.name}${filter === undefined ? "" : ` where ${filter}`}`,
        );
      }),
    ...extensionTables.map((table) => rowVersions(table, table)),
    `select 'cluster', current_setting('server_version_num'), md5(concat_ws('|',
  version(),
  (select system_identifier::text from pg_catalog.pg_control_system()),
  ${CURRENT_DATABASE}::text,
  current_user,
  div(pg_catalog.pg_snapshot_xmax(pg_catalog.pg_current_snapshot())::text::numeric, 4294967296)::text
))`,
    "select 'settings', count(*)::text, md5(coalesce(string_agg(name || '=' || coalesce(reset_val, ''), ',' order by name), '')) from pg_catalog.pg_settings",
    "select 'extensions', count(*)::text, md5(coalesce(string_agg(concat_ws(':', name, version, superuser, trusted, relocatable, schema, requires::text), ',' order by name, version), '')) from pg_catalog.pg_available_extension_versions",
  ];

  // A union may run as a parallel append, which returns its parts in any order.
  return `select part, rows, digest from (\n${parts.map((part) => `(${part})`).join("\nunion all\n")}\n) as parts (part, rows, digest)\norder by part`;
}

const isCatalog = (row: unknown): row is CatalogTable =>
  typeof row === "object" &&
  row !== null &&
  "name" in row &&
  typeof row.name === "string" &&
  "shared" in row &&
  typeof row.shared === "boolean";

const nameOf = (row: unknown): string[] =>
  typeof row === "object" &&
  row !== null &&
  "name" in row &&
  typeof row.name === "string"
    ? [row.name]
    : [];

/**
 * A SHA-256 that changes whenever a pg-delta plan against this database could:
 * any committed row change in any catalog (DDL, grants, comments, roles,
 * extensions, settings stored in the catalog), in the extension tables pg-delta
 * reads, or in the server build, its settings or its available extensions (ADR
 * 1317). It reads one repeatable-read snapshot and writes nothing. A table the
 * role cannot read rejects, and the caller then plans without the cache.
 *
 * @param client - A connection to the target, as the role pg-delta uses.
 * @returns The fingerprint.
 */
export async function targetFingerprint(client: PgQueryable): Promise<string> {
  await client.query("begin isolation level repeatable read read only");

  try {
    const catalogs = (await client.query(LIST_CATALOGS)).rows.flatMap((row) =>
      isCatalog(row) ? [row] : [],
    );

    const tables = (await client.query(EXTENSION_TABLES)).rows.flatMap(nameOf);

    const { rows } = await client.query(fingerprintSql(catalogs, tables));

    await client.query("commit");

    return createHash("sha256").update(JSON.stringify(rows)).digest("hex");
  } catch (cause) {
    await client.query("rollback").catch(() => {});
    throw cause;
  }
}
