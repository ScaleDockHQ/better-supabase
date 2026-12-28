import type { SqlQuery } from "../compile/sql.ts";
import type {
  Condition,
  DeleteOp,
  InsertOp,
  Selection,
  UpdateOp,
} from "../ir/types.ts";
import type { Codec, TableMeta } from "../schema/types.ts";
import type {
  CompoundState,
  Fields,
  QueryState,
  SelectState,
  SortTerm,
  Source,
  SqlNode,
} from "./expression.ts";

import { integer, whereClause } from "../compile/shared.ts";
import {
  SqlCompiler,
  columnValue,
  maxAffectedOf,
  mutation,
  quoteIdent,
  tableRef,
  tenantGuard,
} from "../compile/sql.ts";
import { DbException, dbError } from "../core/errors.ts";
import { NUMERIC_TYPES, invalidRequest } from "../ir/build.ts";
import { decodeRows } from "../ir/codec.ts";
import { simplify } from "../ir/simplify.ts";
import { encodeArgument } from "../ir/wire.ts";
import { OutputColumn, SqlExpression } from "./expression.ts";

type Expression = SqlExpression<unknown>;

type Row = Record<string, unknown>;

/**
 * A table reference after the plugins: which relation to read and which rows of
 * it.
 */
export interface ScopedTable {
  readonly table: TableMeta;
  /** Undefined: every row. */
  readonly where: Condition | undefined;
}

/** What each table reference of a statement became; keyed by its source. */
export type Scopes = ReadonlyMap<Source, ScopedTable>;

/** A statement ready to run, and how to read its rows. */
export interface Statement extends SqlQuery {
  readonly decode: (rows: readonly Row[]) => Row[];
}

/** How a value of the result is read back. */
interface ValueType {
  /** Postgres type name; undefined when nothing says. */
  readonly type?: string | undefined;
  readonly codec?: Codec | undefined;
  readonly array?: boolean | undefined;
  readonly json?: boolean | undefined;
  /** JSON numbers past 2^53 lose digits, so these values are checked. */
  readonly whole?: boolean;
}

const INTEGER_TYPES = new Set([
  "int2",
  "int4",
  "int8",
  "smallint",
  "integer",
  "bigint",
]);

// The wire protocol counts bind parameters in 16 bits.
const MAX_PARAMS = 65_535;

// Postgres cuts longer identifiers, so two aliases could become one.
const MAX_IDENTIFIER_BYTES = 63;

/** A condition only the statement compiler can render, as the plugins see it. */
export function opaqueCondition(expression: Expression): Condition {
  return { kind: "column", column: "", op: "is", value: expression };
}

interface Scope {
  readonly aliases: Map<Source, string>;
  readonly outer: Scope | undefined;
}

function checkAlias(name: string): void {
  if (
    name === "" ||
    name === "__proto__" ||
    name.includes("\u0000") ||
    new TextEncoder().encode(name).length > MAX_IDENTIFIER_BYTES
  ) {
    invalidRequest(
      `"${name}" can't name a result column: use 1 to ${String(MAX_IDENTIFIER_BYTES)} bytes`,
    );
  }
}

/** The table columns a read without `select` returns, by app name. */
function readableColumns(table: TableMeta): string[] {
  return Object.entries(table.columns).flatMap(([name, column]) =>
    column.selectable === false ? [] : [name],
  );
}

/**
 * Renders builder state as one parameterized statement. Extends the
 * repositories' compiler, so filters the plugins add compile the same way.
 */
export class StatementCompiler extends SqlCompiler {
  readonly #tables: Readonly<Record<string, TableMeta>>;
  readonly #scopes: Scopes;
  readonly #withs = new Map<
    QueryState,
    { readonly name: string; readonly text: string }
  >();
  #scope: Scope | undefined;

  constructor(tables: Readonly<Record<string, TableMeta>>, scopes: Scopes) {
    super();
    this.#tables = tables;
    this.#scopes = scopes;
  }

  override condition(
    condition: Condition,
    table: TableMeta,
    alias: string,
  ): string {
    return condition.kind === "column" &&
      condition.value instanceof SqlExpression
      ? this.#expression(condition.value)
      : super.condition(condition, table, alias);
  }

  /** A whole query. Rows come back as one json column named `row`. */
  query(state: QueryState): Statement {
    const types = this.#fieldTypes(state);
    const inner = this.#rendered(state, undefined, undefined);
    const row = this.#jsonRow(inner, types);

    return this.#finish(
      this.#withQueries(`select row_to_json(r) as "row" from ${row}`),
      types,
    );
  }

  /** A write. `fields` are the returned columns when the caller picked them. */
  write(
    op: InsertOp | UpdateOp | DeleteOp,
    source: Source,
    fields: Fields | undefined,
  ): Statement {
    const alias = this.alias();
    this.#scope = { aliases: new Map([[source, alias]]), outer: undefined };

    const types =
      fields === undefined ? undefined : this.#typesOf(Object.entries(fields));

    const body = this.#writeBody(op, alias);
    let returning = " returning 1";

    if (op.returning !== undefined) {
      if (fields === undefined || types === undefined) {
        returning = ` returning ${this.rowExpression(op.returning, op.table, alias)} as "row"`;
      } else {
        const columns = Object.entries(fields).map(
          ([name, expression]) =>
            `${this.#expression(expression)}${this.#cast(types.get(name))} as ${quoteIdent(name)}`,
        );

        returning = ` returning (select row_to_json(r) from (select ${columns.join(", ")}) as r) as "row"`;
      }
    }

    const plan = mutation(
      `${body}${returning}`,
      op.returning !== undefined,
      this.params,
      op.kind === "insert" ? undefined : maxAffectedOf(op),
    );

    const text = this.#withQueries((plan.rows ?? plan.count)?.text ?? "");

    if (types !== undefined || op.returning === undefined) {
      return this.#finish(text, types ?? new Map());
    }

    const selection = op.returning;

    return {
      ...this.#finish(text, new Map()),
      decode: (rows) => decodeRows(selection, rows),
    };
  }

  /** A statement the caller wrote. Rows come back as the driver returns them. */
  raw(fragment: Expression): Statement {
    const text = this.#expression(fragment);

    return this.#finish(this.#withQueries(text), new Map());
  }

  // -------------------------------------------------------------------------
  // Statements

  #finish(text: string, types: ReadonlyMap<string, ValueType>): Statement {
    if (this.params.length > MAX_PARAMS) {
      invalidRequest(
        `The statement has ${String(this.params.length)} parameters; Postgres takes at most ${String(MAX_PARAMS)}. Split it.`,
      );
    }

    const selection: Selection = {
      columns: [...types].map(([alias, type]) => ({
        alias,
        column: alias,
        ...(type.codec === undefined ? {} : { codec: type.codec }),
      })),
      includes: [],
    };

    const whole = [...types].flatMap(([name, type]) =>
      type.whole === true && type.codec === undefined ? [name] : [],
    );

    return {
      text,
      params: this.params,
      decode: (rows) => {
        for (const row of rows) {
          for (const name of whole) {
            checkWhole(name, row[name]);
          }
        }

        return decodeRows(selection, rows);
      },
    };
  }

  /** `text` with the `with` queries it uses in front. */
  #withQueries(text: string): string {
    if (this.#withs.size === 0) {
      return text;
    }

    const queries = [...this.#withs.values()]
      .map(({ name, text: query }) => `${name} as (${query})`)
      .join(", ");

    return text.startsWith("with ")
      ? `with ${queries}, ${text.slice("with ".length)}`
      : `with ${queries} ${text}`;
  }

  /** `inner` as the relation `r`, with exact values cast to text first. */
  #jsonRow(inner: string, types: ReadonlyMap<string, ValueType>): string {
    if (![...types.values()].some((type) => type.codec !== undefined)) {
      return `(${inner}) as r`;
    }

    const columns = [...types].map(
      ([name, type]) =>
        `q.${quoteIdent(name)}${this.#cast(type)} as ${quoteIdent(name)}`,
    );

    return `(select ${columns.join(", ")} from (${inner}) as q) as r`;
  }

  #cast(type: ValueType | undefined): string {
    return type?.codec === undefined ? "" : type.array ? "::text[]" : "::text";
  }

  #writeBody(op: InsertOp | UpdateOp | DeleteOp, alias: string): string {
    const from = `${tableRef(op.table)} as ${alias}`;

    switch (op.kind) {
      case "insert": {
        return this.#insertBody(op, from, alias);
      }

      case "update": {
        const set = Object.entries(op.set).map(
          ([column, value]) =>
            `${quoteIdent(column)} = ${this.#written(op.table, column, value)}`,
        );

        return `update ${from} set ${set.join(", ")}${this.#where(op.where, op.table, alias)}`;
      }

      case "delete": {
        return `delete from ${from}${this.#where(op.where, op.table, alias)}`;
      }

      default: {
        const exhaustive: never = op;

        return exhaustive;
      }
    }
  }

  #insertBody(op: InsertOp, from: string, alias: string): string {
    const columns = [...new Set(op.rows.flatMap((row) => Object.keys(row)))];

    if (columns.length === 0) {
      if (op.rows.length > 1) {
        invalidRequest("Cannot insert several rows without columns");
      }

      return `insert into ${from} default values`;
    }

    const values = op.rows.map(
      (row) =>
        `(${columns
          .map((column) =>
            column in row
              ? this.#written(op.table, column, row[column])
              : "default",
          )
          .join(", ")})`,
    );

    const body = `insert into ${from} (${columns.map(quoteIdent).join(", ")}) values ${values.join(", ")}`;

    if (!op.onConflict) {
      return body;
    }

    const target = op.onConflict.columns.map(quoteIdent).join(", ");

    if (op.onConflict.action === "ignore") {
      return `${body} on conflict (${target}) do nothing`;
    }

    const updates = columns.map(
      (column) => `${quoteIdent(column)} = excluded.${quoteIdent(column)}`,
    );

    return `${body} on conflict (${target}) do update set ${updates.join(", ")}${tenantGuard(op, alias)}`;
  }

  #written(table: TableMeta, column: string, value: unknown): string {
    return value instanceof SqlExpression
      ? this.#expression(value)
      : this.param(columnValue(table, column, encodeArgument(value)));
  }

  #where(
    condition: Condition | undefined,
    table: TableMeta,
    alias: string,
  ): string {
    return whereClause([this.#filter(condition, table, alias)]);
  }

  /** The SQL of a filter, or undefined when it lets every row through. */
  #filter(
    condition: Condition | undefined,
    table: TableMeta,
    alias: string,
  ): string | undefined {
    const simple = simplify(condition);

    // A filter that can't match still has to run: `count(*)` returns a row.
    return typeof simple === "boolean"
      ? simple
        ? undefined
        : "false"
      : this.condition(simple, table, alias);
  }

  // -------------------------------------------------------------------------
  // Queries

  /**
   * A query as SQL text. `order` lists the output columns by name, for the
   * right side of a set operation, which Postgres matches by position.
   */
  #rendered(
    state: QueryState,
    outer: Scope | undefined,
    order: readonly string[] | undefined,
  ): string {
    if (state.failure) {
      throw new DbException(state.failure);
    }

    const before = this.#scope;

    try {
      return state.kind === "select"
        ? this.#select(state, outer, order)
        : this.#compound(state, outer, order);
    } finally {
      this.#scope = before;
    }
  }

  #select(
    state: SelectState,
    outer: Scope | undefined,
    order: readonly string[] | undefined,
  ): string {
    const scope: Scope = { aliases: new Map(), outer };
    this.#scope = scope;

    const [root, ...joins] = state.sources;
    const from = this.#from(root.source, scope);
    let text = from.text;

    for (const { source, join, on } of joins) {
      const joined = this.#from(source, scope);

      // The scope of a joined table goes in its ON: in WHERE it would drop the
      // rows a left join keeps.
      const conditions = [
        on ? this.#expression(on) : undefined,
        joined.filter(),
      ];

      text += ` ${join === "left" ? "left join" : "inner join"} ${joined.text} on ${conditions.filter((part) => part !== undefined).join(" and ")}`;
    }

    const filters = [
      // After the joins: a condition of the caller can name any of them.
      from.filter(),
      // The plugins saw the root's own conditions, so they come back in its filter.
      ...(root.source.table === undefined
        ? state.where.map((condition) => this.#expression(condition))
        : []),
    ];

    const fields = this.#fields(state);
    const names = order ?? fields.map(([name]) => name);

    const columns = names.map((name) => {
      const field = fields.find(([candidate]) => candidate === name);

      if (!field) {
        invalidRequest(`Both sides of a set operation need "${name}"`);
      }

      return `${this.#expression(field[1])} as ${quoteIdent(name)}`;
    });

    const group = state.groupBy.map((item) => this.#expression(item));
    const having = state.having.map((item) => this.#expression(item));

    return `select ${state.distinct ? "distinct " : ""}${columns.join(", ")} from ${text}${whereClause(filters)}${group.length > 0 ? ` group by ${group.join(", ")}` : ""}${having.length > 0 ? ` having ${having.join(" and ")}` : ""}${this.#tail(state, names)}`;
  }

  #compound(
    state: CompoundState,
    outer: Scope | undefined,
    order: readonly string[] | undefined,
  ): string {
    const left = this.#fieldTypes(state.left);
    const right = this.#fieldTypes(state.right);
    const names = order ?? [...left.keys()];

    if (
      left.size !== right.size ||
      [...left.keys()].some((name) => !right.has(name))
    ) {
      invalidRequest(
        `Both sides of ${state.operator} need the same columns: ${[...left.keys()].join(", ")} and ${[...right.keys()].join(", ")}`,
      );
    }

    for (const [name, type] of left) {
      if (type.codec !== right.get(name)?.codec) {
        invalidRequest(
          `"${name}" is a different type on each side of ${state.operator}`,
        );
      }
    }

    const sides = [state.left, state.right].map(
      (side) => `(${this.#rendered(side, outer, names)})`,
    );

    this.#scope = { aliases: new Map(), outer };

    return `${sides.join(` ${state.operator} `)}${this.#tail(state, names)}`;
  }

  #tail(state: QueryState, names: readonly string[]): string {
    const order =
      state.orderBy.length > 0
        ? ` order by ${state.orderBy.map((term) => this.#sort(term, names)).join(", ")}`
        : "";

    const limit =
      state.limit === undefined ? "" : ` limit ${integer(state.limit)}`;

    const offset =
      state.offset === undefined ? "" : ` offset ${integer(state.offset)}`;

    return `${order}${limit}${offset}`;
  }

  #sort(term: SortTerm, names: readonly string[]): string {
    const { by, direction, nulls } = term;
    let key: string;

    if (by instanceof OutputColumn) {
      if (!names.includes(by["~output"])) {
        invalidRequest(`orderBy: the query returns no "${by["~output"]}"`);
      }

      key = quoteIdent(by["~output"]);
    } else {
      key = this.#expression(by);
    }

    return `${key} ${direction === "desc" ? "desc" : "asc"}${nulls === "first" ? " nulls first" : nulls === "last" ? " nulls last" : ""}`;
  }

  /** `<relation> as <alias>` and the filter the plugins put on it. */
  #from(
    source: Source,
    scope: Scope,
  ): { readonly text: string; readonly filter: () => string | undefined } {
    if (source.query) {
      const name = this.#with(source.query.state);
      const alias = this.alias();
      scope.aliases.set(source, alias);

      return { text: `${name} as ${alias}`, filter: () => undefined };
    }

    const scoped = this.#scopes.get(source);

    if (!scoped) {
      // Running on would read the table without its plugins.
      invalidRequest(`The table "${source.alias}" was not prepared`);
    }

    const alias = this.alias();
    scope.aliases.set(source, alias);

    return {
      text: `${tableRef(scoped.table)} as ${alias}`,
      filter: () => this.#filter(scoped.where, scoped.table, alias),
    };
  }

  /** The name of a `with` query; the same query is rendered once. */
  #with(state: QueryState): string {
    let entry = this.#withs.get(state);

    if (!entry) {
      // It sees no outer columns: a `with` query is not correlated.
      const text = this.#rendered(state, undefined, undefined);
      entry = { name: `w${String(this.#withs.size)}`, text };
      this.#withs.set(state, entry);
    }

    return entry.name;
  }

  // -------------------------------------------------------------------------
  // Fields and their types

  /** The output columns of a select. */
  #fields(state: SelectState): readonly (readonly [string, Expression])[] {
    const entries: readonly (readonly [string, Expression])[] = state.fields
      ? Object.entries(state.fields)
      : this.#columnNames(state.sources[0].source).map((name) => [
          name,
          new SqlExpression({
            kind: "column",
            source: state.sources[0].source,
            name,
          }),
        ]);

    if (entries.length === 0) {
      invalidRequest("select() needs at least one column");
    }

    return entries;
  }

  #columnNames(source: Source): readonly string[] {
    return source.query
      ? [...this.#fieldTypes(source.query.state).keys()]
      : readableColumns(this.#tableOf(source));
  }

  #tableOf(source: Source): TableMeta {
    const table =
      source.table === undefined ? undefined : this.#tables[source.table];

    if (!table) {
      invalidRequest(`Unknown table "${String(source.table)}"`);
    }

    return table;
  }

  #fieldTypes(state: QueryState): Map<string, ValueType> {
    if (state.failure) {
      throw new DbException(state.failure);
    }

    return state.kind === "compound"
      ? this.#fieldTypes(state.left)
      : this.#typesOf(this.#fields(state));
  }

  #typesOf(
    fields: readonly (readonly [string, Expression])[],
  ): Map<string, ValueType> {
    for (const [name] of fields) {
      checkAlias(name);
    }

    return new Map(fields.map(([name, field]) => [name, this.#typeOf(field)]));
  }

  /** What is known about the value of an expression. */
  #typeOf(expression: Expression): ValueType {
    const node = expression["~node"];

    switch (node.kind) {
      case "column": {
        return this.#columnType(node.source, node.name);
      }

      case "value": {
        return node.like ? this.#typeOf(node.like) : {};
      }

      case "identifier": {
        return {};
      }

      case "query": {
        if (node.form !== "scalar") {
          return { type: "bool" };
        }

        const [first] = this.#fieldTypes(node.query).values();

        return first ?? {};
      }

      case "text": {
        return this.#textType(node);
      }

      default: {
        const exhaustive: never = node;

        return exhaustive;
      }
    }
  }

  #textType(node: Extract<SqlNode, { kind: "text" }>): ValueType {
    const { reads } = node;

    if (!reads) {
      return {};
    }

    switch (reads.as) {
      case "count": {
        return { type: "int8", whole: true };
      }

      case "same": {
        return this.#typeOf(reads.of);
      }

      case "sum": {
        const of = this.#typeOf(reads.of);

        return {
          type: "numeric",
          ...(of.codec === undefined ? {} : { codec: of.codec }),
          whole:
            of.whole === true ||
            (of.type !== undefined && INTEGER_TYPES.has(of.type)),
        };
      }

      case "avg": {
        return { type: "numeric" };
      }

      default: {
        const exhaustive: never = reads;

        return exhaustive;
      }
    }
  }

  #columnType(source: Source, name: string): ValueType {
    if (source.query) {
      const type = this.#fieldTypes(source.query.state).get(name);

      if (!type) {
        invalidRequest(`"${source.alias}" returns no column "${name}"`);
      }

      return type;
    }

    const table = this.#tableOf(source);

    const column = Object.hasOwn(table.columns, name)
      ? table.columns[name]
      : undefined;

    if (!column) {
      invalidRequest(`Unknown column "${name}" on "${table.key}"`, table.key);
    }

    return {
      type: column.type,
      codec: column.codec,
      array: column.array,
      json: column.json,
    };
  }

  // -------------------------------------------------------------------------
  // Expressions

  #expression(expression: Expression): string {
    const node = expression["~node"];

    switch (node.kind) {
      case "column": {
        return this.#column(node.source, node.name);
      }

      case "value": {
        return this.param(this.#encoded(node.value, node.like));
      }

      case "identifier": {
        return quoteIdent(node.name);
      }

      case "query": {
        const text = `(${this.#rendered(node.query, this.#scope, undefined)})`;

        if (node.form === "scalar" && this.#fieldTypes(node.query).size !== 1) {
          invalidRequest("scalar() needs a query that selects one column");
        }

        return node.form === "exists" ? `exists ${text}` : text;
      }

      case "text": {
        return this.#text(node);
      }

      default: {
        const exhaustive: never = node;

        return exhaustive;
      }
    }
  }

  #text(node: Extract<SqlNode, { kind: "text" }>): string {
    const { reads } = node;

    if (reads?.as === "sum" || reads?.as === "avg") {
      const { type, array } = this.#typeOf(reads.of);

      if (type !== undefined && (array || !NUMERIC_TYPES.has(type))) {
        invalidRequest(`${reads.as}() needs a numeric value; this is ${type}`);
      }
    }

    let text = node.parts[0] ?? "";

    for (const [index, item] of node.args.entries()) {
      text += `${this.#expression(item)}${node.parts[index + 1] ?? ""}`;
    }

    return text;
  }

  #column(source: Source, name: string): string {
    // Checks the name before it is quoted, so a typo is an error of this
    // library and not of Postgres.
    this.#columnType(source, name);

    for (let scope = this.#scope; scope; scope = scope.outer) {
      const alias = scope.aliases.get(source);

      if (alias !== undefined) {
        const db = source.query
          ? name
          : (this.#tableOf(source).columns[name]?.db ?? name);

        return this.column(alias, db);
      }
    }

    return invalidRequest(
      `"${source.alias}.${name}" is not in reach here: the column belongs to another query`,
    );
  }

  /** A compared value in the form its column takes. */
  #encoded(value: unknown, like: Expression | undefined): unknown {
    const encoded = encodeArgument(value);

    if (!like) {
      return encoded;
    }

    const { json, array } = this.#typeOf(like);

    return json === true && array !== true ? JSON.stringify(encoded) : encoded;
  }
}

function checkWhole(name: string, value: unknown): void {
  if (typeof value === "number" && !Number.isSafeInteger(value)) {
    throw new DbException(
      dbError(
        "invalid_value",
        `"${name}" is past the integers a number holds exactly; read it as text with sql<string>\`...::text\``,
        { column: name },
      ),
    );
  }
}
