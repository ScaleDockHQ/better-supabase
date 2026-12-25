import type { StandardSchemaV1 } from "./standard.ts";

import { isRecord } from "./guards.ts";

/**
 * The TypeScript type of one SQL column type, by its leading type name. `Exact`
 * is the type of an `int8` or `numeric`.
 */
type BaseOf<
  T extends string,
  Exact = string,
> = T extends `${infer Head} not null${string}`
  ? BaseOf<Head, Exact>
  : T extends `${infer Head} default${string}`
    ? BaseOf<Head, Exact>
    : T extends `${infer Head}[]`
      ? BaseOf<Head, Exact>[]
      : Lowercase<T> extends
            | "text"
            | "varchar"
            | "citext"
            | "uuid"
            | "date"
            | "timestamptz"
            | "timestamp"
            | "time"
            | "interval"
            | "money"
        ? string
        : Lowercase<T> extends "int8" | "bigint" | "numeric"
          ? Exact
          : Lowercase<T> extends
                | "int2"
                | "int4"
                | "integer"
                | "smallint"
                | "float4"
                | "float8"
                | "real"
                | "double precision"
            ? number
            : Lowercase<T> extends "boolean" | "bool"
              ? boolean
              : unknown;

type Required_<T extends string> =
  Lowercase<T> extends `${string}not null${string}` ? true : false;

type Defaulted<T extends string> =
  Lowercase<T> extends `${string} default${string}` ? true : false;

/** A key the caller must send: `not null` and no database default. */
type NeededOnInput<T extends string> =
  Required_<T> extends true
    ? Defaulted<T> extends true
      ? false
      : true
    : false;

/**
 * What `columnsSchema` accepts: a column with `not null` and no `default` is a
 * required key. Any other column is optional, because the database fills a
 * default and a nullable column may be `null`. An `int8` or `numeric` is text
 * or a number.
 */
export type ColumnsInput<C extends Readonly<Record<string, string>>> = {
  readonly [
    K in keyof C as NeededOnInput<C[K]> extends true ? K : never
  ]: BaseOf<C[K], string | number>;
} & {
  readonly [
    K in keyof C as NeededOnInput<C[K]> extends true ? never : K
  ]?: BaseOf<C[K], string | number> | null;
};

/**
 * What `columnsSchema` returns: a column with `not null` is a required key
 * (also when it has a default), any other column is optional and may be
 * `null`.
 */
export type ColumnsOutput<C extends Readonly<Record<string, string>>> = {
  readonly [K in keyof C as Required_<C[K]> extends true ? K : never]: BaseOf<
    C[K]
  >;
} & {
  readonly [K in keyof C as Required_<C[K]> extends true ? never : K]?: BaseOf<
    C[K]
  > | null;
};

type Check = (value: unknown) => boolean;

const TEXTUAL = new Set([
  "text",
  "varchar",
  "char",
  "citext",
  "uuid",
  "date",
  "timestamptz",
  "timestamp",
  "time",
  "timetz",
  "interval",
  "int8",
  "bigint",
  "numeric",
  "decimal",
  "money",
]);

const NUMERIC = new Set([
  "int2",
  "int4",
  "integer",
  "smallint",
  "float4",
  "float8",
  "real",
  "double precision",
]);

const INT8 = new Set(["int8", "bigint"]);
const DECIMAL = new Set(["numeric", "decimal"]);

const isString: Check = (value) => typeof value === "string";

const isNumber: Check = (value) =>
  typeof value === "number" && Number.isFinite(value);

const isBoolean: Check = (value) => typeof value === "boolean";
const anything: Check = () => true;

/** The type name before `not null`, `default` or a size such as `(10, 2)`. */
function typeName(sql: string): string {
  const lower = sql.toLowerCase().trim();

  return lower
    .replace(/\s+(not null|null|default|check|references|generated)\b.*$/u, "")
    .replaceAll(/\(.*?\)/gu, "")
    .replaceAll("[]", "")
    .trim();
}

/**
 * The check for a column's SQL type. `int8` and `numeric` are strings, as every
 * amount is (ADR 0037); an array is checked element by element.
 */
function checkOf(sql: string): Check {
  const name = typeName(sql);

  const base = TEXTUAL.has(name)
    ? isString
    : NUMERIC.has(name)
      ? isNumber
      : name === "boolean" || name === "bool"
        ? isBoolean
        : anything;

  return /\[\]/u.test(sql)
    ? (value) => Array.isArray(value) && value.every((item) => base(item))
    : base;
}

/**
 * Reads an `int8` or `numeric` sent as a number as text. A number past 2^53 may
 * already be rounded, so it stays a number, which the check refuses.
 */
function exactTextOf(sql: string): (value: unknown) => unknown {
  const name = typeName(sql);

  const safe: Check | undefined = INT8.has(name)
    ? Number.isSafeInteger
    : DECIMAL.has(name)
      ? (value) => isNumber(value) && Math.abs(Number(value)) < 2 ** 53
      : undefined;

  if (safe === undefined) {
    return (value) => value;
  }

  const text = (value: unknown): unknown =>
    safe(value) ? String(value) : value;

  return (value) => (Array.isArray(value) ? value.map(text) : text(value));
}

interface Column {
  readonly check: Check;
  readonly read: (value: unknown) => unknown;
  /** `not null`: `null` is refused. */
  readonly notNull: boolean;
  /** `not null` without a default: the key must be sent. */
  readonly required: boolean;
  readonly type: string;
}

/**
 * A Standard Schema for the extra columns of a block table (the columns your
 * schema files add), with no schema library. `gen` writes it into
 * `blocks.generated.ts`, so a block's `fields` type and check the columns the
 * config adds. Text and dates are strings, `int2`, `int4` and the floats are
 * numbers. An `int8` or `numeric` takes text or a number up to 2^53 and comes
 * out as text, because larger numbers lose digits. A column with `not null` is
 * a required key and the others may be missing or `null`. Keys the config
 * doesn't list pass through.
 */
export function columnsSchema<const C extends Readonly<Record<string, string>>>(
  columns: C,
): StandardSchemaV1<ColumnsInput<C>, ColumnsOutput<C>> {
  const specs = Object.entries(columns).map(
    ([key, type]): readonly [string, Column] => {
      const notNull = /\bnot\s+null\b/iu.test(type);

      return [
        key,
        {
          check: checkOf(type),
          read: exactTextOf(type),
          notNull,
          required: notNull && !/\bdefault\b/iu.test(type),
          type,
        },
      ];
    },
  );

  return {
    "~standard": {
      version: 1,
      vendor: "better-supabase",
      validate: (value) => {
        if (!isRecord(value)) {
          return { issues: [{ message: "Expected an object" }] };
        }

        const issues: StandardSchemaV1.Issue[] = [];
        const row: Record<string, unknown> = { ...value };

        for (const [key, column] of specs) {
          const present = value[key];

          if (present === undefined || present === null) {
            if (present === undefined && column.required) {
              issues.push({ message: `${key} is required`, path: [key] });
            } else if (present === null && column.notNull) {
              issues.push({ message: `${key} can't be null`, path: [key] });
            }

            continue;
          }

          row[key] = column.read(present);

          if (!column.check(row[key])) {
            issues.push({
              message: `${key} doesn't match its column type ${column.type}`,
              path: [key],
            });
          }
        }

        // SAFETY: with no issues, the keys `ColumnsOutput` types passed their checks.
        return issues.length > 0
          ? { issues }
          : { value: row as ColumnsOutput<C> };
      },
    },
  };
}
