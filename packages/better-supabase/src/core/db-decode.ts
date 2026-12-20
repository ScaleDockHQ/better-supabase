import type { Selection } from "../ir/types.ts";
import type { SchemaMeta } from "../schema/types.ts";
import type { DbError } from "./errors.ts";

import { builderFor } from "../ir/build.ts";
import { decodeRows } from "../ir/codec.ts";
import { addLazyTable } from "../schema/define.ts";
import { getReachedTables } from "./define-lazy.ts";
import { DbException, dbError } from "./errors.ts";
import { isList, isRecord } from "./guards.ts";
import { AsyncResult, err, ok, toDbError } from "./result.ts";

/**
 * `db.$decode(table)`: reads rows that did not come from the repository, such
 * as `$client` or `queryRaw` results with database names, into the table's
 * shape. With lazy tables it loads the table and the embedded relations first.
 */
export interface DbDecoder<T> {
  /** One row, or a `validation` error when `value` is not an object. */
  row(value: unknown): AsyncResult<T>;
  /** Every row, or the first error. */
  rows(value: unknown): AsyncResult<T[]>;
}

function unknownTable(key: string): never {
  throw new TypeError(`better-supabase: $decode: unknown table "${key}"`);
}

interface Pass {
  readonly missing: Set<string>;
  error?: DbError;
}

/**
 * A decoder for `table` over its full selection: database column names become
 * the configured names, and the column codecs run (`int8` to `bigint`,
 * timestamps to `Temporal`).
 */
export function dbDecoder<T>(meta: SchemaMeta, table: string): DbDecoder<T> {
  if (!meta.tables[table] && !meta.tableGetters?.[table]) {
    unknownTable(table);
  }

  const load = async (key: string) => {
    await getReachedTables(meta, key, undefined, (loaded) => {
      addLazyTable(meta, loaded);
    });

    if (!meta.tables[key]) {
      unknownTable(key);
    }
  };

  const decode = <R>(value: unknown, many: boolean): AsyncResult<R> =>
    AsyncResult.from(async () => {
      if (!meta.tables[table]) {
        await load(table);
      }

      for (;;) {
        const pass: Pass = { missing: new Set() };
        const data = read(meta, table, value, many, pass);

        if (pass.missing.size === 0) {
          // SAFETY: `row` and `rows` request the matching result shape for this table.
          return pass.error ? err(pass.error) : ok(data as R);
        }

        await Promise.all(Array.from(pass.missing, load));
      }
    });

  return {
    row: (value) => decode<T>(value, false),
    rows: (value) => decode<T[]>(value, true),
  };
}

function invalid(table: string, expected: string): never {
  const message = `${table}: expected ${expected}`;

  throw new DbException(
    dbError("validation", message, { issues: [{ message }], table }),
  );
}

/**
 * A warm payload takes one walk. On a cold pass, keep finding sibling tables
 * even after a row fails: load failures take precedence over row errors.
 */
function read(
  meta: SchemaMeta,
  key: string,
  value: unknown,
  many: boolean,
  pass: Pass,
): unknown {
  const table = meta.tables[key];

  if (!table) {
    if (!meta.tableGetters?.[key]) {
      unknownTable(key);
    }

    pass.missing.add(key);

    return;
  }

  const items = many ? value : [value];

  if (!isList(items)) {
    invalid(key, "a list of rows");
  }

  const relations = Object.keys(table.relations);
  const out = [];
  let selection: Selection | undefined;

  for (const item of items) {
    try {
      if (!isRecord(item)) {
        invalid(key, "a row object");
      }

      const source: Record<string, unknown> = {};

      if (!pass.error && pass.missing.size === 0) {
        selection ??= builderFor(meta).selection(table, undefined, undefined);

        for (const { alias, column } of selection.columns) {
          if (alias in item) {
            source[alias] = item[alias];
          } else if (column in item) {
            source[alias] = item[column];
          }
        }
      }

      for (const name of relations) {
        const embedded = item[name];

        if (isList(embedded) || isRecord(embedded)) {
          const relation = table.relations[name];

          if (relation) {
            source[name] = read(
              meta,
              relation.table,
              embedded,
              isList(embedded),
              pass,
            );
          }
        }
      }

      if (!pass.error && pass.missing.size === 0) {
        out.push(decodeRows(selection, [source])[0]);
      }
    } catch (cause) {
      if (!meta.tableGetters) {
        throw cause;
      }

      pass.error ??= toDbError(cause);
    }
  }

  return many ? out : out[0];
}
