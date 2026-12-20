import type { Result as BetterResult } from "better-result";

import type { DbError } from "../core/errors.ts";
import type { ApplyExtension } from "../core/plugin.ts";
import type {
  InferReadSetParams,
  ReadSet,
  ReadSetResult,
} from "../core/read-set.ts";
import type {
  CursorPageParams,
  Db,
  DeleteOptions,
  DeleteExt,
  FindExt,
  GetKey,
  ManyOutcome,
  ManyResult,
  ManyWriteOptions,
  NoArgName,
  OffsetPageOptions,
  OffsetRangeOptions,
  OverloadOptions,
  OverloadedName,
  OverloadReturns,
  PageOf,
  PlainName,
  RawRpcOptions,
  Returned,
  RowFilter,
  RpcParams,
  RpcOptions,
  UpdateOptions,
  UpsertOptions,
  UpsertManyOptions,
  WriteOptions,
  WriteManyOptions,
} from "../core/repository-types.ts";
import type { BetterResultApi, Result } from "../core/result.ts";
import type { TextSearchParams, SearchScore } from "../core/search.ts";
import type { InferResult, QuerySpec } from "../core/spec.ts";
import type {
  AggregateOptions,
  AggregateResult,
  CountOptions,
  GetOptions,
  ListParams,
  Payload,
} from "../ir/args.ts";
import type {
  ListDefinition,
  ListExtra,
  ListPage,
  ListPagination,
  ListQuery,
} from "../list/list-query.ts";
import type {
  AnyFunctions,
  AnyModels,
  Insert,
  PrimaryKeyValue,
  TableKey,
  TableMeta,
  Update,
} from "../schema/types.ts";

import { AsyncResult, toBetterResult, toDbError } from "../core/result.ts";

/**
 * Better-result's `Result` namespace with the function each `DbError` goes
 * through.
 */
export interface BetterResultMapping<E> {
  readonly Result: BetterResultApi<unknown, unknown>;
  readonly mapError: (error: DbError) => E;
}

/** What `withBetterResult` calls on a `defineBetterResultErrors` converter. */
export interface BetterResultErrorsLike {
  (result: AsyncResult<unknown>): unknown;
  map(error: DbError): unknown;
}

/** A `defineBetterResultErrors` converter or a `{ Result, mapError }` mapping. */
export type BetterResultConverter =
  | BetterResultErrorsLike
  | BetterResultMapping<unknown>;

/** The error type a converter produces. */
export type ConvertedError<X> =
  X extends BetterResultMapping<infer E>
    ? E
    : X extends { map(error: DbError): infer E }
      ? E
      : never;

type Out<T, Err> = Promise<BetterResult<T, Err>>;

/**
 * A repository whose reads and writes return better-result values. Its
 * signatures mirror `Repository`, so `select` and `include` still type the
 * rows.
 */
export interface BetterResultRepository<
  M extends AnyModels,
  T extends TableKey<M>,
  E,
  Err,
> {
  readonly $tableName: T;
  readonly $meta: TableMeta;

  list<const A extends ListParams<M, T> & FindExt<E, M, T>>(
    args?: A,
  ): Out<Payload<M, T, A>[], Err>;
  page<
    const A extends (
      | OffsetPageOptions<M, T>
      | OffsetRangeOptions<M, T>
      | CursorPageParams<M, T>
    ) &
      FindExt<E, M, T>,
  >(
    args: A,
  ): Out<PageOf<M, T, A>, Err>;
  get<const A extends GetOptions<M, T> & FindExt<E, M, T>>(
    key: GetKey<M, T>,
    args?: A,
  ): Out<
    A extends { readonly optional: true }
      ? Payload<M, T, A> | null
      : Payload<M, T, A>,
    Err
  >;
  count(args?: CountOptions<M, T> & FindExt<E, M, T>): Out<number, Err>;
  counted(
    args?: CountOptions<M, T> & FindExt<E, M, T>,
  ): Out<{ readonly count: number; readonly capped: boolean }, Err>;
  aggregate<const A extends AggregateOptions<M, T> & FindExt<E, M, T>>(
    args: A,
  ): Out<AggregateResult<M, T, A>, Err>;

  create<const A extends WriteOptions<M, T> = {}>(
    data: Insert<M, T>,
    args?: A,
  ): Out<Returned<M, T, A>, Err>;
  create<const A extends WriteManyOptions<M, T> = {}>(
    rows: readonly Insert<M, T>[],
    args?: A,
  ): Out<ManyOutcome<M, T, A, true>, Err>;
  update(
    filter: RowFilter<M, T>,
    patch: Update<M, T>,
  ): Out<{ count: number }, Err>;
  update<
    const A extends ManyWriteOptions<M, T> & {
      readonly allowAll?: boolean;
    } & FindExt<E, M, T>,
  >(
    filter: RowFilter<M, T>,
    patch: NoInfer<Update<M, T>>,
    args: A,
  ): Out<ManyResult<M, T, A>, Err>;
  update<const A extends UpdateOptions<M, T> = {}>(
    id: PrimaryKeyValue<M, T>,
    patch: Update<M, T>,
    args?: A,
  ): Out<Returned<M, T, A>, Err>;
  upsert<const A extends UpsertOptions<M, T> = {}>(
    data: Insert<M, T>,
    args?: A,
  ): Out<
    A extends { readonly ignoreDuplicates: true }
      ? Returned<M, T, A> | null
      : Returned<M, T, A>,
    Err
  >;
  upsert<const A extends UpsertManyOptions<M, T> = {}>(
    rows: readonly Insert<M, T>[],
    args?: A,
  ): Out<ManyOutcome<M, T, A, true>, Err>;
  delete(filter: RowFilter<M, T>): Out<{ count: number }, Err>;
  delete<
    const A extends ManyWriteOptions<M, T> &
      DeleteExt<E, M, T> &
      FindExt<E, M, T>,
  >(
    filter: RowFilter<M, T>,
    args: A,
  ): Out<ManyResult<M, T, A>, Err>;
  delete(
    id: PrimaryKeyValue<M, T>,
    args?: DeleteOptions & DeleteExt<E, M, T>,
  ): Out<void, Err>;
}

/**
 * Plugin methods that return an `AsyncResult` return a better-result value. A
 * generic plugin method keeps its parameters but loses its type parameters;
 * call it on `$db` and pass the result to `$from` instead.
 */
export type BetterResultMethods<X, Err> = {
  readonly [K in keyof X]: X[K] extends (
    ...args: infer P
  ) => AsyncResult<infer R>
    ? (...args: P) => Out<R, Err>
    : X[K];
};

export type BetterResultRepositoryOf<
  M extends AnyModels,
  T extends TableKey<M>,
  E,
  Err,
> = BetterResultRepository<M, T, E, Err> &
  BetterResultMethods<ApplyExtension<E, M, T, "methods">, Err>;

export interface BetterResultHelpers<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  Err,
> {
  /** The `db` this view wraps, for everything that returns plain results. */
  readonly $db: Db<M, F, E, C>;
  /** Converts any `AsyncResult`, such as one from a plugin method or `$with`. */
  $from<T>(
    result: AsyncResult<T> | Result<T> | PromiseLike<Result<T>>,
  ): Out<T, Err>;
  $rpc<N extends PlainName<F>>(
    name: N,
    ...rest: [...RpcParams<F, N>, options: RawRpcOptions]
  ): Out<unknown, Err>;
  $rpc<N extends PlainName<F>, R = F[N]["Returns"]>(
    name: N,
    ...rest: [...RpcParams<F, N>, options?: RpcOptions<R>]
  ): Out<R, Err>;
  $rpc<N extends OverloadedName<F>, const A extends F[N]["Args"]>(
    name: N,
    args: OverloadOptions<F[N], A>,
    options: RawRpcOptions,
  ): Out<unknown, Err>;
  $rpc<
    N extends OverloadedName<F>,
    const A extends F[N]["Args"],
    R = OverloadReturns<F[N], A>,
  >(
    name: N,
    args: OverloadOptions<F[N], A>,
    options?: RpcOptions<R>,
  ): Out<R, Err>;
  $rpc<N extends NoArgName<F>>(
    name: N,
  ): Out<OverloadReturns<F[N], Record<never, never>>, Err>;
  $table<T extends TableKey<M>>(
    name: T,
  ): BetterResultRepositoryOf<M, T, E, Err>;
  $run<S extends QuerySpec<TableKey<M>>>(
    spec: S,
    options?: { readonly signal?: AbortSignal },
  ): Out<InferResult<S>, Err>;
  $many<S extends ReadSet>(
    readSet: S,
    params: InferReadSetParams<S>,
    options?: { readonly signal?: AbortSignal },
  ): Out<ReadSetResult<S>, Err>;
  $many<const S extends readonly QuerySpec<TableKey<M>>[]>(
    specs: S,
    options?: { readonly signal?: AbortSignal },
  ): Out<{ -readonly [K in keyof S]: InferResult<S[K]> }, Err>;
  $search<T extends TableKey<M>, const A extends TextSearchParams<M, T>>(
    table: T,
    args: A,
  ): Out<(Payload<M, T, A> & SearchScore<A>)[], Err>;
  /** Runs a list query (`defineListQuery`) like `list.run(db, query, extra)`. */
  $list<
    T extends TableKey<M>,
    S extends string,
    LF extends string,
    LC extends boolean,
    P extends ListPagination,
    const A extends ListExtra<M, T> & FindExt<E, M, T>,
  >(
    list: ListDefinition<M, T, E, S, LF, LC, P>,
    query: ListQuery<S, LF>,
    extra?: A,
  ): Out<ListPage<Payload<M, T, A>, LF, LC, P>, Err>;
}

/** A `db` whose repositories and helpers return better-result values. */
export type BetterResultDb<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  Err,
> = {
  readonly [T in TableKey<M>]: BetterResultRepositoryOf<M, T, E, Err>;
} & BetterResultHelpers<M, F, E, C, Err>;

type Convert = (result: AsyncResult<unknown>) => unknown;

const HELPERS = ["$rpc", "$run", "$many", "$search"] as const;

function isSettledDbResult(value: unknown): value is Result<unknown> {
  if (typeof value !== "object" || value === null || !("ok" in value)) {
    return false;
  }

  // SAFETY: checked non-null object with "ok" property.
  const record = value as { ok: unknown; data?: unknown; error?: unknown };

  if (record.ok === true) {
    return "data" in record;
  }

  if (record.ok === false) {
    return "error" in record;
  }

  return false;
}

function normalizeSettledDbResult(value: Result<unknown>): Result<unknown> {
  if (value.ok) {
    return value;
  }

  return { ok: false, data: null, error: toDbError(value.error) };
}

function isThenable(value: unknown): value is PromiseLike<unknown> {
  return (
    (typeof value === "object" || typeof value === "function") &&
    value !== null &&
    "then" in value &&
    // SAFETY: checked non-null object/function with "then" property.
    typeof (value as { then?: unknown }).then === "function"
  );
}

function isAsyncResultLike(value: unknown): value is AsyncResult<unknown> {
  if (value instanceof AsyncResult) {
    return true;
  }

  return (
    isThenable(value) &&
    "orThrow" in value &&
    "map" in value &&
    // SAFETY: checked thenable object with orThrow/map properties.
    typeof (value as { orThrow?: unknown }).orThrow === "function" &&
    // SAFETY: checked thenable object with orThrow/map properties.
    typeof (value as { map?: unknown }).map === "function"
  );
}

function converterOf(toResult: BetterResultConverter): Convert {
  if (typeof toResult === "function") {
    return (result) => toResult(result);
  }

  return (result) => toBetterResult(result, toResult.Result, toResult.mapError);
}

/** The parts of a `db` the view reads; tables come from `$table`. */
interface DbLike {
  $table(name: string): unknown;
  readonly $rpc: unknown;
  readonly $run: unknown;
  readonly $many: unknown;
  readonly $search: unknown;
}

function view(db: DbLike, convert: Convert): object {
  const from = (value: unknown): unknown => {
    if (value instanceof AsyncResult) {
      return convert(value);
    }

    if (isSettledDbResult(value)) {
      return convert(
        AsyncResult.from(() =>
          Promise.resolve(normalizeSettledDbResult(value)),
        ),
      );
    }

    if (isThenable(value)) {
      return Promise.resolve(value).then((settled) => {
        if (!isSettledDbResult(settled)) {
          throw new TypeError(
            "better-supabase: expected a database Result from $from()",
          );
        }

        return convert(
          AsyncResult.from(() =>
            Promise.resolve(normalizeSettledDbResult(settled)),
          ),
        );
      });
    }

    throw new TypeError(
      "better-supabase: expected an AsyncResult, Result, or PromiseLike<Result> in $from()",
    );
  };

  const wrap = (value: unknown): unknown => {
    if (isAsyncResultLike(value) || isSettledDbResult(value)) {
      return from(value);
    }

    if (isThenable(value)) {
      return Promise.resolve(value).then((settled) =>
        isSettledDbResult(settled) ? from(settled) : settled,
      );
    }

    return value;
  };

  const call = (
    target: object,
    method: unknown,
    name: string,
    args: unknown[],
  ): unknown => {
    if (typeof method !== "function") {
      throw new TypeError(`better-supabase: ${name} is not a function`);
    }

    return wrap(method.apply(target, args));
  };

  const repositories = new WeakMap<object, object>();

  const repository = (target: unknown, name: string): object => {
    if (typeof target !== "object" || target === null) {
      throw new TypeError(`better-supabase: unknown table ${name}`);
    }

    const cached = repositories.get(target);

    if (cached) {
      return cached;
    }

    // A proxy, because the repository of a table the server loads on first
    // use (ADR 0611) has no own methods to list.
    const wrapped: object = new Proxy(target, {
      get(source, prop) {
        // SAFETY: a repository is an object of methods keyed by name.
        const value = (source as Record<PropertyKey, unknown>)[prop];

        return typeof prop === "string" && typeof value === "function"
          ? (...args: unknown[]) => call(source, value, prop, args)
          : value;
      },
    });

    repositories.set(target, wrapped);

    return wrapped;
  };

  const result: Record<PropertyKey, unknown> = {
    $db: db,
    $from: from,
    $table: (name: string): object => repository(db.$table(name), name),
    $list: (
      list: { run(db: object, query: unknown, extra?: unknown): unknown },
      query: unknown,
      extra?: unknown,
    ): unknown => wrap(list.run(db, query, extra)),
  };

  for (const key of HELPERS) {
    // A lean client has no $many or $search. It can still use the other methods.
    result[key] = (...args: unknown[]) => call(db, db[key], `db.${key}`, args);
  }

  // Tables are enumerable getters, possibly behind a prototype of block
  // clients. A lazy schema can register more tables after this view was used.
  const isTable = (prop: PropertyKey): prop is string => {
    if (typeof prop !== "string" || prop.startsWith("$")) {
      return false;
    }

    let source: object | null = db;

    while (source !== null) {
      const descriptor = Reflect.getOwnPropertyDescriptor(source, prop);

      if (descriptor) {
        return descriptor.enumerable === true;
      }

      source = Reflect.getPrototypeOf(source);
    }

    return false;
  };

  return new Proxy(result, {
    get(target, prop) {
      return isTable(prop) ? repository(db.$table(prop), prop) : target[prop];
    },
    has(target, prop) {
      return Reflect.has(target, prop) || isTable(prop);
    },
    ownKeys(target) {
      const keys = Reflect.ownKeys(target);

      for (const key in db) {
        if (!key.startsWith("$")) {
          keys.push(key);
        }
      }

      return keys;
    },
    getOwnPropertyDescriptor(target, prop) {
      if (!isTable(prop)) {
        return Reflect.getOwnPropertyDescriptor(target, prop);
      }

      return {
        configurable: true,
        enumerable: true,
        get: () => repository(db.$table(prop), prop),
      };
    },
  });
}

/**
 * A view of `db` whose repository methods, `$rpc`, `$run`, `$many`, `$search`
 * and list queries (`$list`) return better-result `Result` values. `toResult`
 * is a `defineBetterResultErrors` converter or `{ Result, mapError }`. `db`
 * itself is unchanged, and `$db` returns it.
 *
 * ```ts
 * import { Result, TaggedError } from "better-result";
 * import { defineBetterResultErrors } from "better-supabase";
 * import { withBetterResult } from "better-supabase/better-result";
 *
 * const toResult = defineBetterResultErrors(
 *   Result,
 *   { not_found: NotFound },
 *   DbFailure,
 * );
 * const rdb = withBetterResult(db, toResult);
 * const customer = await rdb.customers.get(id); // Result<Customer, NotFound | DbFailure>
 * ```
 */
export function withBetterResult<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  const X extends BetterResultConverter,
>(
  db: Db<M, F, E, C>,
  toResult: X,
): BetterResultDb<M, F, E, C, ConvertedError<X>> {
  // SAFETY: a Db has $table for every table key plus the $rpc, $run, $many and $search helpers.
  const source = db as DbLike;

  // SAFETY: view() wraps every repository method and helper the type lists, converting each AsyncResult with toResult.
  return view(source, converterOf(toResult)) as BetterResultDb<
    M,
    F,
    E,
    C,
    ConvertedError<X>
  >;
}
