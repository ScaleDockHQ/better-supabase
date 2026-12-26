import type { Snapshot } from "../../config/index.ts";

/**
 * Checks that read only files of the project. Without a database or a snapshot
 * they still run; BS634 and BS635 then lack the foreign keys that name
 * includes.
 */
export const SOURCE_ONLY_CODES: ReadonlySet<string> = new Set([
  "BS513",
  "BS514",
  "BS515",
  "BS609",
  "BS634",
  "BS635",
  "BS653",
]);

/** The snapshot of a run that could not read one: no tables, no foreign keys. */
export const NO_SNAPSHOT: Snapshot = {
  version: 3,
  schemas: [],
  generator: {
    version: 1,
    schemas: [],
    tables: [],
    foreignTables: [],
    views: [],
    materializedViews: [],
    columns: [],
    primaryKeys: [],
    relationships: [],
    functions: [],
    types: [],
  },
  extras: { tables: [], buckets: [], realtime: [] },
};
