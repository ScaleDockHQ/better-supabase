import type { SqlQuery } from "../compile/sql.ts";
import type { DbError } from "../core/errors.ts";
import type { AsyncResult } from "../core/result.ts";
import type { MutationOp } from "../ir/types.ts";
import type { TableMeta } from "../schema/types.ts";
import type { Statement } from "./compile.ts";
import type {
  CompoundState,
  Fields,
  JoinedSource,
  QueryState,
  SelectState,
  SetOperator,
  SortTerm,
  Source,
} from "./expression.ts";
import type { Connection, RunOptions, StreamOptions } from "./run.ts";

import { DbException, dbError } from "../core/errors.ts";
import { byKey } from "../core/row-keys.ts";
import { invalidRequest } from "../ir/build.ts";
import { simplify } from "../ir/simplify.ts";
import { and } from "../ir/types.ts";
import { StatementCompiler } from "./compile.ts";
import { OutputColumn, SqlExpression, SubqueryBase } from "./expression.ts";
import { execute, ensureTables, resultOf, streamRows } from "./run.ts";
import {
  References,
  conditionOf,
  scopeMutation,
  scopeReferences,
  selectionOf,
} from "./scope.ts";

/*
 * The builders without their types. `types.ts` describes them per schema and
 * `SqlBuilderRuntime` hands them out under those types. Each method returns a new
 * builder, so a query can be shared and extended.
 */

type Expression = SqlExpression<unknown>;

type Options = Readonly<Record<string, unknown>>;

/** `{ alias: { column: expression } }`, the argument of the callbacks. */
type Scope = Readonly<Record<string, Fields>>;

type ScopeCallback<T> = (tables: Scope, output: Outputs) => T;

type Outputs = Readonly<Record<string, OutputColumn<unknown>>>;

const PAST_PROTOCOLS = new Set<PropertyKey>([
  "then",
  "toJSON",
  "constructor",
  "valueOf",
  "toString",
]);

/** An object whose string keys are made on demand; other reads are undefined. */
function byName<T>(
  make: (name: string) => T,
  names: () => readonly string[],
): Readonly<Record<string, T>> {
  return new Proxy<Record<string, T>>(
    {},
    {
      get: (_target, name) =>
        typeof name !== "string" || PAST_PROTOCOLS.has(name)
          ? undefined
          : make(name),
      has: (_target, name) => typeof name === "string",
      ownKeys: () => [...names()],
      getOwnPropertyDescriptor: (_target, name) =>
        typeof name === "string"
          ? { value: make(name), enumerable: true, configurable: true }
          : undefined,
    },
  );
}

function columnsOf(connection: Connection, source: Source): Fields {
  return byName(
    (name) => new SqlExpression({ kind: "column", source, name }),
    () => columnNames(connection, source),
  );
}

/** For `{ ...t.customers }`: the columns a read without `select` returns. */
function columnNames(
  connection: Connection,
  source: Source,
): readonly string[] {
  if (source.query) {
    return queryNames(connection, source.query.state);
  }

  const table = connection.runner.runtime.meta.tables[source.table ?? ""];

  if (!table) {
    invalidRequest(
      `The columns of "${source.alias}" are not loaded yet; name them instead of spreading`,
    );
  }

  return Object.entries(table.columns).flatMap(([name, column]) =>
    column.selectable === false ? [] : [name],
  );
}

function queryNames(
  connection: Connection,
  state: QueryState,
): readonly string[] {
  if (state.kind === "compound") {
    return queryNames(connection, state.left);
  }

  return state.fields
    ? Object.keys(state.fields)
    : columnNames(connection, state.sources[0].source);
}

function scopeOf(connection: Connection, sources: readonly Source[]): Scope {
  const byAlias = new Map(sources.map((source) => [source.alias, source]));

  return byName(
    (alias) => {
      const source = byAlias.get(alias);

      if (!source) {
        invalidRequest(
          `"${alias}" is not in this query; it reads ${[...byAlias.keys()].join(", ")}`,
        );
      }

      return columnsOf(connection, source);
    },
    () => [...byAlias.keys()],
  );
}

function outputsOf(connection: Connection, state: QueryState): Outputs {
  return byName(
    (name) => new OutputColumn(name),
    () => queryNames(connection, state),
  );
}

function condition(name: string, value: unknown): Expression {
  if (!(value instanceof SqlExpression)) {
    invalidRequest(`${name}() needs a condition such as eq(...)`);
  }

  return value;
}

function sortTerms(value: unknown): readonly SortTerm[] {
  const terms: readonly unknown[] = Array.isArray(value) ? value : [value];

  return terms.map((term) => {
    if (
      typeof term !== "object" ||
      term === null ||
      !("by" in term) ||
      !("direction" in term) ||
      !(term.by instanceof SqlExpression || term.by instanceof OutputColumn)
    ) {
      invalidRequest("orderBy() needs asc(...) or desc(...)");
    }

    // SAFETY: only asc() and desc() build an object with `by` and `direction`,
    // and the compiler treats any direction but "desc" as "asc".
    return term as SortTerm;
  });
}

function stateOf(query: unknown, method: string): QueryState {
  if (!(query instanceof SubqueryBase)) {
    invalidRequest(`${method}() needs a query built with $sql.from()`);
  }

  return query["~state"];
}

/** `change()`, or `state` with the mistake it made. */
function changed<S extends QueryState>(state: S, change: () => Partial<S>): S {
  if (state.failure) {
    return state;
  }

  try {
    return { ...state, ...change() };
  } catch (cause) {
    if (cause instanceof DbException) {
      return { ...state, failure: cause.error };
    }

    throw cause;
  }
}

abstract class QueryBuilder<S extends QueryState> extends SubqueryBase {
  readonly "~state": S;
  protected readonly connection: Connection;

  constructor(connection: Connection, state: S) {
    super();
    this.connection = connection;
    this["~state"] = state;
  }

  protected abstract derive(change: () => Partial<S>): this;

  protected abstract scope(): Scope;

  protected sortBy(pick: ScopeCallback<unknown>): this {
    const state = this["~state"];

    return this.derive(() => {
      const terms = sortTerms(
        pick(this.scope(), outputsOf(this.connection, state)),
      );

      const orderBy: QueryState["orderBy"] = [...state.orderBy, ...terms];

      // SAFETY: orderBy is a field of every query state.
      return { orderBy } as Partial<S>;
    });
  }

  limit(limit: number): this {
    // SAFETY: limit is a field of every query state.
    return this.derive(() => ({ limit }) as Partial<S>);
  }

  offset(offset: number): this {
    // SAFETY: offset is a field of every query state.
    return this.derive(() => ({ offset }) as Partial<S>);
  }

  union(query: unknown): CompoundBuilder {
    return this.#combined("union", query);
  }

  unionAll(query: unknown): CompoundBuilder {
    return this.#combined("union all", query);
  }

  intersect(query: unknown): CompoundBuilder {
    return this.#combined("intersect", query);
  }

  except(query: unknown): CompoundBuilder {
    return this.#combined("except", query);
  }

  #combined(operator: SetOperator, query: unknown): CompoundBuilder {
    const left = this["~state"];

    const empty: CompoundState = {
      kind: "compound",
      operator,
      left,
      right: left,
      orderBy: [],
      limit: undefined,
      offset: undefined,
    };

    return new CompoundBuilder(
      this.connection,
      changed(empty, () => ({ right: stateOf(query, operator) })),
    );
  }

  all(options: RunOptions = {}): AsyncResult<unknown[]> {
    return this.#run(this["~state"], options);
  }

  first(options: RunOptions = {}): AsyncResult<unknown> {
    const state = this["~state"];

    return this.#run(
      { ...state, limit: Math.min(state.limit ?? 1, 1) },
      options,
    ).map((rows) => rows[0] ?? null);
  }

  stream(options: StreamOptions = {}): AsyncGenerator<unknown, void> {
    const state = this["~state"];

    return streamRows(
      this.connection,
      () => compiled(this.connection, state, true, options.signal),
      () => tableOf(this.connection, state),
      options,
    );
  }

  toSql(): AsyncResult<SqlQuery> {
    const state = this["~state"];

    return resultOf(
      this.connection,
      async () =>
        textOf(await compiled(this.connection, state, false, undefined)),
      () => tableOf(this.connection, state),
    );
  }

  #run(state: QueryState, options: RunOptions): AsyncResult<unknown[]> {
    const { connection } = this;

    return resultOf(
      connection,
      async () => {
        const statement = await compiled(
          connection,
          state,
          false,
          options.signal,
        );

        const { rows } = await execute(
          connection,
          statement,
          {
            table: tableOf(connection, state),
            operation: "select",
            rows: "json",
          },
          options,
        );

        return rows;
      },
      () => tableOf(connection, state),
    );
  }
}

function textOf({ text, params }: Statement): SqlQuery {
  return { text, params: [...params] };
}

/** The table errors and events of a query are about: the first one it reads. */
function tableOf(
  connection: Connection,
  state: QueryState,
): TableMeta | undefined {
  if (state.kind === "compound") {
    return tableOf(connection, state.left);
  }

  const { source } = state.sources[0];

  return source.query
    ? tableOf(connection, source.query.state)
    : connection.runner.runtime.meta.tables[source.table ?? ""];
}

async function compiled(
  connection: Connection,
  state: QueryState,
  streamed: boolean,
  signal: AbortSignal | undefined,
): Promise<Statement> {
  const { meta } = connection.runner.runtime;
  const references = new References();
  references.addState(state, true);

  await ensureTables(
    connection,
    meta,
    references.found.map(({ source }) => source),
  );

  return new StatementCompiler(
    meta.tables,
    scopeReferences(connection.runner, references, streamed, signal),
  ).query(state);
}

/** `select ... from ... where ...`. */
export class SelectBuilder extends QueryBuilder<SelectState> {
  readonly #withs: Withs;

  constructor(connection: Connection, state: SelectState, withs: Withs) {
    super(connection, state);
    this.#withs = withs;
  }

  protected derive(change: () => Partial<SelectState>): this {
    // SAFETY: no class extends SelectBuilder, so the copy has the type of `this`.
    return new SelectBuilder(
      this.connection,
      changed(this["~state"], change),
      this.#withs,
    ) as this;
  }

  protected scope(): Scope {
    return scopeOf(
      this.connection,
      this["~state"].sources.map(({ source }) => source),
    );
  }

  orderBy(pick: ScopeCallback<unknown>): this {
    return this.sortBy(pick);
  }

  innerJoin(name: string, on: ScopeCallback<unknown>, options?: Options): this {
    return this.#join("inner", name, on, options);
  }

  leftJoin(name: string, on: ScopeCallback<unknown>, options?: Options): this {
    return this.#join("left", name, on, options);
  }

  #join(
    join: "inner" | "left",
    name: string,
    on: ScopeCallback<unknown>,
    options: Options = {},
  ): this {
    const { sources } = this["~state"];

    return this.derive(() => {
      const source = sourceOf(name, options, this.#withs);

      if (sources.some((other) => other.source.alias === source.alias)) {
        invalidRequest(
          `"${source.alias}" is in the query already; give the second one a name with { as: "..." }`,
        );
      }

      const reached = scopeOf(this.connection, [
        ...sources.map((other) => other.source),
        source,
      ]);

      const joined: JoinedSource = {
        source,
        join,
        on: condition(`${join}Join`, on(reached, {})),
      };

      return { sources: [...sources, joined] };
    });
  }

  select(pick: ScopeCallback<unknown>): this {
    return this.derive(() => ({ fields: fieldsOf(pick(this.scope(), {})) }));
  }

  where(pick: ScopeCallback<unknown>): this {
    return this.derive(() => ({
      where: [
        ...this["~state"].where,
        condition("where", pick(this.scope(), {})),
      ],
    }));
  }

  groupBy(pick: ScopeCallback<unknown>): this {
    return this.derive(() => {
      const picked = pick(this.scope(), {});

      const items: readonly unknown[] = Array.isArray(picked)
        ? picked
        : [picked];

      return {
        groupBy: [
          ...this["~state"].groupBy,
          ...items.map((item) => {
            if (!(item instanceof SqlExpression)) {
              invalidRequest("groupBy() needs columns or expressions");
            }

            return item;
          }),
        ],
      };
    });
  }

  having(pick: ScopeCallback<unknown>): this {
    return this.derive(() => ({
      having: [
        ...this["~state"].having,
        condition("having", pick(this.scope(), {})),
      ],
    }));
  }

  distinct(): this {
    return this.derive(() => ({ distinct: true }));
  }
}

/** Two queries joined by `union`, `union all`, `intersect` or `except`. */
class CompoundBuilder extends QueryBuilder<CompoundState> {
  protected derive(change: () => Partial<CompoundState>): this {
    // SAFETY: no class extends CompoundBuilder, so the copy has the type of `this`.
    return new CompoundBuilder(
      this.connection,
      changed(this["~state"], change),
    ) as this;
  }

  /** The columns of the two sides are out of reach; only the output is not. */
  protected scope(): Scope {
    return {};
  }

  orderBy(pick: (output: Outputs) => unknown): this {
    return this.sortBy((_tables, output) => pick(output));
  }
}

function fieldsOf(value: unknown): Fields {
  if (typeof value !== "object" || value === null) {
    invalidRequest("select() needs an object of columns: { id: t.x.id }");
  }

  const fields: Record<string, Expression> = {};

  for (const [name, field] of Object.entries(value)) {
    if (!(field instanceof SqlExpression)) {
      invalidRequest(`"${name}" is not a column or an expression`);
    }

    // Defined, not assigned: `__proto__` must not reach the prototype.
    Object.defineProperty(fields, name, {
      value: field,
      enumerable: true,
      configurable: true,
    });
  }

  return fields;
}

/** The queries named with `$sql.with(name, query)`. */
type Withs = ReadonlyMap<string, QueryState>;

function sourceOf(name: string, options: Options, withs: Withs): Source {
  const { as: alias = name, ...rest } = options;

  if (typeof alias !== "string" || alias === "" || PAST_PROTOCOLS.has(alias)) {
    invalidRequest(`"${String(alias)}" can't name a table of a query`);
  }

  const state = withs.get(name);

  if (!state) {
    return { alias, table: name, options: rest };
  }

  if (Object.keys(rest).length > 0) {
    invalidRequest(
      `"${name}" is a with() query; its filters belong in that query`,
    );
  }

  return { alias, query: { name, state }, options: {} };
}

// ---------------------------------------------------------------------------
// Writes

interface WriteState {
  readonly kind: MutationOp["kind"];
  readonly source: Source;
  readonly rows: readonly unknown[];
  readonly set: unknown;
  readonly where: readonly Expression[];
  readonly allowAll: boolean;
  readonly maxAffected: number | undefined;
  readonly onConflict:
    | {
        readonly columns: readonly string[];
        readonly action: "update" | "ignore";
      }
    | undefined;
  /** Undefined: no rows. `"row"`: every readable column. */
  readonly returning: Fields | "row" | undefined;
  readonly failure?: DbError;
}

class WriteBuilder {
  readonly #connection: Connection;
  readonly #state: WriteState;

  constructor(connection: Connection, state: WriteState) {
    this.#connection = connection;
    this.#state = state;
  }

  #with(change: () => Partial<WriteState>): WriteBuilder {
    const state = this.#state;

    if (state.failure) {
      return this;
    }

    try {
      return new WriteBuilder(this.#connection, { ...state, ...change() });
    } catch (cause) {
      if (cause instanceof DbException) {
        return new WriteBuilder(this.#connection, {
          ...state,
          failure: cause.error,
        });
      }

      throw cause;
    }
  }

  #scope(): Scope {
    return scopeOf(this.#connection, [this.#state.source]);
  }

  values(rows: unknown): WriteBuilder {
    return this.#with(() => ({ rows: Array.isArray(rows) ? rows : [rows] }));
  }

  onConflict(
    columns: readonly string[],
    action: "update" | "ignore" = "update",
  ): WriteBuilder {
    return this.#with(() => {
      if (!Array.isArray(columns) || columns.length === 0) {
        invalidRequest("onConflict() needs the columns of a unique key");
      }

      return { onConflict: { columns, action } };
    });
  }

  set(set: object | ((tables: Scope) => unknown)): WriteBuilder {
    return this.#with(() => ({
      set: typeof set === "function" ? set(this.#scope()) : set,
    }));
  }

  where(pick: ScopeCallback<unknown>): WriteBuilder {
    return this.#with(() => ({
      where: [
        ...this.#state.where,
        condition("where", pick(this.#scope(), {})),
      ],
    }));
  }

  allowAll(): WriteBuilder {
    return this.#with(() => ({ allowAll: true }));
  }

  maxAffected(maxAffected: number): WriteBuilder {
    return this.#with(() => ({ maxAffected }));
  }

  returning(pick?: ScopeCallback<unknown>): WriteBuilder {
    return this.#with(() => ({
      returning: pick ? fieldsOf(pick(this.#scope(), {})) : "row",
    }));
  }

  run(options: RunOptions = {}): AsyncResult<{ count: number }> {
    return this.#run(options).map(({ count }) => ({ count }));
  }

  all(options: RunOptions = {}): AsyncResult<unknown[]> {
    return this.#run(options).map(({ rows }) => rows);
  }

  first(options: RunOptions = {}): AsyncResult<unknown> {
    return this.all(options).map((rows) => rows[0] ?? null);
  }

  toSql(): AsyncResult<SqlQuery> {
    return resultOf(
      this.#connection,
      async () => textOf((await this.#compiled(undefined)).statement),
      () => this.#table(),
    );
  }

  #table(): TableMeta | undefined {
    return this.#connection.runner.runtime.meta.tables[
      this.#state.source.table ?? ""
    ];
  }

  #run(
    options: RunOptions,
  ): AsyncResult<{ readonly rows: unknown[]; readonly count: number }> {
    const connection = this.#connection;

    return resultOf(
      connection,
      async () => {
        const { op, statement } = await this.#compiled(options.signal);

        const { rows, count } = await execute(
          connection,
          statement,
          {
            table: op.table,
            operation: op.kind,
            rows: op.returning ? "json" : "count",
            maxAffected: op.kind === "insert" ? undefined : op.maxAffected,
          },
          options,
        );

        // Picked columns are not rows of the table, so listeners learn the keys
        // from the filter instead.
        await connection.runner.afterMutation(op, {
          rows: this.#state.returning === "row" ? rows : [],
          count,
        });

        return { rows, count };
      },
      () => this.#table(),
    );
  }

  async #compiled(
    signal: AbortSignal | undefined,
  ): Promise<{ readonly op: MutationOp; readonly statement: Statement }> {
    const state = this.#state;
    const { runner } = this.#connection;
    const { builder, meta } = runner.runtime;

    if (state.failure) {
      throw new DbException(state.failure);
    }

    await ensureTables(this.#connection, meta, [state.source]);
    const table = builder.table(state.source.table ?? "");
    const fields = state.returning === "row" ? undefined : state.returning;
    const { where, ...rest } = state.source.options;

    const options = {
      ...rest,
      ...(state.returning === undefined ? {} : { returning: true }),
    };

    const op = await scopeMutation(
      runner,
      this.#operation(table, where),
      options,
      signal,
    );

    const references = new References();

    for (const expression of writtenExpressions(state, op, fields)) {
      references.addExpression(expression);
    }

    await ensureTables(
      this.#connection,
      meta,
      references.found.map(({ source }) => source),
    );

    return {
      op,
      statement: new StatementCompiler(
        meta.tables,
        scopeReferences(runner, references, false, signal),
      ).write(op, state.source, fields),
    };
  }

  #operation(table: TableMeta, where: unknown): MutationOp {
    const state = this.#state;
    const { builder } = this.#connection.runner.runtime;

    const returning =
      state.returning === undefined
        ? undefined
        : selectionOf(
            builder,
            state.source,
            table,
            state.returning === "row" ? undefined : state.returning,
            true,
          );

    if (state.kind === "insert") {
      if (state.rows.length === 0) {
        invalidRequest(`insert on "${table.key}" has no rows`, table.key);
      }

      const rows = state.rows.map((row) => builder.row(table, row, "insert"));
      const { onConflict } = state;

      if (!onConflict) {
        return {
          kind: "insert",
          table,
          rows,
          returning,
          onConflict: undefined,
          defaultToNull: false,
        };
      }

      const columns = onConflict.columns.map((name) =>
        builder.column(table, name),
      );

      return {
        kind: "insert",
        table,
        // Concurrent upserts lock the rows in one order.
        rows: byKey(rows, columns),
        returning,
        onConflict: { columns, action: onConflict.action },
        defaultToNull: false,
      };
    }

    const filter = and(
      builder.where(table, where),
      ...state.where.map((item) => conditionOf(item, state.source, table)),
    );

    if (!state.allowAll && simplify(filter) === true) {
      invalidRequest(
        `${state.kind} on "${table.key}" has no where, so it would change every row it can reach; call allowAll() if that is meant`,
        table.key,
      );
    }

    const rest = {
      where: filter,
      returning,
      ...(state.maxAffected === undefined
        ? {}
        : { maxAffected: state.maxAffected }),
    };

    if (state.kind === "delete") {
      return { kind: "delete", table, ...rest };
    }

    const set = builder.row(table, state.set, "update");

    if (Object.keys(set).length === 0) {
      invalidRequest(`The update on "${table.key}" sets no columns`, table.key);
    }

    return { kind: "update", table, set, ...rest };
  }
}

/** The expressions of a write, whose subqueries read other tables. */
function writtenExpressions(
  state: WriteState,
  op: MutationOp,
  fields: Fields | undefined,
): Expression[] {
  const values =
    op.kind === "insert"
      ? op.rows.flatMap((row) => Object.values(row))
      : op.kind === "update"
        ? Object.values(op.set)
        : [];

  return [
    ...state.where,
    ...Object.values(fields ?? {}),
    ...values.filter((value) => value instanceof SqlExpression),
  ];
}

// ---------------------------------------------------------------------------
// Raw statements

class RawBuilder {
  readonly #connection: Connection;
  readonly #fragment: unknown;
  readonly #unscoped: boolean;

  constructor(connection: Connection, fragment: unknown, unscoped: boolean) {
    this.#connection = connection;
    this.#fragment = fragment;
    this.#unscoped = unscoped;
  }

  all(options: RunOptions = {}): AsyncResult<unknown[]> {
    return resultOf(
      this.#connection,
      async () => {
        const { rows } = await execute(
          this.#connection,
          await this.#compiled(options.signal),
          { table: undefined, operation: "select", rows: "plain" },
          options,
        );

        return rows;
      },
      () => undefined,
    );
  }

  first(options: RunOptions = {}): AsyncResult<unknown> {
    return this.all(options).map((rows) => rows[0] ?? null);
  }

  toSql(): AsyncResult<SqlQuery> {
    return resultOf(
      this.#connection,
      async () => textOf(await this.#compiled(undefined)),
      () => undefined,
    );
  }

  async #compiled(signal: AbortSignal | undefined): Promise<Statement> {
    const { runner } = this.#connection;

    if (!(this.#fragment instanceof SqlExpression)) {
      invalidRequest("raw() needs a sql`...` fragment");
    }

    const scoping = runner.runtime.plugins.filter(
      (plugin) => plugin.transformQuery && plugin.scopes?.length !== 0,
    );

    if (scoping.length > 0 && !this.#unscoped) {
      throw new DbException(
        dbError(
          "invalid_request",
          `raw() bypasses ${scoping.map((plugin) => `"${plugin.name}"`).join(", ")}: the statement names its tables itself. Filter it by hand and pass { unscoped: true }; RLS applies either way`,
        ),
      );
    }

    const references = new References();
    references.addExpression(this.#fragment);

    await ensureTables(
      this.#connection,
      runner.runtime.meta,
      references.found.map(({ source }) => source),
    );

    return new StatementCompiler(
      runner.runtime.meta.tables,
      scopeReferences(runner, references, false, signal),
    ).raw(this.#fragment);
  }
}

/** `db.$sql`, without its types. */
export class SqlBuilderRuntime {
  readonly #connection: Connection;
  readonly #withs: Withs;

  constructor(connection: Connection, withs: Withs = new Map()) {
    this.#connection = connection;
    this.#withs = withs;
  }

  from(name: string, options: Options = {}): SelectBuilder {
    const fallback: SelectState = {
      kind: "select",
      sources: [{ source: { alias: name, table: name, options: {} } }],
      where: [],
      groupBy: [],
      having: [],
      distinct: false,
      orderBy: [],
      limit: undefined,
      offset: undefined,
    };

    return new SelectBuilder(
      this.#connection,
      changed(fallback, () => ({
        sources: [{ source: sourceOf(name, options, this.#withs) }],
      })),
      this.#withs,
    );
  }

  with(name: string, query: unknown): SqlBuilderRuntime {
    const { meta } = this.#connection.runner.runtime;
    const state = stateOf(query, "with");

    if (
      this.#withs.has(name) ||
      Object.hasOwn(meta.tables, name) ||
      Object.hasOwn(meta.tableGetters ?? {}, name)
    ) {
      // Not recorded in a query: `with` returns the builder, which has no result.
      throw new TypeError(
        `better-supabase: with("${name}") uses the name of a table or of another with() query`,
      );
    }

    return new SqlBuilderRuntime(
      this.#connection,
      new Map([...this.#withs, [name, state]]),
    );
  }

  insert(name: string, options?: Options): WriteBuilder {
    return this.#write("insert", name, options);
  }

  update(name: string, options?: Options): WriteBuilder {
    return this.#write("update", name, options);
  }

  delete(name: string, options?: Options): WriteBuilder {
    return this.#write("delete", name, options);
  }

  raw(
    fragment: unknown,
    options: { readonly unscoped?: boolean } = {},
  ): RawBuilder {
    return new RawBuilder(
      this.#connection,
      fragment,
      options.unscoped === true,
    );
  }

  #write(
    kind: MutationOp["kind"],
    name: string,
    options: Options = {},
  ): WriteBuilder {
    return new WriteBuilder(this.#connection, {
      kind,
      source: { alias: name, table: name, options },
      rows: [],
      set: undefined,
      where: [],
      allowAll: false,
      maxAffected: undefined,
      onConflict: undefined,
      returning: undefined,
    });
  }
}
