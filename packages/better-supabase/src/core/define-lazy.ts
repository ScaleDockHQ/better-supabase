import type { SchemaMeta, TableMeta } from "../schema/types.ts";
import type { Result } from "./result.ts";

import { installFunctions } from "../schema/define.ts";
import { isPlainObject } from "./clone.ts";
import { dbError } from "./errors.ts";
import { containsPlaceholder } from "./read-set.ts";
import { AsyncResult } from "./result.ts";
import { isQuerySpec } from "./spec.ts";

type Loader = NonNullable<SchemaMeta["tableGetters"]>[string];

const tableLoads = new WeakMap<SchemaMeta, Map<string, Promise<void>>>();

const functionLoads = new WeakMap<SchemaMeta, Promise<void>>();

function getTable(
  meta: SchemaMeta,
  key: string,
  load: NonNullable<SchemaMeta["tableGetters"]>[string],
  register: (table: SchemaMeta["tables"][string]) => void,
): Promise<void> {
  let loads = tableLoads.get(meta);

  if (loads === undefined) {
    loads = new Map();
    tableLoads.set(meta, loads);
  }

  const pendingLoads = loads;
  let pending = pendingLoads.get(key);

  if (pending === undefined) {
    pending = load()
      .then((table) => {
        register(table);
      })
      .catch((error: unknown) => {
        pendingLoads.delete(key);
        throw error;
      });
    pendingLoads.set(key, pending);
  }

  return pending;
}

/**
 * A repository whose methods wait for the table module. The getter that returns
 * it is synchronous; the module load happens inside the call. The `in` operator
 * agrees with the getter: before the load every method name is present, after
 * it the built repository answers, so a caller that checks for a method with
 * `in` sees the same repository a loaded table would give.
 */
export function lazyRepository<S>(
  meta: SchemaMeta,
  state: S,
  key: string,
  load: NonNullable<SchemaMeta["tableGetters"]>[string],
  build: (state: S, key: string) => Record<string, unknown>,
  register: (table: SchemaMeta["tables"][string]) => void,
): Record<string, unknown> {
  return new Proxy(
    {},
    {
      has(_target, prop) {
        if (typeof prop !== "string" || prop === "then") {
          return false;
        }

        return meta.tables[key] === undefined || prop in build(state, key);
      },
      get(_target, prop) {
        if (typeof prop !== "string" || prop === "then") {
          return;
        }

        return (...args: unknown[]) =>
          AsyncResult.from(async () => {
            await getTable(meta, key, load, register);

            const repo = build(state, key);
            const method = repo[prop];

            if (typeof method !== "function") {
              throw new TypeError(
                `better-supabase: ${key}.${prop} is not a method`,
              );
            }

            // SAFETY: repository methods return a thenable Result.
            return (
              method as (...received: unknown[]) => Promise<Result<unknown>>
            ).apply(repo, args);
          });
      },
    },
  );
}

/** Every object key and string array item inside `value`. */
function argumentNames(value: unknown, names: Set<string>): Set<string> {
  if (Array.isArray(value)) {
    for (const item of value) {
      if (typeof item === "string") {
        names.add(item);
      } else {
        argumentNames(item, names);
      }
    }
  } else if (isPlainObject(value)) {
    for (const [key, item] of Object.entries(value)) {
      names.add(key);
      argumentNames(item, names);
    }
  }

  return names;
}

/**
 * Keys of the unloaded tables that relations named in `names` reach from
 * `table`, following loaded tables only.
 */
function missingTargets(
  meta: SchemaMeta,
  table: TableMeta,
  names: ReadonlySet<string>,
): [string, Loader][] {
  const missing: [string, Loader][] = [];
  const seen = new Set([table.key]);
  const queue = [table];

  for (const from of queue) {
    for (const [name, relation] of Object.entries(from.relations)) {
      if (!names.has(name) || seen.has(relation.table)) {
        continue;
      }

      seen.add(relation.table);
      const target = meta.tables[relation.table];

      if (target) {
        queue.push(target);
      } else {
        const load = meta.tableGetters?.[relation.table];

        if (load !== undefined) {
          missing.push([relation.table, load]);
        }
      }
    }
  }

  return missing;
}

/** A method with no missing targets must keep its synchronous return type. */
function relatedLoad(
  meta: SchemaMeta,
  table: TableMeta,
  args: unknown,
  register: (table: TableMeta) => void,
): (() => Promise<void>) | undefined {
  const names = argumentNames(args, new Set());
  let missing = missingTargets(meta, table, names);

  if (missing.length === 0) {
    return;
  }

  return async () => {
    do {
      await Promise.all(
        missing.map(([key, load]) => getTable(meta, key, load, register)),
      );
      missing = missingTargets(meta, table, names);
    } while (missing.length > 0);
  };
}

/**
 * Wraps a repository method of a lazy schema so the tables its arguments reach
 * through relations (includes, counts, relation filters, orderBy) load before
 * the query is built. A call that needs no load runs unchanged.
 */
export function withRelatedTables(
  meta: SchemaMeta,
  table: TableMeta,
  method: (...args: unknown[]) => unknown,
  register: (table: SchemaMeta["tables"][string]) => void,
): (...args: unknown[]) => unknown {
  return function related(this: unknown, ...args: unknown[]): unknown {
    const load = relatedLoad(meta, table, args, register);

    if (!load) {
      return method.apply(this, args);
    }

    return AsyncResult.from(async () => {
      await load();

      // SAFETY: repository methods that take relation arguments return a thenable Result.
      return method.apply(this, args) as Promise<Result<unknown>>;
    });
  };
}

/**
 * Loads `key` and the unloaded tables that the relations named in `value` reach
 * from it.
 */
export async function getReachedTables(
  meta: SchemaMeta,
  key: string,
  value: unknown,
  register: (table: SchemaMeta["tables"][string]) => void,
): Promise<void> {
  const load = meta.tableGetters?.[key];

  if (meta.tables[key] === undefined && load !== undefined) {
    await getTable(meta, key, load, register);
  }

  const table = meta.tables[key];

  if (table !== undefined && value !== undefined) {
    await relatedLoad(meta, table, value, register)?.();
  }
}

/** Loads function metadata once, on the first `rpc` call. */
export async function ensureFunctions(meta: SchemaMeta): Promise<void> {
  const load = meta.getFunctions;

  if (load === undefined) {
    return;
  }

  let pending = functionLoads.get(meta);

  if (pending === undefined) {
    // A settled promise also marks an empty catalogue as loaded. Enumerating
    // every function on each RPC would make a warm call scale with the schema.
    pending =
      Object.keys(meta.functions).length > 0
        ? Promise.resolve()
        : load()
            .then((functions) => {
              installFunctions(meta, functions);
            })
            .catch((error: unknown) => {
              functionLoads.delete(meta);
              throw error;
            });
    functionLoads.set(meta, pending);
  }

  await pending;
}

/** Runs one `QuerySpec` against a db, including a spec a read set stored. */
export function runSpec(
  db: Record<string, unknown>,
  spec: unknown,
  signal: AbortSignal | undefined,
): AsyncResult<unknown> {
  if (!isQuerySpec(spec)) {
    return AsyncResult.err(
      dbError(
        "invalid_request",
        "db.$run() expects a QuerySpec from betterSupabase.spec",
      ),
    );
  }

  // SAFETY: isQuerySpec checked the spec, so db[spec.table] is a repository or undefined.
  const repository = db[spec.table] as
    | Record<string, (...args: unknown[]) => AsyncResult<unknown>>
    | undefined;

  const method = repository?.[spec.method];

  if (!method) {
    return AsyncResult.err(
      dbError("invalid_request", `Unknown table "${spec.table}" in QuerySpec`),
    );
  }

  if (containsPlaceholder(spec.args)) {
    return AsyncResult.err(
      dbError(
        "invalid_request",
        "This spec comes from a read set and still holds placeholders; run it with db.$many(readSet, params)",
      ),
    );
  }

  const args = [...spec.args];

  if (signal) {
    const index = spec.method === "get" ? 1 : 0;
    // SAFETY: the options argument of a repository method is an object or undefined.
    args[index] = { ...(args[index] as object | undefined), signal };
  }

  return method(...args);
}
