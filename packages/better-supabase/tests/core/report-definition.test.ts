import { describe, expect, it } from "vitest";

import {
  REPORT_MAX_FILTER_DEPTH,
  REPORT_MAX_FILTER_NODES,
  REPORT_MAX_LIMIT,
  REPORT_MAX_MEASURES,
  checkReportDefinition,
  checkReportEntity,
  columnOf,
  defineReportEntity,
  groupingKey,
  isDateType,
  measureKey,
  pivotCells,
  reportEntitiesOf,
} from "../../src/core/report-definition.ts";

const invoices = defineReportEntity({
  key: "invoice",
  table: "public.invoices",
  label: "Invoices",
  permission: "invoices.read",
  tz: "Europe/Amsterdam",
  columns: {
    status: "text",
    customer: { type: "text" },
    amount: "number",
    paid: "boolean",
    issued_on: "date",
    created_at: "timestamp",
  },
  where: { status: "paid", paid: true, amount: 1, customer: null },
  includeDeleted: true,
});

const entities = [invoices];

const issuesOf = (value: unknown): string[] => {
  const result = checkReportDefinition(value, entities);

  return result.ok ? [] : result.issues.map((i) => `${i.path}: ${i.message}`);
};

describe("defineReportEntity", () => {
  it("keeps a valid entity", () => {
    expect(invoices.key).toBe("invoice");
    expect(checkReportEntity(invoices)).toBe(invoices);
    expect(columnOf("text")).toEqual({ type: "text" });
    expect(columnOf({ type: "number" })).toEqual({ type: "number" });
    expect(isDateType("date")).toBe(true);
    expect(isDateType("timestamp")).toBe(true);
    expect(isDateType("text")).toBe(false);
  });

  it.each([
    [null, "must be an object"],
    [{ key: "Bad", table: "t", columns: { a: "text" } }, "key must be"],
    [{ key: "a", table: "a b", columns: { a: "text" } }, "table must be"],
    [{ key: "a", table: "t", columns: {} }, "at least one column"],
    [{ key: "a", table: "t", columns: { "A-b": "text" } }, "column name"],
    [{ key: "a", table: "t", columns: { a: "money" } }, "must be one of"],
    [
      { key: "a", table: "t", columns: { a: "text" }, where: 1 },
      "where must be an object",
    ],
    [
      { key: "a", table: "t", columns: { a: "text" }, where: { a: {} } },
      "where.a must be",
    ],
    [
      { key: "a", table: "t", columns: { a: "text" }, permission: 5 },
      "permission must be",
    ],
    [
      { key: "a", table: "t", columns: { a: "text" }, tenant: "A b" },
      "column name",
    ],
    [
      { key: "a", table: "t", columns: { a: "text" }, tz: "" },
      "IANA time zone",
    ],
    [
      { key: "a", table: "t", columns: { a: "text" }, tz: "Mars/Base" },
      "is not an IANA time zone",
    ],
    [
      { key: "a", table: "t", columns: { a: "text" }, includeDeleted: "y" },
      "includeDeleted",
    ],
    [{ key: "a", table: "t", columns: { a: "text" }, label: 1 }, "label"],
  ])("refuses %j", (value, message) => {
    expect(() => checkReportEntity(value)).toThrow(message);
  });

  it("reads entity lists and objects", () => {
    expect(reportEntitiesOf(undefined)).toEqual([]);
    expect(reportEntitiesOf([invoices])).toEqual([invoices]);

    const { key: _key, ...rest } = invoices;

    expect(reportEntitiesOf({ invoice: rest })[0]?.key).toBe("invoice");
    expect(() => reportEntitiesOf("x")).toThrow("must be a list");
    expect(() => reportEntitiesOf([invoices, invoices])).toThrow(
      "defined twice",
    );
    expect(() => reportEntitiesOf({ a: 1 })).toThrow("must be an object");
  });
});

describe("checkReportDefinition", () => {
  it("normalizes a good definition", () => {
    const result = checkReportDefinition(
      {
        entity: "invoice",
        rows: [{ field: "issued_on", bucket: "month", label: "Month" }],
        columns: [{ field: "status" }],
        measures: [
          { agg: "count" },
          { agg: "sum", field: "amount", key: "total", label: "Total" },
          { agg: "count", field: "status" },
        ],
        filter: {
          type: "group",
          combinator: "or",
          rules: [
            {
              type: "rule",
              path: ["status"],
              operator: "is_any_of",
              value: ["paid", "open"],
            },
            {
              type: "rule",
              path: ["amount"],
              operator: "between",
              value: [1, "5"],
              negated: true,
            },
            { type: "rule", path: ["customer"], operator: "empty" },
            { type: "rule", path: ["paid"], operator: "is", value: true },
            {
              type: "rule",
              path: ["issued_on"],
              operator: "is_on_or_after",
              value: "today-3d",
            },
          ],
        },
        sort: [{ by: "total", dir: "desc" }, { by: "status" }],
        limit: 50,
      },
      entities,
    );

    expect(result.ok).toBe(true);

    const definition = result.ok ? result.definition : undefined;

    expect(definition?.rows).toEqual([
      { field: "issued_on", bucket: "month", label: "Month" },
    ]);
    expect(definition?.limit).toBe(50);
    expect(definition?.measures.map(measureKey)).toEqual([
      "count",
      "total",
      "status_count",
    ]);
    expect(groupingKey({ field: "a", bucket: "day" })).toBe("a_day");
  });

  it("reports every problem with its path", () => {
    expect(issuesOf("x")).toEqual([": must be an object"]);
    expect(issuesOf({ entity: "nope" })).toEqual([
      'entity: "nope" is not a report entity',
    ]);
    expect(issuesOf({})).toEqual(["entity: needs the key of a report entity"]);
    expect(issuesOf({ entity: "invoice" })).toEqual([
      "measures: needs at least one measure",
    ]);

    expect(
      issuesOf({
        entity: "invoice",
        rows: "x",
        columns: [
          1,
          { field: "nope" },
          { field: "status", bucket: "week" },
          { field: "amount", bucket: "week" },
          { field: "issued_on", bucket: "decade" },
        ],
        measures: [
          1,
          { agg: "median", field: "amount" },
          { agg: "count", field: "nope" },
          { agg: "sum" },
          { agg: "sum", field: "status" },
        ],
        sort: [{ by: "ghost" }, { by: "count", dir: "up" }],
        limit: REPORT_MAX_LIMIT + 1,
      }),
    ).toEqual([
      "rows: must be a list of groupings",
      "columns[0]: needs a field",
      'columns[1].field: "nope" is not a column of invoice',
      "columns[2].bucket: only a date or timestamp column has buckets",
      "columns[3].bucket: only a date or timestamp column has buckets",
      "columns[4].bucket: must be one of day, week, month, quarter, year",
      "measures[0]: must be an object",
      "measures[1].agg: must be one of count, count_distinct, sum, avg, min, max",
      'measures[2].field: "nope" is not a column of invoice',
      "measures[3].field: sum needs a column of invoice",
      "measures[4].agg: sum does not apply to a text column",
      "sort[0].by: must be the key of a grouping or a measure",
      "sort[1].by: must be the key of a grouping or a measure",
      `limit: must be a whole number from 1 to ${String(REPORT_MAX_LIMIT)}`,
    ]);
  });

  it("checks the sort", () => {
    const sort = (value: unknown): string[] =>
      issuesOf({
        entity: "invoice",
        measures: [{ agg: "count" }],
        sort: value,
      });

    expect(sort("x")).toEqual(["sort: must be a list"]);
    expect(sort([{ by: "count", dir: "up" }])).toEqual([
      "sort[0].dir: must be asc or desc",
    ]);
    expect(sort([{ by: "count", dir: "asc" }])).toEqual([]);
  });

  it("limits groupings, measures and keys", () => {
    expect(
      issuesOf({
        entity: "invoice",
        rows: [{ field: "status" }, { field: "customer" }, { field: "paid" }],
        columns: [{ field: "issued_on" }, { field: "created_at" }],
        measures: [{ agg: "count" }],
      }),
    ).toContain("rows: rows and columns together have at most 4 groupings");

    expect(
      issuesOf({
        entity: "invoice",
        measures: Array.from({ length: REPORT_MAX_MEASURES + 1 }, (_, i) => ({
          agg: "count",
          key: `m${String(i)}`,
        })),
      }),
    ).toContain("measures: has at most 8 measures");

    expect(
      issuesOf({
        entity: "invoice",
        rows: [{ field: "status" }],
        measures: [{ agg: "count", key: "status" }],
      }),
    ).toContain("measures: two groupings or measures share a key");

    expect(
      issuesOf({
        entity: "invoice",
        measures: [{ agg: "count", key: "Not Plain" }],
      }),
    ).toContain('measures: the key "Not Plain" is not a plain name');
  });

  it("checks filters", () => {
    const filter = (value: unknown): string[] =>
      issuesOf({
        entity: "invoice",
        measures: [{ agg: "count" }],
        filter: value,
      });

    expect(filter(null)).toEqual([]);
    expect(filter(3)).toEqual(["filter: must be a group or a rule"]);
    expect(filter({ type: "x" })).toEqual([
      "filter.type: must be group or rule",
    ]);
    expect(filter({ type: "group", combinator: "xor", rules: [] })).toEqual([
      "filter.combinator: must be and or or",
    ]);
    expect(filter({ type: "group" })).toEqual(["filter.rules: must be a list"]);
    expect(filter({ type: "rule", path: ["a", "b"] })).toEqual([
      "filter.path: must name one column of invoice",
    ]);
    expect(filter({ type: "rule", path: [1] })).toEqual([
      "filter.path: must name one column of invoice",
    ]);
    expect(
      filter({
        type: "rule",
        path: ["amount"],
        operator: "contains",
        value: "x",
      }),
    ).toEqual(["filter.operator: contains does not apply to a number column"]);
    expect(
      filter({ type: "rule", path: ["amount"], operator: "eq", value: "abc" }),
    ).toEqual(["filter.value: needs a number value"]);
    expect(
      filter({ type: "rule", path: ["paid"], operator: "is", value: "yes" }),
    ).toEqual(["filter.value: needs a boolean value"]);
    expect(
      filter({
        type: "rule",
        path: ["status"],
        operator: "is_any_of",
        value: [],
      }),
    ).toEqual(["filter.value: needs a list of text values"]);
    expect(
      filter({
        type: "rule",
        path: ["amount"],
        operator: "between",
        value: [1],
      }),
    ).toEqual(["filter.value: needs two number values"]);
    expect(filter({ type: "rule", path: ["status"] })).toEqual([]);
    expect(
      filter({ type: "rule", path: ["amount"], operator: "eq", value: "" }),
    ).toEqual(["filter.value: needs a number value"]);

    let deep: unknown = { type: "rule", path: ["status"], operator: "empty" };

    for (let i = 0; i < REPORT_MAX_FILTER_DEPTH + 1; i += 1) {
      deep = { type: "group", rules: [deep] };
    }

    expect(filter(deep).join(",")).toContain("nests at most 6 groups deep");

    const wide = {
      type: "group",
      rules: Array.from({ length: REPORT_MAX_FILTER_NODES + 5 }, () => ({
        type: "rule",
        path: ["status"],
        operator: "empty",
      })),
    };

    expect(filter(wide)).toEqual([
      "filter.rules[99]: a filter has at most 100 nodes",
    ]);
  });
});

describe("pivotCells", () => {
  const measures = [
    { agg: "count" as const },
    { agg: "sum" as const, field: "amount" },
    { agg: "max" as const, field: "amount" },
  ];

  it("lays cells out by row and column with totals", () => {
    const pivot = pivotCells(
      [
        {
          rows: ["nl"],
          columns: ["paid"],
          values: { count: 2, amount_sum: 150, amount_max: 100 },
        },
        {
          rows: ["nl"],
          columns: ["open"],
          values: { count: 1, amount_sum: 25, amount_max: 25 },
        },
        {
          rows: ["be"],
          columns: ["paid"],
          values: { count: 2, amount_sum: 1001, amount_max: "1000" },
        },
      ],
      measures,
    );

    expect(pivot.rowKeys).toEqual([["nl"], ["be"]]);
    expect(pivot.columnKeys).toEqual([["paid"], ["open"]]);
    expect(pivot.cells[1]?.[1]).toBeUndefined();
    expect(pivot.rowTotals[0]).toEqual({
      count: 3,
      amount_sum: 175,
      amount_max: null,
    });
    expect(pivot.columnTotals[0]).toEqual({
      count: 4,
      amount_sum: 1151,
      amount_max: null,
    });
  });

  it("handles a run without groupings", () => {
    const pivot = pivotCells(
      [{ rows: [], columns: [], values: { count: 6 } }],
      [{ agg: "count" }],
    );

    expect(pivot.rowKeys).toEqual([[]]);
    expect(pivot.rowTotals[0]).toEqual({ count: 6 });
    expect(pivotCells([], measures).cells).toEqual([]);
  });
});
