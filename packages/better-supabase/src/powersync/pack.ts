import type { BlockNameRegistry } from "../blocks/name-registry.generated.ts";
import type { Result } from "../core/result.ts";
import type { CrudEntryLike, UploadFunction } from "./connector.ts";

import { dbError } from "../core/errors.ts";
import { err, ok } from "../core/result.ts";

type Registry = BlockNameRegistry;

/**
 * A block table a pack can sync, as `<block>.<table>`: the block's name and the
 * table's key in the block's names (`dispatch.workOrders`).
 */
export type PackTableName = {
  readonly [
    B in keyof Registry
  ]: `${B}.${Extract<keyof Registry[B]["tables"], string>}`;
}[keyof Registry];

/** The logical columns of a block table (`technician`, `startsAt`). */
export type PackColumn<N extends string> = N extends `${infer B}.${infer T}`
  ? B extends keyof Registry
    ? T extends keyof Registry[B]["tables"]
      ? Registry[B]["tables"][T] & string
      : never
    : never
  : never;

/** A value a condition compares with: a literal or a subscription parameter. */
export type PackValue =
  | string
  | number
  | boolean
  | { readonly parameter: string };

/**
 * One condition on a column. `"user"` is the signed-in user's id; the other
 * forms compare with a value or a subscription parameter.
 */
export type PackCondition =
  | "user"
  | { readonly equals: PackValue }
  | { readonly in: readonly (string | number)[] }
  | { readonly isNull: true }
  | { readonly notNull: true }
  | {
      readonly gt?: PackValue;
      readonly gte?: PackValue;
      readonly lt?: PackValue;
      readonly lte?: PackValue;
    };

/** Conditions by column, all of which a synced row meets. */
export type PackWhere<C extends string = string> = {
  readonly [K in C]?: PackCondition;
};

/** The rows on each side of a conflict, keyed by the local column names. */
export interface PackMergeInput {
  /** The row as the device last synced it, when the table tracks it. */
  readonly base: Readonly<Record<string, unknown>> | undefined;
  /** The columns the device changed. */
  readonly local: Readonly<Record<string, unknown>>;
  /** The row on the server now. */
  readonly server: Readonly<Record<string, unknown>>;
}

/**
 * Builds the patch to write when the server row changed since the device synced
 * it. Returns `undefined` to keep the server row.
 */
export type PackMerge = (
  input: PackMergeInput,
) => Readonly<Record<string, unknown>> | undefined;

/**
 * What happens when a queued change meets a server row that changed meanwhile.
 *
 * - `last-writer-wins`: the later `by` timestamp wins, the device's or the
 *   server's.
 * - `server-wins`: a server row that changed since the device synced it keeps its
 *   values, and the device's change is dropped.
 * - `merge`: `merge` builds the patch from both rows.
 * - `append-only`: rows are only inserted. With `after`, a row can change until
 *   its `column` holds one of `in` on the server (a submitted form); without
 *   it, never (a signature).
 */
export type PackConflict<C extends string = string> =
  | { readonly rule: "last-writer-wins"; readonly by: C }
  | { readonly rule: "server-wins"; readonly by: C }
  | { readonly rule: "merge"; readonly by: C; readonly merge: PackMerge }
  | {
      readonly rule: "append-only";
      readonly after?: { readonly column: C; readonly in: readonly string[] };
    };

/** How a table joins a parent table of the same pack. */
export interface PackVia<P extends string = string> {
  /** The parent table's key in the pack. */
  readonly pack: P;
  /**
   * One pair: this table's column, and the parent column it matches. A row
   * syncs when its column holds the parent column's value of a synced parent
   * row.
   */
  readonly on: Readonly<Record<string, string>>;
  /** Conditions on the parent rows this table follows. */
  readonly where?: PackWhere;
}

/** One table of a pack, untyped: the shape `compilePack` and `packRoutes` read. */
export interface PackTable {
  readonly table: string;
  /** The block instance's key in `blocks`. Default: the block's name. */
  readonly instance?: string;
  readonly where?: PackWhere;
  readonly via?: PackVia;
  /** How device changes upload. Absent: the table is read-only on the device. */
  readonly conflict?: PackConflict;
}

/** `W` with each key checked against `C`: an unknown key's value is `never`. */
type Checked<W, C extends string, V> = {
  readonly [K in keyof W]: K extends C ? V : never;
};

/** The joins a table can declare, against the pack's other tables. */
type ViaOf<
  E,
  N extends PackTableName,
  T extends Readonly<Record<string, PackTable>>,
  Self extends string,
> = E extends {
  readonly via: {
    readonly pack: infer P extends Exclude<keyof T & string, Self>;
    readonly on: infer On;
  };
}
  ? {
      readonly pack: P;
      readonly on: Checked<On, PackColumn<N>, PackColumn<T[P]["table"]>>;
      readonly where?: Checked<
        E["via"] extends { readonly where?: infer W } ? W : never,
        PackColumn<T[P]["table"]>,
        PackCondition
      >;
    }
  : {
      readonly pack: Exclude<keyof T & string, Self>;
      readonly on: Readonly<Record<string, string>>;
      readonly where?: PackWhere;
    };

/** One table of a pack, typed against the block's table and the pack. */
export type PackTableOf<
  N extends PackTableName,
  T extends Readonly<Record<string, PackTable>>,
  Self extends keyof T & string,
> = {
  readonly table: N;
  readonly instance?: string;
  readonly where?: Checked<T[Self]["where"], PackColumn<N>, PackCondition>;
  readonly via?: ViaOf<T[Self], N, T, Self>;
  readonly conflict?: PackConflict<PackColumn<N>>;
};

/** Checks each table of a pack against its block table. */
export type PackTables<T extends Readonly<Record<string, PackTable>>> = {
  readonly [K in keyof T & string]: T[K]["table"] extends PackTableName
    ? PackTableOf<T[K]["table"], T, K>
    : { readonly table: PackTableName };
};

/**
 * A declared offline pack (ADR 1326): the block tables a device holds for one
 * job of work, how their rows join, and how device changes meet server changes.
 * `better-supabase powersync streams` compiles it to one sync stream.
 */
export interface OfflinePack<
  T extends Readonly<Record<string, PackTable>> = Readonly<
    Record<string, PackTable>
  >,
> {
  readonly apiVersion: 1;
  /** The stream's name, in snake case. */
  readonly name: string;
  /**
   * The subscription parameters the conditions read (`{ parameter: "from" }`),
   * which the app passes when it subscribes.
   */
  readonly parameters?: readonly string[];
  readonly tables: T;
}

const NAME = /^[a-z][a-z0-9_]*$/;

/**
 * Declares an offline pack. The tables, columns and joins are checked against
 * the blocks' names, so a typo fails the type check.
 *
 * ```ts
 * export const technicianDay = definePack({
 *   apiVersion: 1,
 *   name: "technician_day",
 *   parameters: ["from", "to"],
 *   tables: {
 *     jobs: {
 *       table: "dispatch.workOrders",
 *       where: {
 *         technician: "user",
 *         startsAt: {
 *           gte: { parameter: "from" },
 *           lt: { parameter: "to" },
 *         },
 *       },
 *       conflict: { rule: "last-writer-wins", by: "updatedAt" },
 *     },
 *     parts: {
 *       table: "dispatch.parts",
 *       via: { pack: "jobs", on: { workOrder: "id" } },
 *       conflict: { rule: "append-only" },
 *     },
 *   },
 * });
 * ```
 */
export function definePack<const T extends Readonly<Record<string, PackTable>>>(
  pack: OfflinePack<T> & { readonly tables: PackTables<T> },
): OfflinePack<T> {
  // A pack from an untyped config can carry another version.
  const version: unknown = pack.apiVersion;

  if (version !== 1) {
    throw new TypeError(
      `better-supabase: offline pack apiVersion ${String(version)} is not supported; use 1`,
    );
  }

  if (!NAME.test(pack.name)) {
    throw new TypeError(
      `better-supabase: offline pack name "${pack.name}" is not snake case`,
    );
  }

  for (const [key, table] of Object.entries(pack.tables)) {
    if (!NAME.test(key)) {
      throw new TypeError(
        `better-supabase: offline pack ${pack.name} table key "${key}" is not snake case`,
      );
    }

    if (table.via !== undefined) {
      if (!(table.via.pack in pack.tables) || table.via.pack === key) {
        throw new TypeError(
          `better-supabase: ${pack.name}.${key} joins "${table.via.pack}", which is not another table of the pack`,
        );
      }

      if (Object.keys(table.via.on).length !== 1) {
        throw new TypeError(
          `better-supabase: ${pack.name}.${key} joins on ${String(Object.keys(table.via.on).length)} columns; name one pair`,
        );
      }
    }
  }

  return pack;
}

/** Whether `value` is an offline pack, for config validation. */
export function isOfflinePack(value: unknown): value is OfflinePack {
  return (
    typeof value === "object" &&
    value !== null &&
    "apiVersion" in value &&
    value.apiVersion === 1 &&
    "name" in value &&
    typeof value.name === "string" &&
    "tables" in value &&
    typeof value.tables === "object" &&
    value.tables !== null
  );
}

/**
 * A pack table on the device: its SQLite table and its columns by the logical
 * names the pack uses. `powersync streams` writes these into `schema.ts` as
 * `packTables`.
 */
export interface PackLocalTable {
  readonly table: string;
  readonly columns: Readonly<Record<string, string>>;
}

/** How one writable pack table reaches the server. */
export interface PackTableRoute {
  /**
   * Replays a change through the block (its client or RPC), as an upload route
   * does. Block tables take writes only through their functions.
   */
  readonly write: UploadFunction;
  /**
   * The server's row now, keyed by the local column names, or `null` when it is
   * gone. The conflict rules other than plain `append-only` need it.
   */
  readonly read?: (
    id: string,
  ) => PromiseLike<Result<Readonly<Record<string, unknown>> | null>>;
}

/** Who won a conflict a rule settled. */
export interface PackResolution {
  readonly pack: string;
  /** The pack table's key. */
  readonly table: string;
  readonly entry: CrudEntryLike;
  readonly rule: PackConflict["rule"];
  /** `server`: the change was dropped; `merged`: `merge` built the write. */
  readonly winner: "device" | "server" | "merged";
}

export interface PackRoutesOptions {
  /** Called for each change a rule settled against a newer server row. */
  readonly onResolved?: (resolution: PackResolution) => void;
}

/** The writable tables of a pack: those with a `conflict` rule. */
export type WritableKey<T extends Readonly<Record<string, PackTable>>> = {
  readonly [K in keyof T & string]: T[K] extends {
    readonly conflict: PackConflict;
  }
    ? K
    : never;
}[keyof T & string];

type Row = Readonly<Record<string, unknown>>;

/** A comparable instant for a Postgres or ISO timestamp; NaN when it isn't one. */
function instant(value: unknown): number {
  if (typeof value !== "string") {
    return Number.NaN;
  }

  const iso = value
    .trim()
    .replace(" ", "T")
    .replace(/([+-]\d{2})$/, "$1:00");

  return Date.parse(iso);
}

/** Whether `a` is a later version than `b`. Timestamps compare as instants. */
function later(a: unknown, b: unknown): boolean {
  const left = instant(a);
  const right = instant(b);

  if (!Number.isNaN(left) && !Number.isNaN(right)) {
    return left > right;
  }

  return String(a) > String(b);
}

const same = (a: unknown, b: unknown): boolean => !later(a, b) && !later(b, a);

function readOnly(pack: string, key: string): UploadFunction {
  return () =>
    Promise.resolve(
      err(
        dbError(
          "forbidden",
          `better-supabase: ${pack}.${key} is read-only on the device; give it a conflict rule to upload changes`,
        ),
      ),
    );
}

/**
 * The upload routes of a pack's tables, by SQLite table, for
 * `createUploadConnector({ tables })`. Each writable table replays through its
 * `write` under the table's conflict rule; a read-only table refuses every
 * change, which the connector discards and reports.
 *
 * ```ts
 * const connector = createUploadConnector({
 *   endpoint,
 *   supabase,
 *   tables: packRoutes(technicianDay, packTables.technician_day, {
 *     jobs: { write: replayJob, read: readJob },
 *     parts: { write: replayPart },
 *   }),
 * });
 * ```
 */
export function packRoutes<T extends Readonly<Record<string, PackTable>>>(
  pack: OfflinePack<T>,
  local: { readonly [K in keyof T & string]: PackLocalTable },
  routes: { readonly [K in WritableKey<T>]: PackTableRoute },
  options: PackRoutesOptions = {},
): Readonly<Record<string, UploadFunction>> {
  const out: Record<string, UploadFunction> = {};

  for (const [key, table] of Object.entries(pack.tables)) {
    const target = local[key];

    if (target === undefined) {
      throw new TypeError(
        `better-supabase: packTables has no ${pack.name}.${key}; run \`better-supabase powersync streams\``,
      );
    }

    if (table.conflict === undefined) {
      out[target.table] = readOnly(pack.name, key);
      continue;
    }

    // SAFETY: a table with a conflict rule is a WritableKey of the pack.
    const route = (routes as Readonly<Record<string, PackTableRoute>>)[key];

    if (route === undefined) {
      throw new TypeError(
        `better-supabase: ${pack.name}.${key} has a conflict rule and no route`,
      );
    }

    out[target.table] = resolving(
      { pack: pack.name, key, columns: target.columns },
      table.conflict,
      route,
      options,
    );
  }

  return out;
}

interface Target {
  readonly pack: string;
  readonly key: string;
  readonly columns: Readonly<Record<string, string>>;
}

function column(target: Target, logical: string): string {
  const name = target.columns[logical];

  if (name === undefined) {
    throw new TypeError(
      `better-supabase: ${target.pack}.${target.key} has no column ${logical} on the device`,
    );
  }

  return name;
}

async function serverRow(
  target: Target,
  route: PackTableRoute,
  id: string,
): Promise<Result<Row | null>> {
  if (route.read === undefined) {
    return err(
      dbError(
        "unsupported",
        `better-supabase: ${target.pack}.${target.key} needs a read route for its conflict rule`,
      ),
    );
  }

  return route.read(id);
}

function appendOnly(
  target: Target,
  rule: Extract<PackConflict, { readonly rule: "append-only" }>,
  route: PackTableRoute,
): UploadFunction {
  return async (entry) => {
    if (entry.op === "PUT") {
      const result = await route.write(entry);

      // An earlier upload of the same insert already landed.
      return !result.ok && result.error.kind === "conflict"
        ? ok(undefined)
        : result;
    }

    if (rule.after === undefined) {
      return err(
        dbError(
          "invalid_request",
          `better-supabase: ${target.pack}.${target.key} is append-only; a ${entry.op} can't upload`,
        ),
      );
    }

    const server = await serverRow(target, route, entry.id);

    if (!server.ok) {
      return server;
    }

    const state = server.data?.[column(target, rule.after.column)];

    if (typeof state === "string" && rule.after.in.includes(state)) {
      return err(
        dbError(
          "conflict",
          `better-supabase: ${target.pack}.${target.key} ${entry.id} is ${state} on the server and can't change`,
          { hint: "TABLE_APPEND_ONLY" },
        ),
      );
    }

    return route.write(entry);
  };
}

/**
 * Applies a timestamped rule to a `PATCH`; `PUT` and `DELETE` replay as they
 * are, since an insert has no server row to meet and a delete has nothing to
 * keep.
 */
function versioned(
  target: Target,
  rule: Exclude<PackConflict, { readonly rule: "append-only" }>,
  route: PackTableRoute,
  options: PackRoutesOptions,
): UploadFunction {
  const by = column(target, rule.by);

  const report = (
    entry: CrudEntryLike,
    winner: PackResolution["winner"],
  ): void => {
    options.onResolved?.({
      pack: target.pack,
      table: target.key,
      entry,
      rule: rule.rule,
      winner,
    });
  };

  return async (entry) => {
    if (entry.op !== "PATCH") {
      return route.write(entry);
    }

    const server = await serverRow(target, route, entry.id);

    if (!server.ok) {
      return server;
    }

    if (server.data === null) {
      return err(
        dbError(
          "not_found",
          `better-supabase: ${target.pack}.${target.key} ${entry.id} is gone on the server`,
        ),
      );
    }

    const row = server.data;
    const local = entry.opData ?? {};
    const base = entry.previousValues;

    // Without the synced row, a server stamp after the device's edit is the
    // only sign that the server changed it.
    const changed =
      base !== undefined && by in base
        ? !same(row[by], base[by])
        : later(row[by], local[by]);

    switch (rule.rule) {
      case "last-writer-wins": {
        if (later(row[by], local[by])) {
          report(entry, "server");

          return ok(undefined);
        }

        return route.write(entry);
      }

      case "server-wins": {
        if (changed) {
          report(entry, "server");

          return ok(undefined);
        }

        return route.write(entry);
      }

      case "merge": {
        if (!changed) {
          return route.write(entry);
        }

        const patch = rule.merge({ base, local, server: row });

        if (patch === undefined) {
          report(entry, "server");

          return ok(undefined);
        }

        report(entry, "merged");

        return route.write({ ...entry, opData: patch });
      }

      default: {
        const unhandled: never = rule;
        throw new TypeError(
          `Unhandled pack conflict rule ${String(unhandled)}`,
        );
      }
    }
  };
}

function resolving(
  target: Target,
  rule: PackConflict,
  route: PackTableRoute,
  options: PackRoutesOptions,
): UploadFunction {
  return rule.rule === "append-only"
    ? appendOnly(target, rule, route)
    : versioned(target, rule, route, options);
}
