import * as fc from "fast-check";
import { describe, expect, it } from "vitest";

import type { Condition, OrderTerm } from "../../src/ir/types.ts";

import { decodeBoundCursor, encodeBoundCursor } from "../../src/core/cursor.ts";
import { keysetCondition } from "../../src/core/keyset.ts";
import { encodeValue } from "../../src/ir/wire.ts";
import { assertProperty } from "../fixtures/property.ts";

/*
 * A model of what `page()` asks Postgres for: the rows that match
 * `keysetCondition`, sorted by `orderBy`, `size + 1` at a time, each next page
 * starting from the cursor of the last row. The model stands in for Postgres
 * in two places and nowhere else:
 *
 * - `holds` evaluates the condition IR with SQL three-valued logic, so a
 *   comparison with a null is unknown and a row passes only when the whole
 *   condition is true. It covers the operators `keysetCondition` emits.
 * - `compareRows` sorts like `order by` does, with nulls first or last as the
 *   term says (last for `asc`, first for `desc` by default), and text in code
 *   point order, the order of `collate "C"`. The comparisons in `holds` use the
 *   same order, as Postgres uses one collation for both.
 *
 * The cursor goes through `encodeBoundCursor` and `decodeBoundCursor`, as in
 * `page()`. The last term is the unique, non-null primary key `withTieBreaker`
 * adds.
 */

type Value = number | string | null;

type Row = Readonly<Record<string, Value>>;

type Truth = boolean | null;

interface Table {
  readonly orderBy: readonly OrderTerm[];
  /** What the schema says may be null; a superset of the columns that hold one. */
  readonly declaredNullable: ReadonlySet<string>;
  readonly rows: readonly Row[];
}

const utf8 = new TextEncoder();

function compareValues(a: Value, b: Value): number {
  if (typeof a === "number" && typeof b === "number") {
    return a - b;
  }

  // `collate "C"` compares the UTF-8 bytes, which is code point order.
  const left = utf8.encode(String(a));
  const right = utf8.encode(String(b));

  for (let index = 0; index < Math.min(left.length, right.length); index += 1) {
    const difference = (left[index] ?? 0) - (right[index] ?? 0);

    if (difference !== 0) {
      return difference;
    }
  }

  return left.length - right.length;
}

function compareRows(orderBy: readonly OrderTerm[], a: Row, b: Row): number {
  for (const term of orderBy) {
    const x = a[term.column] ?? null;
    const y = b[term.column] ?? null;

    const nullsFirst =
      (term.nulls ?? (term.direction === "desc" ? "first" : "last")) ===
      "first";

    if (x === null || y === null) {
      if (x !== y) {
        return (x === null) === nullsFirst ? -1 : 1;
      }

      continue;
    }

    const order = compareValues(x, y);

    if (order !== 0) {
      return term.direction === "asc" ? order : -order;
    }
  }

  return 0;
}

const andTruth = (items: readonly Truth[]): Truth =>
  items.includes(false) ? false : items.includes(null) ? null : true;

const orTruth = (items: readonly Truth[]): Truth =>
  items.includes(true) ? true : items.includes(null) ? null : false;

function holds(condition: Condition, row: Row): Truth {
  switch (condition.kind) {
    case "and": {
      return andTruth(condition.items.map((item) => holds(item, row)));
    }

    case "or": {
      return orTruth(condition.items.map((item) => holds(item, row)));
    }

    case "not": {
      const inner = holds(condition.item, row);

      return inner === null ? null : !inner;
    }

    case "column": {
      const value = row[condition.column] ?? null;
      const operand = condition.value;

      if (condition.op === "is" && operand === null) {
        return value === null;
      }

      if (
        condition.op === "in" &&
        Array.isArray(operand) &&
        operand.length === 0
      ) {
        return false;
      }

      if (
        value === null ||
        operand === null ||
        (typeof operand !== "string" && typeof operand !== "number")
      ) {
        return null;
      }

      const order = compareValues(value, operand);

      switch (condition.op) {
        case "eq": {
          return order === 0;
        }

        case "gt": {
          return order > 0;
        }

        case "gte": {
          return order >= 0;
        }

        case "lt": {
          return order < 0;
        }

        case "lte": {
          return order <= 0;
        }

        case "is":
        case "in":
        case "neq":
        case "like":
        case "ilike":
        case "match":
        case "imatch":
        case "contains":
        case "containedBy":
        case "overlaps":
        case "fts": {
          throw new Error(`keysetCondition emitted ${condition.op}`);
        }

        default: {
          const never: never = condition.op;

          throw new Error(`Unknown operator ${String(never)}`);
        }
      }
    }

    case "relation": {
      throw new Error("keysetCondition emitted a relation condition");
    }

    default: {
      const never: never = condition;

      throw new Error(`Unknown condition ${String(never)}`);
    }
  }
}

/** The rows of one read: those after the cursor, at most `limit`. */
function read(
  sorted: readonly Row[],
  after: Condition | undefined,
  limit: number,
): Row[] {
  return sorted
    .filter((row) => after === undefined || holds(after, row) === true)
    .slice(0, limit);
}

/** Every page of `table` with `size` rows, concatenated, as `page()` reads them. */
function walk(table: Table, size: number): Row[] {
  const sorted = table.rows.toSorted((a, b) =>
    compareRows(table.orderBy, a, b),
  );

  const visited: Row[] = [];
  let after: Condition | undefined;

  // More pages than rows means the walk repeats a page.
  for (let page = 0; page <= table.rows.length + 1; page += 1) {
    const fetched = read(sorted, after, size + 1);
    const rows = fetched.slice(0, size);
    const last = rows.at(-1);

    visited.push(...rows);

    if (fetched.length <= size || last === undefined) {
      return visited;
    }

    const cursor = encodeBoundCursor(
      table.orderBy.map((term) => encodeValue(last[term.column] ?? null)),
      "sort",
    );

    const decoded = decodeBoundCursor(cursor, "sort");

    if (!("values" in decoded)) {
      throw new Error("page() would refuse its own cursor");
    }

    after = keysetCondition(table.orderBy, decoded.values, (column) =>
      table.declaredNullable.has(column),
    );
  }

  throw new Error("The walk did not end");
}

/** Few distinct values, so sort keys repeat and pages split ties. */
const textValues = fc.constantFrom("", "a", "B", "b", "é", "😀", "a b", "'");
const numberValues = fc.integer({ min: -2, max: 2 });
const direction = fc.constantFrom("asc" as const, "desc" as const);
const nulls = fc.constantFrom(undefined, "first" as const, "last" as const);

const sortColumn = fc.record({
  text: fc.boolean(),
  nullable: fc.boolean(),
  declaredNullable: fc.boolean(),
  direction,
  nulls,
});

const table: fc.Arbitrary<Table> = fc
  .tuple(fc.array(sortColumn, { maxLength: 3 }), direction, fc.nat({ max: 30 }))
  .chain(([columns, idDirection, count]) =>
    fc
      .array(
        fc.tuple(
          ...columns.map((column) => {
            const value: fc.Arbitrary<Value> = column.text
              ? textValues
              : numberValues;

            return column.nullable
              ? fc.option(value, { nil: null, freq: 3 })
              : value;
          }),
        ),
        { minLength: count, maxLength: count },
      )
      .map((cells): Table => {
        const orderBy: OrderTerm[] = columns.map((column, index) => ({
          column: `c${index}`,
          direction: column.direction,
          ...(column.nulls === undefined ? {} : { nulls: column.nulls }),
        }));

        orderBy.push({ column: "id", direction: idDirection });

        return {
          orderBy,
          declaredNullable: new Set(
            columns.flatMap((column, index) =>
              column.nullable || column.declaredNullable ? [`c${index}`] : [],
            ),
          ),
          rows: cells.map((values, id) => ({
            id,
            ...Object.fromEntries(
              values.map((value, index) => [`c${index}`, value]),
            ),
          })),
        };
      }),
  );

/**
 * The same sort read from the other end: each direction and null placement
 * flipped.
 */
function reversed(orderBy: readonly OrderTerm[]): OrderTerm[] {
  return orderBy.map((term) => {
    const nullsFirst =
      (term.nulls ?? (term.direction === "desc" ? "first" : "last")) ===
      "first";

    return {
      column: term.column,
      direction: term.direction === "asc" ? "desc" : "asc",
      nulls: nullsFirst ? "last" : "first",
    };
  });
}

const ids = (rows: readonly Row[]): Value[] =>
  rows.map((row) => row["id"] ?? null);

describe("keyset pagination properties", () => {
  it("visits every row once, in order, for any page size", async () => {
    await assertProperty(
      fc.property(table, fc.integer({ min: 1, max: 12 }), (input, size) => {
        const expected = input.rows.toSorted((a, b) =>
          compareRows(input.orderBy, a, b),
        );

        expect(ids(walk(input, size))).toEqual(ids(expected));
      }),
    );
  });

  it("visits the rows in reverse under the reversed sort", async () => {
    await assertProperty(
      fc.property(table, fc.integer({ min: 1, max: 12 }), (input, size) => {
        const forward = walk(input, size);

        const backward = walk(
          { ...input, orderBy: reversed(input.orderBy) },
          size,
        );

        expect(ids(backward)).toEqual(ids(forward).toReversed());
      }),
    );
  });

  it("starts after the cursor row and skips no later row", async () => {
    await assertProperty(
      fc.property(table, fc.nat(), (input, pick) => {
        const sorted = input.rows.toSorted((a, b) =>
          compareRows(input.orderBy, a, b),
        );

        const at = sorted[pick % Math.max(1, sorted.length)];

        if (at === undefined) {
          return;
        }

        const after = keysetCondition(
          input.orderBy,
          input.orderBy.map((term) => at[term.column] ?? null),
          (column) => input.declaredNullable.has(column),
        );

        expect(ids(sorted.filter((row) => holds(after, row) === true))).toEqual(
          ids(sorted.slice(sorted.indexOf(at) + 1)),
        );
      }),
    );
  });
});
