import type {
  AuthorizationFieldView,
  AuthorizationProvider,
  AuthorizationReadLogged,
} from "../config/authorization.ts";
import type { Condition, Operation, SelectOp } from "../ir/types.ts";
import type { TableMeta } from "../schema/types.ts";
import type { Plugin } from "./plugin.ts";

import { dbError, DbException } from "./errors.ts";
import { definePlugin } from "./plugin.ts";

/** The parts of a provider the plugin reads. */
export type ProviderReadsSource = Pick<
  AuthorizationProvider,
  "fieldViews" | "readLogged"
>;

/** The default argument names of a `readLogged` function. */
const DEFAULT_ARGS = {
  permission: "p_permission",
  ids: "p_ids",
  purpose: "p_purpose",
} as const;

/** The column rows carry the caller's per-field decisions in. */
export const ROW_FIELDS_KEY = "fields";

function invalidRequest(message: string, table: string): never {
  throw new DbException(dbError("invalid_request", message, { table }));
}

/** `schema.table`, with `public` for a bare name. */
function qualified(name: string): string {
  return name.includes(".") ? name : `public.${name}`;
}

function entryFor<T>(
  entries: Readonly<Record<string, T>> | undefined,
  table: TableMeta,
): T | undefined {
  if (entries === undefined) {
    return undefined;
  }

  const key = `${table.schema}.${table.name}`;

  return Object.entries(entries).find(([name]) => qualified(name) === key)?.[1];
}

function splitName(name: string): { schema: string; name: string } {
  const dot = name.indexOf(".");

  return dot === -1
    ? { schema: "public", name }
    : { schema: name.slice(0, dot), name: name.slice(dot + 1) };
}

/**
 * The primary key values a condition pins: `id = x` or `id in (...)`, alone or
 * inside `and`. `undefined` when it pins none, so a read can't ask a logged
 * function for rows it never named.
 */
function pinnedIds(
  where: Condition | undefined,
  column: string,
): readonly string[] | undefined {
  if (where === undefined) {
    return undefined;
  }

  if (where.kind === "and") {
    for (const item of where.items) {
      const ids = pinnedIds(item, column);

      if (ids !== undefined) {
        return ids;
      }
    }

    return undefined;
  }

  if (where.kind !== "column" || where.column !== column) {
    return undefined;
  }

  if (where.op === "eq" && where.value !== null && where.value !== undefined) {
    return [String(where.value)];
  }

  if (where.op === "in" && Array.isArray(where.value)) {
    return where.value.map(String);
  }

  return undefined;
}

function viewOf(table: TableMeta, entry: AuthorizationFieldView): TableMeta {
  return { ...table, ...splitName(entry.view), kind: "view" };
}

function maskedRead(op: SelectOp, entry: AuthorizationFieldView): SelectOp {
  const column =
    entry.fieldsColumn !== undefined && entry.fieldsColumn.trim() !== ""
      ? entry.fieldsColumn
      : undefined;

  const selection =
    column === undefined || op.head
      ? op.selection
      : {
          ...op.selection,
          columns: [...op.selection.columns, { alias: ROW_FIELDS_KEY, column }],
        };

  return { ...op, table: viewOf(op.table, entry), selection };
}

function loggedRead(
  op: SelectOp,
  entry: AuthorizationReadLogged,
  purpose: string | undefined,
): SelectOp {
  const key = op.table.primaryKey[0];
  const dbKey = key === undefined ? undefined : op.table.columns[key]?.db;

  if (op.table.primaryKey.length !== 1 || dbKey === undefined) {
    invalidRequest(
      `${op.table.key} is read through ${entry.function}, which needs a single-column primary key`,
      op.table.key,
    );
  }

  const ids = pinnedIds(op.where, dbKey);

  if (op.head || ids === undefined || op.source !== undefined) {
    invalidRequest(
      `${op.table.key} is read through ${entry.function}, which logs every row it returns: read it by primary key (get, or list with where: { ${key ?? "id"}: ... }), not with a count or an open query`,
      op.table.key,
    );
  }

  const names = { ...DEFAULT_ARGS, ...entry.args };

  return {
    ...op,
    source: {
      ...splitName(entry.function),
      args: {
        [names.permission]: entry.permission,
        [names.ids]: ids,
        [names.purpose]: purpose ?? null,
      },
    },
  };
}

/**
 * Applies the provider's `fieldViews` and `readLogged` entries to reads
 * (authorization provider API 1).
 *
 * - A table in `fieldViews` is read through its masked view. When the entry names
 *   a `fieldsColumn`, each row carries the caller's decisions as `fields`
 *   (`RowFields`).
 * - A table in `readLogged` is read through the entry's function with `rpc()` (a
 *   POST, which can insert the audit rows). The caller's purpose is
 *   `context.purpose`; the function refuses an unlisted one with `42501` and
 *   the hint `purpose`, which the repository returns as `forbidden`. The read
 *   must name primary keys (`get`, or `list` with `where: { id }`), because the
 *   function logs every row it returns; any other read is refused with
 *   `invalid_request`.
 *
 * Writes are untouched: the provider's trigger guards fields in the database
 * (`fieldWrites`). A provider with neither entry leaves every read as it was.
 */
export function providerReads(provider: ProviderReadsSource): Plugin {
  return definePlugin({
    name: "provider-reads",
    enforce: "post",
    transformQuery(op: Operation, { context }): Operation {
      if (op.kind !== "select") {
        return op;
      }

      const logged = entryFor(provider.readLogged, op.table);

      if (logged !== undefined) {
        return loggedRead(op, logged, context.purpose);
      }

      const view = entryFor(provider.fieldViews, op.table);

      return view === undefined ? op : maskedRead(op, view);
    },
  });
}
