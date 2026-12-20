import type { Selection } from "../ir/types.ts";
import type { RelationMeta, SchemaMeta, TableMeta } from "../schema/types.ts";

import { builderFor } from "../ir/build.ts";
import { decodeRows, needsDecoding } from "../ir/codec.ts";
import { addLazyTable } from "../schema/define.ts";
import { getReachedTables } from "./define-lazy.ts";
import { DbException, dbError } from "./errors.ts";
import { isList, isRecord } from "./guards.ts";
import { AsyncResult, ok } from "./result.ts";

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

interface Plan {
  readonly table: string;
  readonly selection: Selection;
  readonly coded: boolean;
  readonly relations: readonly [string, RelationMeta][];
}

// Table modules can be shared by schemas with different relation targets.
// Only the local selection and relation names belong to the table.
const plans = new WeakMap<TableMeta, Plan>();

function planOf(meta: SchemaMeta, key: string): Plan {
  const table = meta.tables[key];

  if (!table) {
    throw new TypeError(`better-supabase: $decode: unknown table "${key}"`);
  }

  let plan = plans.get(table);

  if (!plan) {
    const selection = builderFor(meta).selection(table, undefined, undefined);
    plan = {
      table: key,
      selection,
      coded: needsDecoding(selection),
      relations: Object.entries(table.relations),
    };
    plans.set(table, plan);
  }

  return plan;
}

/** Only embedded rows can reach a table. JSON columns are opaque. */
function missingEmbeds(
  meta: SchemaMeta,
  plan: Plan,
  items: readonly unknown[],
  missing: Set<string>,
): void {
  if (plan.relations.length === 0) {
    return;
  }

  for (const item of items) {
    if (!isRecord(item)) {
      continue;
    }

    for (const [name, relation] of plan.relations) {
      const embedded = item[name];

      if (!isRecord(embedded) && !isList(embedded)) {
        continue;
      }

      if (meta.tables[relation.table]) {
        missingEmbeds(
          meta,
          planOf(meta, relation.table),
          isList(embedded) ? embedded : [embedded],
          missing,
        );
      } else if (meta.tableGetters?.[relation.table]) {
        missing.add(relation.table);
      }
    }
  }
}

async function loadTable(meta: SchemaMeta, key: string): Promise<void> {
  await getReachedTables(meta, key, undefined, (loaded) => {
    addLazyTable(meta, loaded);
  });
  planOf(meta, key);
}

/** The first column key a row carries: the app name, else the database name. */
function aliased(
  selection: Selection,
  value: Record<string, unknown>,
): Record<string, unknown> {
  const out: Record<string, unknown> = {};

  for (const { alias, column } of selection.columns) {
    if (alias in value) {
      out[alias] = value[alias];
    } else if (column in value) {
      out[alias] = value[column];
    }
  }

  return out;
}

/**
 * A decoder for `table` over its full selection: database column names become
 * the configured names, and the column codecs run (`int8` to `bigint`,
 * timestamps to `Temporal`).
 */
export function dbDecoder<T>(meta: SchemaMeta, table: string): DbDecoder<T> {
  if (!meta.tables[table] && !meta.tableGetters?.[table]) {
    throw new TypeError(`better-supabase: $decode: unknown table "${table}"`);
  }

  const decode = <R>(value: unknown, many: boolean): AsyncResult<R> =>
    AsyncResult.from(async () => {
      if (!meta.tables[table]) {
        await loadTable(meta, table);
      }

      const items = many ? value : [value];

      if (!isList(items)) {
        invalid(table, "a list of rows");
      }

      const plan = planOf(meta, table);

      if (meta.tableGetters && plan.relations.length > 0) {
        // A thousand rows with the same embed need one load per target, not
        // a thousand promises waiting for that module.
        const missing = new Set<string>();

        missingEmbeds(meta, plan, items, missing);

        while (missing.size > 0) {
          await Promise.all(Array.from(missing, (key) => loadTable(meta, key)));
          missing.clear();
          missingEmbeds(meta, plan, items, missing);
        }
      }

      const data = many
        ? decodeList(meta, plan, items)
        : decodeRow(meta, plan, value);

      // SAFETY: `row` and `rows` request the matching result shape for this table.
      return ok(data as R);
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

function decodeList(
  meta: SchemaMeta,
  plan: Plan,
  items: readonly unknown[],
): unknown[] {
  const out = [];

  for (const item of items) {
    out.push(decodeRow(meta, plan, item));
  }

  return out;
}

function decodeRow(meta: SchemaMeta, plan: Plan, value: unknown): unknown {
  if (!isRecord(value)) {
    invalid(plan.table, "a row object");
  }

  const source = aliased(plan.selection, value);

  for (const [name, relation] of plan.relations) {
    const embedded = value[name];

    if (isList(embedded)) {
      source[name] = decodeList(meta, planOf(meta, relation.table), embedded);
    } else if (isRecord(embedded)) {
      source[name] = decodeRow(meta, planOf(meta, relation.table), embedded);
    }
  }

  return plan.coded ? decodeRows(plan.selection, [source], true)[0] : source;
}
