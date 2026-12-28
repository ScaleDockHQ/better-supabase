import type { DbError } from "../core/errors.ts";
import type { ColumnOp } from "../ir/types.ts";

import { invalidRequest } from "../ir/build.ts";

/** Part of a statement a builder describes; the compiler renders it. */
export type SqlNode =
  | {
      readonly kind: "column";
      readonly source: Source;
      /** App column name, or the field name of a `with` query. */
      readonly name: string;
    }
  | {
      /** A value, sent as a parameter in the form `like`'s column expects. */
      readonly kind: "value";
      readonly value: unknown;
      readonly like: SqlExpression<unknown> | undefined;
    }
  | {
      /**
       * `parts[0] args[0] parts[1] args[1] ...`. The parts are library or
       * tagged-template text.
       */
      readonly kind: "text";
      readonly parts: readonly string[];
      readonly args: readonly SqlExpression<unknown>[];
      readonly reads?: Reads;
      readonly aggregate?: true;
      /** The same condition on one column, for the plugins and the guards. */
      readonly test?: ColumnTest;
      /** Set on `and(...)`: the conditions it joins. */
      readonly all?: readonly SqlExpression<unknown>[];
    }
  | { readonly kind: "identifier"; readonly name: string }
  | {
      readonly kind: "query";
      readonly form: "scalar" | "exists" | "list";
      readonly query: QueryState;
    };

/** How the result of a `text` node is read back. */
export type Reads =
  /** A whole number that must be exact. */
  | { readonly as: "count" }
  /** The type and codec of `of`. */
  | { readonly as: "same"; readonly of: SqlExpression<unknown> }
  | { readonly as: "sum" | "avg"; readonly of: SqlExpression<unknown> };

export interface ColumnTest {
  readonly column: SqlExpression<unknown>;
  readonly op: ColumnOp;
  readonly value: unknown;
}

/**
 * A table or a `with` query in `from` or a join. Identity matters: a column
 * points at its source.
 */
export interface Source {
  readonly alias: string;
  readonly table?: string;
  readonly query?: { readonly name: string; readonly state: QueryState };
  /** The repository options of this table: `where` and the plugins' own. */
  readonly options: Readonly<Record<string, unknown>>;
}

export interface JoinedSource {
  readonly source: Source;
  readonly join?: "inner" | "left";
  readonly on?: SqlExpression<unknown>;
}

export interface SortTerm {
  readonly by: SqlExpression<unknown> | OutputColumn<unknown>;
  readonly direction: "asc" | "desc";
  readonly nulls?: "first" | "last";
}

export type SetOperator = "union" | "union all" | "intersect" | "except";

interface QueryTail {
  readonly orderBy: readonly SortTerm[];
  readonly limit: number | undefined;
  readonly offset: number | undefined;
  /** The first mistake made while building; running the query returns it. */
  readonly failure?: DbError;
}

export type Fields = Readonly<Record<string, SqlExpression<unknown>>>;

export interface SelectState extends QueryTail {
  readonly kind: "select";
  readonly sources: readonly [JoinedSource, ...JoinedSource[]];
  /** Absent: every readable column of the first source. */
  readonly fields?: Fields;
  readonly where: readonly SqlExpression<unknown>[];
  readonly groupBy: readonly SqlExpression<unknown>[];
  readonly having: readonly SqlExpression<unknown>[];
  readonly distinct: boolean;
}

export interface CompoundState extends QueryTail {
  readonly kind: "compound";
  readonly operator: SetOperator;
  readonly left: QueryState;
  readonly right: QueryState;
}

export type QueryState = SelectState | CompoundState;

/**
 * A typed piece of SQL: a column, a condition, an aggregate or a `sql`
 * fragment. `T` is the JavaScript type of its value.
 */
export class SqlExpression<T> {
  /** Phantom. Never present at runtime. */
  declare readonly "~type"?: T;
  readonly "~node": SqlNode;

  constructor(node: SqlNode) {
    this["~node"] = node;
  }
}

/** A column of the result, for `orderBy`. */
export class OutputColumn<T> {
  /** Phantom. Never present at runtime. */
  declare readonly "~type"?: T;
  readonly "~output": string;

  constructor(name: string) {
    this["~output"] = name;
  }
}

/** A query another query can use: in `exists`, `isIn`, `scalar` and `with`. */
export interface Subquery<R> {
  /** Phantom. Never present at runtime. */
  readonly "~row"?: R;
  readonly "~state": QueryState;
}

/**
 * What the builders extend. A query is recognized by its class, never by its
 * keys: a request body with a `~state` key must not pass for one.
 */
export abstract class SubqueryBase implements Subquery<unknown> {
  abstract readonly "~state": QueryState;
}

/** A condition. SQL's third value, unknown, reads as `null`. */
export type SqlCondition = SqlExpression<boolean | null>;

/** What a comparison takes on its right: a value or another expression. */
export type Operand<T> =
  | NonNullable<T>
  | SqlExpression<NonNullable<T> | null>
  | SqlExpression<NonNullable<T>>;

type TextNode = Extract<SqlNode, { kind: "text" }>;

function text<T>(
  parts: readonly string[],
  args: readonly SqlExpression<unknown>[],
  more: Partial<Pick<TextNode, "reads" | "aggregate" | "test" | "all">> = {},
): SqlExpression<T> {
  for (const item of args) {
    if (!(item instanceof SqlExpression)) {
      invalidRequest(
        "Expected a column or an expression, such as t.customers.id",
      );
    }
  }

  return new SqlExpression({ kind: "text", parts, args, ...more });
}

/** `value` as an expression; `like` is the expression it is compared with. */
function operand(
  value: unknown,
  like: SqlExpression<unknown>,
  name: string,
): SqlExpression<unknown> {
  if (value instanceof SqlExpression) {
    return value;
  }

  if (value === undefined || value === null) {
    invalidRequest(
      `${name}() got ${String(value)}; leave the condition out, or use isNull() and isNotNull()`,
    );
  }

  return new SqlExpression({ kind: "value", value, like });
}

function compare(
  name: string,
  operator: string,
  op: ColumnOp,
  left: SqlExpression<unknown>,
  right: unknown,
): SqlCondition {
  return text(["(", ` ${operator} `, ")"], [left, operand(right, left, name)], {
    ...(right instanceof SqlExpression
      ? {}
      : { test: { column: left, op, value: right } }),
  });
}

/** `left = right`. */
export function eq<T>(
  left: SqlExpression<T>,
  right: NoInfer<Operand<T>>,
): SqlCondition {
  return compare("eq", "=", "eq", left, right);
}

/** `left <> right`. A `null` on either side matches nothing. */
export function neq<T>(
  left: SqlExpression<T>,
  right: NoInfer<Operand<T>>,
): SqlCondition {
  return compare("neq", "<>", "neq", left, right);
}

/** `left > right`. */
export function gt<T>(
  left: SqlExpression<T>,
  right: NoInfer<Operand<T>>,
): SqlCondition {
  return compare("gt", ">", "gt", left, right);
}

/** `left >= right`. */
export function gte<T>(
  left: SqlExpression<T>,
  right: NoInfer<Operand<T>>,
): SqlCondition {
  return compare("gte", ">=", "gte", left, right);
}

/** `left < right`. */
export function lt<T>(
  left: SqlExpression<T>,
  right: NoInfer<Operand<T>>,
): SqlCondition {
  return compare("lt", "<", "lt", left, right);
}

/** `left <= right`. */
export function lte<T>(
  left: SqlExpression<T>,
  right: NoInfer<Operand<T>>,
): SqlCondition {
  return compare("lte", "<=", "lte", left, right);
}

/** SQL `LIKE`. `%` and `_` in the pattern are wildcards. */
export function like(
  left: SqlExpression<string | null>,
  pattern: string,
): SqlCondition {
  return compare("like", "like", "like", left, pattern);
}

/** Case-insensitive `LIKE`. `%` and `_` in the pattern are wildcards. */
export function ilike(
  left: SqlExpression<string | null>,
  pattern: string,
): SqlCondition {
  return compare("ilike", "ilike", "ilike", left, pattern);
}

/** The query as an expression. */
function queried<T>(
  query: Subquery<unknown>,
  form: "scalar" | "exists" | "list",
): SqlExpression<T> {
  if (!(query instanceof SubqueryBase)) {
    invalidRequest("Expected a query built with $sql.from()");
  }

  return new SqlExpression({ kind: "query", form, query: query["~state"] });
}

function membership(
  name: string,
  parts: readonly [string, string, string],
  left: SqlExpression<unknown>,
  values: unknown,
  negated: boolean,
): SqlCondition {
  if (values instanceof SubqueryBase) {
    const body = text<boolean | null>(
      ["(", " in ", ")"],
      [left, queried(values, "list")],
    );

    return negated ? text(["(not ", ")"], [body]) : body;
  }

  if (!Array.isArray(values)) {
    invalidRequest(`${name}() needs an array or a query`);
  }

  if (values.some((value) => value === null || value === undefined)) {
    invalidRequest(
      `${name}() got a list with null or undefined, which matches nothing in SQL; use isNull()`,
    );
  }

  return text(
    parts,
    [left, new SqlExpression({ kind: "value", value: values, like: left })],
    negated ? {} : { test: { column: left, op: "in", value: values } },
  );
}

/** The value is one of `values`, or of the one column a query selects. */
export function isIn<T>(
  left: SqlExpression<T>,
  values: NoInfer<
    | readonly NonNullable<T>[]
    | Subquery<Readonly<Record<string, NonNullable<T> | null>>>
  >,
): SqlCondition {
  return membership("isIn", ["(", " = any(", "))"], left, values, false);
}

/**
 * The value is none of `values`. A query must select a column that is never
 * `null`: one `null` in it makes SQL's `not in` match nothing.
 */
export function isNotIn<T>(
  left: SqlExpression<T>,
  values: NoInfer<
    | readonly NonNullable<T>[]
    | Subquery<Readonly<Record<string, NonNullable<T>>>>
  >,
): SqlCondition {
  return membership("isNotIn", ["(", " <> all(", "))"], left, values, true);
}

/** `value is null`. */
export function isNull(value: SqlExpression<unknown>): SqlExpression<boolean> {
  return text(["(", " is null)"], [value], {
    test: { column: value, op: "is", value: null },
  });
}

/** `value is not null`. */
export function isNotNull(
  value: SqlExpression<unknown>,
): SqlExpression<boolean> {
  return text(["(", " is not null)"], [value]);
}

function joined(
  name: string,
  separator: string,
  conditions: readonly SqlCondition[],
): SqlCondition {
  if (conditions.length === 0) {
    invalidRequest(`${name}() needs at least one condition`);
  }

  for (const condition of conditions) {
    if (!(condition instanceof SqlExpression)) {
      invalidRequest(
        `${name}() got ${typeof condition}; pass conditions, and leave out the ones that don't apply`,
      );
    }
  }

  return text(
    ["(", ...conditions.slice(1).map(() => separator), ")"],
    conditions,
    name === "and" ? { all: conditions } : {},
  );
}

/** Every condition holds. */
export function and(...conditions: readonly SqlCondition[]): SqlCondition {
  return joined("and", " and ", conditions);
}

/** At least one condition holds. */
export function or(...conditions: readonly SqlCondition[]): SqlCondition {
  return joined("or", " or ", conditions);
}

/** The condition doesn't hold. */
export function not(condition: SqlCondition): SqlCondition {
  return text(["(not ", ")"], [condition]);
}

/** The query returns at least one row. */
export function exists(query: Subquery<unknown>): SqlExpression<boolean> {
  return queried(query, "exists");
}

/** The query returns no row. */
export function notExists(query: Subquery<unknown>): SqlExpression<boolean> {
  return text(["(not ", ")"], [exists(query)]);
}

/**
 * The value of a query that selects one column and at most one row; `null`
 * without a row. Postgres fails the statement when it returns more rows.
 */
export function scalar<V>(
  query: Subquery<Readonly<Record<string, V>>>,
): SqlExpression<V | null> {
  return queried(query, "scalar");
}

/** The number of rows, or of the rows where `value` is not `null`. */
export function count(value?: SqlExpression<unknown>): SqlExpression<number> {
  return value === undefined
    ? text(["count(*)"], [], { aggregate: true, reads: { as: "count" } })
    : text(["count(", ")"], [value], {
        aggregate: true,
        reads: { as: "count" },
      });
}

/** The number of different values that are not `null`. */
export function countDistinct(
  value: SqlExpression<unknown>,
): SqlExpression<number> {
  return text(["count(distinct ", ")"], [value], {
    aggregate: true,
    reads: { as: "count" },
  });
}

/** The type of `sum`: exact `bigint` and `string` (numeric) columns stay exact. */
export type SumOf<T> = [NonNullable<T>] extends [bigint]
  ? bigint | null
  : [NonNullable<T>] extends [string]
    ? string | null
    : number | null;

type Numeric = number | bigint | string | null;

/** The sum of the values; `null` without rows. */
export function sum<T extends Numeric>(
  value: SqlExpression<T>,
): SqlExpression<SumOf<T>> {
  return text(["sum(", ")"], [value], {
    aggregate: true,
    reads: { as: "sum", of: value },
  });
}

/** The average as a number, like `aggregate()`; `null` without rows. */
export function avg(
  value: SqlExpression<Numeric>,
): SqlExpression<number | null> {
  return text(["avg(", ")"], [value], {
    aggregate: true,
    reads: { as: "avg", of: value },
  });
}

/** The lowest value; `null` without rows. */
export function min<T>(
  value: SqlExpression<T>,
): SqlExpression<NonNullable<T> | null> {
  return text(["min(", ")"], [value], {
    aggregate: true,
    reads: { as: "same", of: value },
  });
}

/** The highest value; `null` without rows. */
export function max<T>(
  value: SqlExpression<T>,
): SqlExpression<NonNullable<T> | null> {
  return text(["max(", ")"], [value], {
    aggregate: true,
    reads: { as: "same", of: value },
  });
}

/** `value`, or `fallback` where it is `null`. */
export function coalesce<T>(
  value: SqlExpression<T>,
  fallback: NoInfer<NonNullable<T> | SqlExpression<NonNullable<T>>>,
): SqlExpression<NonNullable<T>> {
  return text(
    ["coalesce(", ", ", ")"],
    [value, operand(fallback, value, "coalesce")],
    { reads: { as: "same", of: value } },
  );
}

export interface SortOptions {
  readonly nulls?: "first" | "last";
}

/** Sorts ascending. Postgres puts `null` last unless `nulls` says otherwise. */
export function asc(
  by: SqlExpression<unknown> | OutputColumn<unknown>,
  options: SortOptions = {},
): SortTerm {
  return { by, direction: "asc", ...options };
}

/** Sorts descending. Postgres puts `null` first unless `nulls` says otherwise. */
export function desc(
  by: SqlExpression<unknown> | OutputColumn<unknown>,
  options: SortOptions = {},
): SortTerm {
  return { by, direction: "desc", ...options };
}

const PLACEHOLDER = /\$\d/;

/**
 * SQL text for what the builder lacks. Every interpolated value becomes a
 * parameter, and an expression (a column, another fragment) is rendered in
 * place, so no value ever reaches the SQL text:
 *
 * ```ts
 * sql<number>`${t.items.price} * ${quantity}::int`;
 * ```
 *
 * `T` is what the database returns as JSON; nothing checks it.
 */
export function sql<T = unknown>(
  strings: TemplateStringsArray,
  ...values: readonly unknown[]
): SqlExpression<T> {
  // A plain call, `sql(input)`, would put its argument in the statement.
  if (!Array.isArray(strings) || !Array.isArray(strings.raw)) {
    invalidRequest("sql is a template tag: write sql`...`, not sql(...)");
  }

  if (strings.some((part) => PLACEHOLDER.test(part))) {
    invalidRequest(
      "sql`...` numbers its parameters itself: interpolate the value instead of writing $1",
    );
  }

  return text(
    [...strings],
    values.map((value) => {
      if (value instanceof SqlExpression) {
        return value;
      }

      if (value instanceof SubqueryBase) {
        return queried(value, "list");
      }

      if (value === undefined) {
        invalidRequest("sql`...` got undefined; pass null for a null value");
      }

      return new SqlExpression({ kind: "value", value, like: undefined });
    }),
  );
}

/**
 * A quoted database identifier for `sql` fragments, such as a column the
 * generated schema lacks. The name is always quoted, so it can't end the
 * identifier; it still names whatever the caller passes, so check it against a
 * list before it comes from a request.
 */
export function identifier(name: string): SqlExpression<never> {
  if (typeof name !== "string" || name === "" || name.includes("\u0000")) {
    invalidRequest("identifier() needs a name");
  }

  return new SqlExpression({ kind: "identifier", name });
}
