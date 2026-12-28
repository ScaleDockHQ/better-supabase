import type { SqlQuery } from "../compile/sql.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { DeleteExt, Db, FindExt } from "../core/repository-types.ts";
import type { AsyncResult, Err, Ok } from "../core/result.ts";
import type { WhereInput } from "../ir/args.ts";
import type {
  AnyFunctions,
  AnyModels,
  Insert,
  Row,
  TableKey,
  Update,
} from "../schema/types.ts";
import type {
  OutputColumn,
  SortTerm,
  SqlCondition,
  SqlExpression,
  Subquery,
} from "./expression.ts";
import type { RunOptions, StreamOptions } from "./run.ts";

/** A row type per name: a table's or a `with` query's. */
type Rows = Readonly<Record<string, object>>;

/** The columns of the tables a query reads, by the name they have in it. */
export type SqlTables<S> = {
  readonly [A in keyof S]: {
    readonly [C in keyof S[A]]-?: SqlExpression<S[A][C]>;
  };
};

/** The columns a query returns, for `orderBy`. */
export type SqlOutput<R> = {
  readonly [K in keyof R]-?: OutputColumn<R[K]>;
};

type Selected = Readonly<Record<string, SqlExpression<unknown>>>;

/** The row of `select((t) => ({ ... }))`. */
export type SelectedRow<F> = {
  -readonly [K in keyof F]: F[K] extends SqlExpression<infer V> ? V : never;
};

type NullableRow<R> = { [K in keyof R]: R[K] | null };

/**
 * The names `with` gave to queries. `from` and the joins have one overload for
 * these and one for the tables: a type that picks the row with `N extends keyof
 * M ? ...` makes TypeScript pair every table name with every other, which took
 * TypeScript 6 out of memory on 1,200 tables.
 */
type WithKey<W extends Rows> = Extract<keyof W, string>;

interface Aliased<A extends string> {
  /** The name of this table in the query; needed to read a table twice. */
  readonly as?: A;
}

/**
 * Options of a table in a query. They are the repository's: `where` takes the
 * same filter as `list`, and the plugins' options (`allTenants`, `withDeleted`)
 * apply to this table alone.
 */
export type SourceOptions<
  M extends AnyModels,
  E,
  N extends keyof M,
  A extends string,
> = Aliased<A> & { readonly where?: WhereInput<M, N> } & FindExt<E, M, N>;

/** A statement's text and parameters. */
interface Printable {
  /**
   * The statement as it would run, plugins applied, without a connection. The
   * parameters are in the form the driver gets.
   */
  toSql(): AsyncResult<SqlQuery>;
}

interface RowsOf<R> extends Printable {
  all(options?: RunOptions): AsyncResult<R[]>;
  /** The first row, or `null` without one. */
  first(options?: RunOptions): AsyncResult<R | null>;
}

/** A query as it stands: run it, read it as a stream, or use it in another. */
interface Query<R> extends Subquery<R>, RowsOf<R> {
  /**
   * Reads the rows through a server-side cursor, `batchSize` at a time, in one
   * transaction as the bound role. Leaving the loop early closes the cursor and
   * frees the connection. Errors, an aborted `signal` included, are thrown as
   * `DbException`s, because a `for await` has no place for a `Result`.
   */
  stream(options?: StreamOptions): AsyncGenerator<R, void, undefined>;
  /** Rows of either query, without duplicates. */
  union(query: Subquery<R>): CompoundQuery<R>;
  /** Rows of both queries, duplicates included. */
  unionAll(query: Subquery<R>): CompoundQuery<R>;
  /** Rows both queries return. */
  intersect(query: Subquery<R>): CompoundQuery<R>;
  /** Rows this query returns and the other doesn't. */
  except(query: Subquery<R>): CompoundQuery<R>;
}

type OneOrMany<T> = T | readonly T[];

/** The result of a set operation. It sorts by the columns it returns. */
export interface CompoundQuery<R> extends Query<R> {
  orderBy(
    pick: (output: SqlOutput<R>) => OneOrMany<SortTerm>,
  ): CompoundQuery<R>;
  limit(limit: number): CompoundQuery<R>;
  offset(offset: number): CompoundQuery<R>;
}

/** A `select`. `S` holds the row of each table in reach, `R` the row it returns. */
export interface SelectQuery<
  M extends AnyModels,
  E,
  W extends Rows,
  S,
  R,
> extends Query<R> {
  innerJoin<const N extends WithKey<W>, const A extends string = N>(
    query: N,
    on: (tables: SqlTables<S & { [K in A]: W[N] }>) => SqlCondition,
    options?: Aliased<A>,
  ): SelectQuery<M, E, W, S & { [K in A]: W[N] }, R>;
  innerJoin<const N extends TableKey<M>, const A extends string = N>(
    table: N,
    on: (tables: SqlTables<S & { [K in A]: Row<M, N> }>) => SqlCondition,
    options?: SourceOptions<M, E, N, A>,
  ): SelectQuery<M, E, W, S & { [K in A]: Row<M, N> }, R>;
  /** Keeps the rows without a match; the joined table's columns can be `null`. */
  leftJoin<const N extends WithKey<W>, const A extends string = N>(
    query: N,
    on: (tables: SqlTables<S & { [K in A]: W[N] }>) => SqlCondition,
    options?: Aliased<A>,
  ): SelectQuery<M, E, W, S & { [K in A]: NullableRow<W[N]> }, R>;
  /** Keeps the rows without a match; the joined table's columns can be `null`. */
  leftJoin<const N extends TableKey<M>, const A extends string = N>(
    table: N,
    on: (tables: SqlTables<S & { [K in A]: Row<M, N> }>) => SqlCondition,
    options?: SourceOptions<M, E, N, A>,
  ): SelectQuery<M, E, W, S & { [K in A]: NullableRow<Row<M, N>> }, R>;
  /** What the query returns. Without it: every readable column of `from`. */
  select<const F extends Selected>(
    pick: (tables: SqlTables<S>) => F,
  ): SelectQuery<M, E, W, S, SelectedRow<F>>;
  /** A condition on the rows. A second `where` narrows the first. */
  where(
    pick: (tables: SqlTables<S>) => SqlCondition,
  ): SelectQuery<M, E, W, S, R>;
  groupBy(
    pick: (tables: SqlTables<S>) => OneOrMany<SqlExpression<unknown>>,
  ): SelectQuery<M, E, W, S, R>;
  /** A condition on the groups. */
  having(
    pick: (tables: SqlTables<S>) => SqlCondition,
  ): SelectQuery<M, E, W, S, R>;
  orderBy(
    pick: (tables: SqlTables<S>, output: SqlOutput<R>) => OneOrMany<SortTerm>,
  ): SelectQuery<M, E, W, S, R>;
  /** Drops duplicate rows. */
  distinct(): SelectQuery<M, E, W, S, R>;
  limit(limit: number): SelectQuery<M, E, W, S, R>;
  offset(offset: number): SelectQuery<M, E, W, S, R>;
}

/** A row to write, where a column also takes an expression. */
type Written<T> = {
  readonly [K in keyof T]: T[K] | SqlExpression<Exclude<T[K], undefined>>;
};

/** A write that can run. */
interface Runnable extends Printable {
  /** Runs the write and returns how many rows it wrote. */
  run(options?: RunOptions): AsyncResult<{ count: number }>;
}

interface Returning<M extends AnyModels, T extends keyof M> {
  /**
   * Returns the written rows, or the columns `pick` names. It needs a select
   * policy that shows the row, as `returning` does in SQL.
   */
  returning(): RowsOf<Row<M, T>>;
  returning<const F extends Selected>(
    pick: (tables: SqlTables<{ [K in T]: Row<M, T> }>) => F,
  ): RowsOf<SelectedRow<F>>;
}

export interface InsertQuery<M extends AnyModels, T extends keyof M>
  extends Runnable, Returning<M, T> {
  /**
   * What to do with a row whose `columns`, one unique key, exist: update it
   * with the given values (the default) or leave it.
   */
  onConflict(
    columns: readonly Extract<keyof Row<M, T>, string>[],
    action?: "update" | "ignore",
  ): InsertQuery<M, T>;
}

/** An update or delete with its rows picked. */
export interface FilteredWrite<M extends AnyModels, T extends keyof M>
  extends Runnable, Returning<M, T> {
  /** Narrows the rows further. */
  where(
    pick: (tables: SqlTables<{ [K in T]: Row<M, T> }>) => SqlCondition,
  ): FilteredWrite<M, T>;
  /** Fails with `max_affected`, and writes nothing, when more rows match. */
  maxAffected(maxAffected: number): FilteredWrite<M, T>;
}

/** An update or delete that has not said yet which rows it is for. */
export interface UnfilteredWrite<M extends AnyModels, T extends keyof M> {
  where(
    pick: (tables: SqlTables<{ [K in T]: Row<M, T> }>) => SqlCondition,
  ): FilteredWrite<M, T>;
  /** Writes every row the role and the plugins let it reach. */
  allowAll(): FilteredWrite<M, T>;
}

/** `override`: keep the caller's values for columns the plugins fill. */
interface Override {
  readonly override?: boolean;
}

/**
 * `db.$sql`: SQL over the generated schema, as the bound role. The plugins
 * apply to every table it names, as they do to the repositories.
 */
export interface SqlBuilder<
  M extends AnyModels,
  E = unknown,
  W extends Rows = Record<never, never>,
> {
  /** Reads a query named by `with`. */
  from<const N extends WithKey<W>, const A extends string = N>(
    query: N,
    options?: Aliased<A>,
  ): SelectQuery<M, E, W, { [K in A]: W[N] }, W[N]>;
  /** Reads a table, scoped by the plugins. */
  from<const N extends TableKey<M>, const A extends string = N>(
    table: N,
    options?: SourceOptions<M, E, N, A>,
  ): SelectQuery<M, E, W, { [K in A]: Row<M, N> }, Row<M, N>>;
  /** Names a query, so `from` and the joins of the returned builder can read it. */
  with<const N extends string, R extends object>(
    name: N,
    query: Subquery<R>,
  ): SqlBuilder<M, E, W & { [K in N]: R }>;
  insert<const T extends TableKey<M>>(
    table: T,
    options?: Override,
  ): { values(rows: OneOrMany<Written<Insert<M, T>>>): InsertQuery<M, T> };
  update<const T extends TableKey<M>>(
    table: T,
    options?: Override & FindExt<E, M, T>,
  ): {
    /** The new values, or a callback that computes them from the row's columns. */
    set(
      patch:
        | Written<Update<M, T>>
        | ((
            tables: SqlTables<{ [K in T]: Row<M, T> }>,
          ) => Written<Update<M, T>>),
    ): UnfilteredWrite<M, T>;
  };
  delete<const T extends TableKey<M>>(
    table: T,
    options?: DeleteExt<E, M, T>,
  ): UnfilteredWrite<M, T>;
  /**
   * Runs a statement written as a `sql` fragment. The rows come back as the
   * driver returns them, under database names; nothing checks `R`.
   *
   * The plugins can't see into the statement. When one of them filters rows
   * (tenants, soft deletes), the call is refused without `unscoped: true`. RLS
   * applies either way.
   */
  raw<R extends object = Record<string, unknown>>(
    statement: SqlExpression<unknown>,
    options?: { readonly unscoped?: boolean },
  ): RowsOf<R>;
}

/** The data of a returned `Result`, or the returned value itself. */
export type TransactionData<R> =
  R extends Ok<infer T> ? T : R extends Err<unknown> ? never : R;

/** What a db bound over direct Postgres has besides the repositories. */
export interface PostgresMethods<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  B,
> {
  /** Typed SQL as the bound role: joins, aggregates, streams, writes. */
  readonly $sql: SqlBuilder<M, E>;
  /**
   * Runs `fn` in one transaction as the bound role. `tx` has the same methods
   * as `db`. A returned failed `Result` and a throw roll back, and come back as
   * the error of the result; `tx.$transaction` is a savepoint, which rolls back
   * alone.
   */
  $transaction<R>(
    fn: (tx: PostgresDb<M, F, E, B>) => PromiseLike<R>,
  ): AsyncResult<TransactionData<R>>;
  /** Same connection and role with more context (for example a tenant). */
  $with(context: RequestContext): PostgresDb<M, F, E, B>;
  /** Same connection and role without plugins. RLS still applies. */
  $withoutPlugins(options?: {
    readonly keep?: readonly string[];
  }): PostgresDb<M, F, unknown, B>;
}

/** A role-bound db over direct Postgres. */
export type PostgresDb<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  B = unknown,
> = PostgresMethods<M, F, E, B> & Db<M, F, E, undefined, B>;
