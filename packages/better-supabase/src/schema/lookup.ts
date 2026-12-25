import type { ColumnMeta, TableMeta } from "./types.ts";

/** Facts derived once per table from its generated metadata. */
export interface TableLookup {
  /** `[appName, column]` for every column, in metadata order. */
  readonly entries: readonly (readonly [string, ColumnMeta])[];
  /** Database name to `[appName, column]`. */
  readonly byDb: ReadonlyMap<string, readonly [string, ColumnMeta]>;
  /** The primary key, then every named unique key (app names). */
  readonly keys: readonly (readonly string[])[];
  /**
   * The database column a read without columns selects: the first primary key
   * column signed-in users can read, else the first readable column.
   */
  readonly probe: string | undefined;
}

const lookups = new WeakMap<TableMeta, TableLookup>();

/** The cached lookup for a table; metadata is immutable after `defineSchema`. */
export function lookupOf(table: TableMeta): TableLookup {
  let lookup = lookups.get(table);

  if (!lookup) {
    const entries = Object.entries(table.columns);

    const probe = [
      ...table.primaryKey.map((name) => table.columns[name]),
      ...Object.values(table.columns),
    ].find((column) => column !== undefined && column.selectable !== false);

    lookup = {
      entries,
      byDb: new Map(entries.map((entry) => [entry[1].db, entry])),
      keys: [table.primaryKey, ...Object.values(table.uniqueKeys)],
      probe: probe?.db,
    };
    lookups.set(table, lookup);
  }

  return lookup;
}
