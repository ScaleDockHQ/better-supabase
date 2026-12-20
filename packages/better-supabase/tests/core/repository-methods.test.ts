import { describe, expect, it, vi } from "vitest";

import type {
  ExecuteContext,
  ExecuteResult,
  Executor,
} from "../../src/core/executor.ts";
import type { AnyPlugin } from "../../src/core/plugin.ts";
import type { Result } from "../../src/core/result.ts";
import type {
  Condition,
  InsertOp,
  Operation,
  SelectOp,
} from "../../src/ir/types.ts";
import type { SchemaMeta } from "../../src/schema/types.ts";

import { trashExtension } from "../../src/blocks/trash/index.ts";
import {
  decodeCursor,
  encodeBoundCursor,
  encodeCursor,
  sortKey,
} from "../../src/core/cursor.ts";
import { createSupabase } from "../../src/core/define.ts";
import { DbException, dbError } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import { defineSchema } from "../../src/schema/define.ts";
import { schema } from "../fixtures/generated-camel.ts";

type Answer = (op: Operation, index: number) => Result<ExecuteResult>;

const rowsOf = (rows: Record<string, unknown>[], count: number | null = null) =>
  ok({ rows, count });

/** An executor that records every operation and answers from `answer`. */
function scripted(answer: Answer = () => rowsOf([])) {
  const ops: Operation[] = [];
  const contexts: ExecuteContext[] = [];

  const executor: Executor = {
    name: "scripted",
    async execute(op, context) {
      ops.push(op);
      contexts.push(context);

      return answer(op, ops.length - 1);
    },
  };

  const op = (index = 0): Operation => {
    const found = ops[index];

    if (!found) {
      throw new Error(`No operation ${index}`);
    }

    return found;
  };

  const select = (index = 0): SelectOp => {
    const found = op(index);

    if (found.kind !== "select") {
      throw new Error("Expected a select");
    }

    return found;
  };

  return { executor, ops, contexts, op, select };
}

function connect(answer?: Answer, plugins: AnyPlugin[] = []) {
  const fake = scripted(answer);
  let betterSupabase = createSupabase(schema);

  for (const plugin of plugins) {
    betterSupabase = betterSupabase.use(plugin);
  }

  return { db: betterSupabase.connect(fake.executor), ...fake };
}

const col = (
  column: string,
  op: Extract<Condition, { kind: "column" }>["op"],
  value: unknown,
): Condition => ({ kind: "column", column, op, value });

/**
 * A `paginate()` cursor for `customers` sorted by `order`
 * (`column.direction.nulls` terms).
 */
const cursor = (values: readonly unknown[], order: string) =>
  encodeBoundCursor(values, sortKey(`customers|${order}`));

const timeout = dbError("timeout", "slow", { code: "57014" });
const failing: Answer = () => err(timeout);

const timeoutResult = {
  ok: false,
  data: null,
  error: { ...timeout, table: "customers" },
};

describe("single-row reads", () => {
  it("returns null from get with optional when nothing matches", async () => {
    const { db, select } = connect();

    expect(
      await db.customers.get({ id: "c1" }, { select: ["id"], optional: true }),
    ).toEqual(ok(null));
    expect(select(0)).toMatchObject({
      limit: 1,
      where: { kind: "and", items: [col("id", "eq", "c1")] },
    });
  });

  it("fails with not_found from get without optional", async () => {
    const { db } = connect();

    expect(await db.customers.get("c1")).toMatchObject({
      ok: false,
      error: { kind: "not_found", table: "customers" },
    });
  });

  it("returns the row get finds", async () => {
    const { db } = connect(() => rowsOf([{ id: "a" }]));

    expect(
      await db.customers.get({ id: "a" }, { select: ["id"], optional: true }),
    ).toEqual(ok({ id: "a" }));
  });

  it("returns the only row a get filter matches and refuses several", async () => {
    const one = connect(() => rowsOf([{ id: "a" }]));

    expect(
      await one.db.customers.get(
        { where: { status: "lead" } },
        { select: ["id"], optional: true },
      ),
    ).toEqual(ok({ id: "a" }));
    expect(one.select(0)).toMatchObject({ limit: 2 });

    const none = connect();

    expect(
      await none.db.customers.get(
        { where: { status: "lead" } },
        { optional: true },
      ),
    ).toEqual(ok(null));

    const several = connect(() => rowsOf([{ id: "a" }, { id: "b" }]));

    expect(
      await several.db.customers.get(
        { where: { status: "lead" } },
        { optional: true },
      ),
    ).toMatchObject({
      ok: false,
      error: { kind: "multiple_rows", status: 409, table: "customers" },
    });
  });

  it.each(["getOptional", "get", "list"] as const)(
    "passes executor errors through %s with the table",
    async (method) => {
      const { db } = connect(failing);

      const calls = {
        getOptional: () => db.customers.get({ id: "c1" }, { optional: true }),
        get: () => db.customers.get("c1"),
        list: () => db.customers.list(),
      };

      expect(await calls[method]()).toEqual(timeoutResult);
    },
  );

  it("keeps a table the executor already set", async () => {
    const { db } = connect(() =>
      err(dbError("timeout", "slow", { table: "notes" })),
    );

    expect((await db.customers.list()).error?.table).toBe("notes");
  });

  it.each([
    ["limit", -1],
    ["limit", 1.5],
    ["offset", Number.NaN],
    ["offset", "10"],
  ] as const)("refuses %s %s", async (name, value) => {
    const { db, ops } = connect();

    expect(await db.customers.list({ [name]: value } as never)).toMatchObject({
      ok: false,
      error: {
        kind: "invalid_request",
        table: "customers",
        message: expect.stringContaining(
          `"${name}" must be a non-negative integer`,
        ),
      },
    });
    expect(ops).toHaveLength(0);
  });

  it("accepts a limit and offset of zero", async () => {
    const { db, select } = connect();
    await db.customers.list({ limit: 0, offset: 0 }).orThrow();

    expect(select()).toMatchObject({ limit: 0, offset: 0 });
  });

  it("skips the default order for a table without a primary key", async () => {
    const tags = schema.meta.tables["tags"];

    if (!tags) {
      throw new Error("No tags table");
    }

    const keyless: typeof schema = {
      meta: {
        ...schema.meta,
        tables: { ...schema.meta.tables, tags: { ...tags, primaryKey: [] } },
      },
    };

    const fake = scripted();
    await createSupabase(keyless)
      .connect(fake.executor)
      .tags.list({ select: ["id"] });

    expect(fake.select().orderBy).toEqual([]);
  });
});

describe("count and aggregate", () => {
  it.each([
    [undefined, "estimated"],
    ["exact", "exact"],
    ["planned", "planned"],
    ["estimated", "estimated"],
  ] as const)("counts with mode %s", async (mode, expected) => {
    const { db, select } = connect(() => rowsOf([], null));

    expect(
      await db.customers.count({
        where: { status: "lead" },
        ...(mode ? { mode } : {}),
      }),
    ).toEqual(ok(0));
    expect(select()).toMatchObject({
      count: expected,
      head: true,
      selection: { columns: [], includes: [] },
      where: col("status", "eq", "lead"),
    });
  });

  it("counted reports whether the planner answered", async () => {
    const planned = connect(() => ok({ rows: [], count: 5000, capped: true }));

    expect(await planned.db.customers.counted({ mode: "planned" })).toEqual(
      ok({ count: 5000, capped: true }),
    );

    const exact = connect(() => rowsOf([], 7));

    expect(await exact.db.customers.counted({ mode: "exact" })).toEqual(
      ok({ count: 7, capped: false }),
    );
    expect(exact.select()).toMatchObject({ count: "exact", head: true });
  });

  it("carries capped into the page envelope", async () => {
    const capped = connect(() =>
      ok({ rows: [{ id: "a" }], count: 4200, capped: true }),
    );

    const page = await capped.db.customers.page({
      select: ["id"],
      size: 1,
      withCount: true,
    });

    expect(page.ok && page.data.page).toMatchObject({
      total: 4200,
      capped: true,
    });
  });

  it("passes count errors through", async () => {
    const { db } = connect(failing);

    expect(await db.customers.count()).toEqual(timeoutResult);
  });

  it("rejects sorting an aggregate by a column outside groupBy", async () => {
    const { db, ops } = connect();

    expect(
      await db.customers.aggregate({
        groupBy: ["status"],
        _count: true,
        orderBy: { name: "asc" },
      }),
    ).toEqual({
      ok: false,
      data: null,
      error: {
        kind: "invalid_request",
        status: 400,
        message:
          'aggregate on "customers" can only sort by groupBy columns, _count and measures, not "name"',
        table: "customers",
      },
    });
    expect(ops).toHaveLength(0);
  });

  it("sorts groups by _count and measures, then by groupBy columns", async () => {
    const { db, select } = connect(() => rowsOf([]));
    await db.notes.aggregate({
      groupBy: ["customerId"],
      _count: true,
      orderBy: [
        { _count: "desc" },
        { _max: { id: "desc" } },
        { customerId: "asc" },
      ],
      limit: 3,
    });

    expect(select().orderBy).toEqual([
      { column: "*", direction: "desc", aggregate: "count" },
      { column: "id", direction: "desc", aggregate: "max" },
      { column: "customer_id", direction: "asc" },
    ]);
  });

  it("returns grouped rows with paging", async () => {
    const { db, select } = connect(() =>
      rowsOf([{ status: "lead", _count: 2 }]),
    );

    expect(
      await db.customers.aggregate({
        groupBy: ["status"],
        _count: true,
        orderBy: { status: "desc" },
        where: { kvk: null },
        limit: 5,
        offset: 10,
      }),
    ).toEqual(ok([{ status: "lead", _count: 2 }]));
    expect(select()).toMatchObject({
      orderBy: [{ column: "status", direction: "desc" }],
      where: col("kvk", "is", null),
      limit: 5,
      offset: 10,
    });
  });

  it("returns empty aggregates when the database returns no row", async () => {
    const { db } = connect();

    expect(
      await db.customers.aggregate({ _count: true, _max: { name: true } }),
    ).toEqual(ok({ _count: 0, _max: { name: null } }));
  });

  it("passes aggregate errors through", async () => {
    const { db } = connect(failing);

    expect(await db.customers.aggregate({ _count: true })).toEqual(
      timeoutResult,
    );
  });
});

describe("create and createMany", () => {
  it("returns null without returning", async () => {
    const { db, op } = connect(() => rowsOf([], 1));

    expect(
      await db.tags.create(
        { organizationId: "o", name: "vip" },
        { returning: false },
      ),
    ).toEqual(ok(null));
    expect(op()).toMatchObject({
      kind: "insert",
      returning: undefined,
      onConflict: undefined,
    });
  });

  it("returns null when no row comes back", async () => {
    const { db } = connect();

    expect(await db.tags.create({ organizationId: "o", name: "vip" })).toEqual(
      ok(null),
    );
  });

  it("passes create errors through", async () => {
    const { db } = connect(failing);

    expect(
      await db.customers.create({ organizationId: "o", name: "A" }),
    ).toEqual(timeoutResult);
  });

  it.each([
    [undefined, []],
    [{ returning: false as const }, { count: 0 }],
  ])("skips the database for no rows (%j)", async (args, expected) => {
    const { db, ops } = connect();

    expect(await db.tags.create([], args)).toEqual(ok(expected));
    expect(ops).toHaveLength(0);
  });

  it.each([
    [5, { count: 5 }],
    [null, { count: 2 }],
  ])(
    "counts inserted rows without returning (count %s)",
    async (count, expected) => {
      const { db } = connect(() => rowsOf([], count));

      const rows = [
        { organizationId: "o", name: "a" },
        { organizationId: "o", name: "b" },
      ];

      expect(await db.tags.create(rows, { returning: false })).toEqual(
        ok(expected),
      );
    },
  );

  it("returns the inserted rows", async () => {
    const { db, op } = connect(() => rowsOf([{ id: "t1" }]));

    expect(
      await db.tags.create([{ organizationId: "o", name: "a" }], {
        select: ["id"],
      }),
    ).toEqual(ok([{ id: "t1" }]));
    expect(op()).toMatchObject({ rows: [{ organization_id: "o", name: "a" }] });
  });

  it("passes createMany errors through", async () => {
    const { db } = connect(failing);

    expect(
      await db.customers.create([{ organizationId: "o", name: "A" }]),
    ).toEqual(timeoutResult);
  });
});

describe("update", () => {
  it("returns the updated row", async () => {
    const { db, op } = connect(() => rowsOf([{ id: "c1", name: "B" }]));

    expect(
      await db.customers.update(
        "c1",
        { name: "B" },
        { select: ["id", "name"] },
      ),
    ).toEqual(ok({ id: "c1", name: "B" }));
    expect(op()).toMatchObject({
      kind: "update",
      set: { name: "B" },
      where: col("id", "eq", "c1"),
    });
  });

  it("returns null without returning when a row changed", async () => {
    const { db } = connect(() => rowsOf([], 1));

    expect(
      await db.customers.update("c1", { name: "B" }, { returning: false }),
    ).toEqual(ok(null));
  });

  it.each<[string, Answer]>([
    ["no returned row", () => rowsOf([])],
    ["a null count", () => rowsOf([], null)],
  ])("reports not_found for %s", async (_name, answer) => {
    const { db } = connect(answer);

    const result = await db.customers.update(
      "c1",
      { name: "B" },
      { returning: false },
    );

    expect(result.error).toMatchObject({
      kind: "not_found",
      message: "No customers row matched",
      table: "customers",
    });
  });

  it.each<[string, Answer]>([
    ["the row is gone", () => rowsOf([], 0)],
    [
      "the existence check fails",
      (_op, index) => (index === 0 ? rowsOf([], 0) : err(timeout)),
    ],
    ["the existence check has no count", () => rowsOf([], null)],
  ])("reports not_found with expect when %s", async (_name, answer) => {
    const { db, select } = connect(answer);

    const result = await db.customers.update(
      "c1",
      { name: "B" },
      { returning: false, expect: { updatedAt: "2026-01-01T00:00:00Z" } },
    );

    expect(result.error?.kind).toBe("not_found");
    expect(select(1)).toMatchObject({
      where: col("id", "eq", "c1"),
      count: "exact",
      head: true,
    });
  });

  it("reports a stale row with expect", async () => {
    const { db, op } = connect((_op, index) => rowsOf([], index === 0 ? 0 : 1));

    const result = await db.customers.update(
      "c1",
      { name: "B" },
      { returning: false, expect: { updatedAt: "2026-01-01T00:00:00Z" } },
    );

    expect(result.error).toEqual({
      kind: "stale",
      status: 412,
      message: "The customers row changed since it was read",
      table: "customers",
    });
    expect(op(0)).toMatchObject({
      where: {
        kind: "and",
        items: [
          col("id", "eq", "c1"),
          col("updated_at", "eq", "2026-01-01T00:00:00Z"),
        ],
      },
    });
  });

  it("passes update errors through", async () => {
    const { db } = connect(failing);

    expect(await db.customers.update("c1", { name: "B" })).toEqual(
      timeoutResult,
    );
  });

  it.each([
    [3, 3],
    [null, 0],
  ])("update by filter returns the count (%s)", async (count, expected) => {
    const { db, op } = connect(() => rowsOf([], count));

    expect(
      await db.customers.update(
        { where: { status: "lead" } },
        { status: "active" },
      ),
    ).toEqual(ok({ count: expected }));
    expect(op()).toEqual({
      kind: "update",
      table: schema.meta.tables["customers"],
      set: { status: "active" },
      where: col("status", "eq", "lead"),
      returning: undefined,
    });
  });

  it("passes update-by-filter errors through", async () => {
    const { db } = connect(failing);

    expect(
      await db.customers.update(
        { where: {} },
        { name: "B" },
        { allowAll: true },
      ),
    ).toEqual(timeoutResult);
  });

  it.each([{}, { name: undefined }, { name: { eq: undefined } }])(
    "update refuses a where that filters nothing (%j)",
    async (where) => {
      const { db, ops } = connect();

      expect(
        await db.customers.update({ where: where as never }, { name: "B" }),
      ).toMatchObject({
        error: {
          kind: "invalid_request",
          message:
            'update needs a "where" that filters rows; pass allowAll: true to update every row',
        },
      });
      expect(ops).toHaveLength(0);
    },
  );
});

describe("empty updates", () => {
  it("reads instead of writing for an update that sets no columns", async () => {
    const { db, ops } = connect(() => rowsOf([{ id: "c1" }]));
    const one = await db.customers.update("c1", {}, { select: ["id"] });

    expect(one).toMatchObject({ ok: true, data: { id: "c1" } });

    const many = await db.customers.update({ where: { id: "c1" } }, {});

    expect(many).toMatchObject({ ok: true, data: { count: 0 } });
    expect(ops.map((op) => op.kind)).toEqual(["select"]);
  });

  it("refuses an empty patch that a plugin leaves empty", async () => {
    const idle: AnyPlugin = {
      name: "idle",
      apiVersion: 1,
      beforeMutation: (op) => op,
    };

    const { db, ops } = connect(undefined, [idle]);

    expect(await db.customers.update("c1", {})).toMatchObject({
      ok: false,
      error: { kind: "invalid_request", table: "customers" },
    });
    expect(ops).toHaveLength(0);
  });

  it("runs an empty patch a plugin fills", async () => {
    const touch: AnyPlugin = {
      name: "touch",
      apiVersion: 1,
      beforeMutation: (op) =>
        op.kind === "update" ? { ...op, set: { updated_at: "now" } } : op,
    };

    const { db, ops } = connect(() => rowsOf([{ id: "c1" }]), [touch]);

    expect((await db.customers.update("c1", {})).ok).toBe(true);
    expect(ops).toHaveLength(1);
  });
});

describe("upsert and upsertMany", () => {
  it.each<
    [
      string,
      Record<string, unknown> | undefined,
      { columns: string[]; action: string },
    ]
  >([
    [
      "the primary key by default",
      undefined,
      { columns: ["id"], action: "update" },
    ],
    [
      "the primary key by name",
      { onConflict: "primaryKey" },
      { columns: ["id"], action: "update" },
    ],
    [
      "a column list",
      { onConflict: ["organizationId", "kvk"], ignoreDuplicates: true },
      { columns: ["organization_id", "kvk"], action: "ignore" },
    ],
  ])("targets %s", async (_name, args, onConflict) => {
    const { db, op } = connect(() => rowsOf([{ id: "c1" }]));

    expect(
      await db.customers.upsert(
        { id: "c1", organizationId: "o", name: "A" },
        args as never,
      ),
    ).toEqual(ok({ id: "c1" }));
    expect(op()).toMatchObject({ kind: "insert", onConflict });
  });

  it.each<[string, unknown, string]>([
    [
      "an unknown unique key",
      "nope",
      'Unknown unique key "nope" on "customers"',
    ],
    ["a number", 3, 'Invalid onConflict on "customers"'],
  ])("rejects %s", async (_name, onConflict, message) => {
    const { db, ops } = connect();

    const result = await db.customers.upsert(
      { organizationId: "o", name: "A" },
      { onConflict: onConflict as never },
    );

    expect(result.error).toMatchObject({
      kind: "invalid_request",
      message,
      table: "customers",
    });
    expect(ops).toHaveLength(0);
  });

  it("returns null from upsert without returning or rows", async () => {
    const { db } = connect();

    expect(
      await db.customers.upsert(
        { organizationId: "o", name: "A" },
        { returning: false },
      ),
    ).toEqual(ok(null));
    expect(
      await db.customers.upsert({ organizationId: "o", name: "A" }),
    ).toEqual(ok(null));
  });

  it("sorts upsertMany rows by the conflict key, nulls last", async () => {
    const { db, ops } = connect(() => rowsOf([]));
    const rows = () => (ops.at(-1) as InsertOp).rows;
    const names = () => rows().map((row) => row["name"]);
    await db.customers.upsert(
      [
        { organizationId: "o2", kvk: "2", name: "D" },
        { organizationId: "o1", kvk: null, name: "C" },
        { organizationId: "o1", kvk: "10", name: "B" },
        { organizationId: "o1", kvk: "1", name: "A" },
        { organizationId: "o1", kvk: "1", name: "A2" },
      ],
      { onConflict: ["organizationId", "kvk"] },
    );

    expect(names()).toEqual(["A", "A2", "B", "C", "D"]);

    await db.tags.upsert([
      { id: 10, organizationId: "o", name: "b" },
      { id: 9, organizationId: "o", name: "a" },
    ] as never);

    expect(rows().map((row) => row["id"])).toEqual([9, 10]);

    await db.customers.create([
      { organizationId: "o", name: "Z" },
      { organizationId: "o", name: "Y" },
    ]);

    expect(names()).toEqual(["Z", "Y"]);
  });

  it("passes upsert errors through", async () => {
    const { db } = connect(failing);

    expect(
      await db.customers.upsert({ organizationId: "o", name: "A" }),
    ).toEqual(timeoutResult);
  });

  it.each([
    [undefined, []],
    [{ returning: false as const }, { count: 0 }],
  ])(
    "upsertMany skips the database for no rows (%j)",
    async (args, expected) => {
      const { db, ops } = connect();

      expect(await db.tags.upsert([], args)).toEqual(ok(expected));
      expect(ops).toHaveLength(0);
    },
  );

  it.each([
    [4, { count: 4 }],
    [null, { count: 1 }],
  ])(
    "upsertMany counts without returning (count %s)",
    async (count, expected) => {
      const { db, op } = connect(() => rowsOf([], count));

      expect(
        await db.tags.upsert([{ organizationId: "o", name: "a" }], {
          returning: false,
          onConflict: "tags_organization_id_name_key",
        }),
      ).toEqual(ok(expected));
      expect(op()).toMatchObject({
        onConflict: { columns: ["organization_id", "name"], action: "update" },
        returning: undefined,
      });
    },
  );

  it("upsertMany returns the rows", async () => {
    const { db } = connect(() => rowsOf([{ id: "t1" }]));

    expect(await db.tags.upsert([{ organizationId: "o", name: "a" }])).toEqual(
      ok([{ id: "t1" }]),
    );
  });

  it("passes upsertMany errors through", async () => {
    const { db } = connect(failing);

    expect(
      await db.customers.upsert([{ organizationId: "o", name: "A" }]),
    ).toEqual(timeoutResult);
  });
});

describe("delete", () => {
  it.each<[string, Answer, string]>([
    ["a count", () => rowsOf([], 1), "deleted"],
    [
      "returned rows without a count",
      () => rowsOf([{ id: "c1" }], null),
      "deleted",
    ],
    ["nothing", () => rowsOf([], null), "not_found"],
  ])("deletes by key and reads %s", async (_name, answer, outcome) => {
    const { db, op } = connect(answer);
    const result = await db.customers.delete("c1");

    expect(result.ok ? "deleted" : result.error.kind).toBe(outcome);
    expect(op()).toMatchObject({
      kind: "delete",
      where: col("id", "eq", "c1"),
      returning: { columns: [{ alias: "id", column: "id" }], includes: [] },
    });
  });

  it("refuses a null or undefined key without a request", async () => {
    const { db, ops } = connect();

    expect(await db.customers.delete(null as never)).toMatchObject({
      error: {
        kind: "invalid_request",
        message: '"id" of a customers key is null; pass the row\'s key',
      },
    });
    expect(await db.customers.get(undefined as never)).toMatchObject({
      error: { kind: "invalid_request" },
    });
    expect(ops).toHaveLength(0);
  });

  it("passes delete errors through", async () => {
    const { db } = connect(failing);

    expect(await db.customers.delete("c1")).toEqual(timeoutResult);
  });

  it.each([
    {},
    { where: {} },
    { where: { name: undefined } },
    { where: { name: { eq: undefined, in: undefined } } },
    { where: { AND: [{ name: { eq: undefined } }] } },
  ])("delete refuses a where that filters nothing (%j)", async (args) => {
    const { db, ops } = connect();
    // SAFETY: each case is a filter that matches every row.
    const { where } = args as { where: Record<string, never> };

    expect(await db.customers.delete({ where })).toEqual({
      ok: false,
      data: null,
      error: {
        kind: "invalid_request",
        status: 400,
        message: 'delete needs a "where" that filters rows',
        table: "customers",
      },
    });
    expect(ops).toHaveLength(0);
  });

  it.each([
    [2, 2],
    [null, 0],
  ])("delete by filter returns the count (%s)", async (count, expected) => {
    const { db, op } = connect(() => rowsOf([], count));

    expect(await db.customers.delete({ where: { status: "lead" } })).toEqual(
      ok({ count: expected }),
    );
    expect(op()).toMatchObject({
      kind: "delete",
      where: col("status", "eq", "lead"),
      returning: undefined,
    });
  });

  it("passes delete-by-filter errors through", async () => {
    const { db } = connect(failing);

    expect(await db.customers.delete({ where: { status: "lead" } })).toEqual(
      timeoutResult,
    );
  });
});

describe("offset pagination", () => {
  it.each<[string, Record<string, unknown>, string]>([
    ["a zero size", { size: 0 }, '"size" must be a positive integer'],
    ["a fractional size", { size: 1.5 }, '"size" must be a positive integer'],
    ["a missing size", {}, '"size" must be a positive integer'],
    ["a zero page", { size: 10, page: 0 }, '"page" must be a positive integer'],
    [
      "a fractional page",
      { size: 10, page: 1.5 },
      '"page" must be a positive integer',
    ],
  ])("rejects %s", async (_name, args, message) => {
    const { db, ops } = connect();

    expect((await db.customers.page(args as never)).error).toMatchObject({
      kind: "invalid_request",
      message,
      table: "customers",
    });
    expect(ops).toHaveLength(0);
  });

  it("starts at the first page without a total", async () => {
    const { db, select } = connect(() =>
      rowsOf([{ id: "a" }, { id: "b" }, { id: "c" }]),
    );

    expect(await db.customers.page({ select: ["id"], size: 2 })).toEqual(
      ok({
        items: [{ id: "a" }, { id: "b" }],
        page: { number: 1, size: 2, total: null, pages: null, hasMore: true },
      }),
    );
    expect(select()).toMatchObject({ limit: 3, offset: 0, count: undefined });
  });

  it.each([
    ["planned", 0, 1],
    ["estimated", 45, 5],
  ] as const)("reports %s totals", async (count, total, pages) => {
    const { db, select } = connect(() => rowsOf([], total));

    const result = await db.customers.page({
      select: ["id"],
      size: 10,
      page: 2,
      count,
    });

    expect(result.data?.page).toEqual({
      number: 2,
      size: 10,
      total,
      pages,
      hasMore: false,
    });
    expect(select()).toMatchObject({ limit: 11, offset: 10, count });
  });

  it("passes errors through", async () => {
    const { db } = connect(failing);

    expect(await db.customers.page({ size: 10 })).toEqual(timeoutResult);
  });

  it.each<[string, Record<string, unknown>, string]>([
    [
      "a zero limit",
      { offset: 0, limit: 0 },
      '"limit" must be a positive integer',
    ],
    ["a missing limit", { offset: 10 }, '"limit" must be a positive integer'],
    [
      "a negative offset",
      { offset: -1, limit: 10 },
      '"offset" must be a non-negative integer',
    ],
    [
      "a fractional offset",
      { offset: 1.5, limit: 10 },
      '"offset" must be a non-negative integer',
    ],
    [
      "an offset with a size",
      { offset: 0, limit: 10, size: 10 },
      'Pass "offset" and "limit" or "page" and "size"',
    ],
  ])("rejects %s", async (_name, args, message) => {
    const { db, ops } = connect();

    expect((await db.customers.page(args as never)).error).toMatchObject({
      kind: "invalid_request",
      message,
    });
    expect(ops).toHaveLength(0);
  });

  it("reads an offset and limit window with a total", async () => {
    const { db, select } = connect(() =>
      rowsOf([{ id: "a" }, { id: "b" }, { id: "c" }], 40),
    );

    expect(
      await db.customers.page({
        select: ["id"],
        offset: 15,
        limit: 2,
        count: "exact",
      }),
    ).toEqual(
      ok({
        items: [{ id: "a" }, { id: "b" }],
        page: { number: 8, size: 2, total: 40, pages: 20, hasMore: true },
      }),
    );
    expect(select()).toMatchObject({ limit: 3, offset: 15, count: "exact" });
  });
});

describe("cursor pagination", () => {
  it.each<[string, Record<string, unknown>, string]>([
    [
      "a zero size",
      { size: 0, after: null },
      '"size" must be a positive integer',
    ],
    ["an unreadable cursor", { size: 2, after: "%%%" }, "Invalid cursor"],
    [
      "a cursor that is not a list",
      { size: 2, after: "e30" },
      "Invalid cursor",
    ],
    [
      "a cursor of the wrong length",
      { size: 2, after: cursor(["a", "b", "c"], "id.asc.") },
      "Invalid cursor",
    ],
  ])("rejects %s", async (_name, args, message) => {
    const { db, ops } = connect();

    expect((await db.customers.page(args as never)).error).toMatchObject({
      kind: "invalid_request",
      message,
    });
    expect(ops).toHaveLength(0);
  });

  it("adds sort columns it needs for the cursor and strips them", async () => {
    const { db, select } = connect(() =>
      rowsOf([
        { name: "C", id: "c3", createdAt: "2026-03-01" },
        { name: "B", id: "c2", createdAt: "2026-02-01" },
        { name: "A", id: "c1", createdAt: "2026-01-01" },
      ]),
    );

    const result = await db.customers.page({
      select: ["name"],
      orderBy: { createdAt: "desc" },
      size: 2,
      after: null,
    });

    expect(result).toEqual(
      ok({
        items: [{ name: "C" }, { name: "B" }],
        nextCursor: cursor(["2026-02-01", "c2"], "created_at.desc.,id.desc."),
        hasMore: true,
      }),
    );
    expect(select()).toMatchObject({
      selection: {
        columns: [
          { alias: "name", column: "name" },
          { alias: "createdAt", column: "created_at" },
          { alias: "id", column: "id" },
        ],
      },
      orderBy: [
        { column: "created_at", direction: "desc" },
        { column: "id", direction: "desc" },
      ],
      limit: 3,
      offset: undefined,
      where: undefined,
    });
  });

  it("continues after a descending cursor", async () => {
    const { db, select } = connect(() =>
      rowsOf([{ id: "c1", createdAt: "2026-01-01" }]),
    );

    const result = await db.customers.page({
      select: ["id", "createdAt"],
      orderBy: { createdAt: "desc" },
      where: { status: "lead" },
      size: 2,
      after: cursor(["2026-02-01", "c2"], "created_at.desc.,id.desc."),
    });

    expect(result).toEqual(
      ok({
        items: [{ id: "c1", createdAt: "2026-01-01" }],
        nextCursor: null,
        hasMore: false,
      }),
    );
    expect(select().where).toEqual({
      kind: "and",
      items: [
        col("status", "eq", "lead"),
        {
          kind: "and",
          items: [
            col("created_at", "lte", "2026-02-01"),
            {
              kind: "or",
              items: [
                col("created_at", "lt", "2026-02-01"),
                {
                  kind: "and",
                  items: [
                    col("created_at", "eq", "2026-02-01"),
                    col("id", "lt", "c2"),
                  ],
                },
              ],
            },
          ],
        },
      ],
    });
  });

  it("places nulls of a nullable sort column where Postgres sorts them", async () => {
    const whereAfter = async (after: unknown[], direction: "asc" | "desc") => {
      const { db, select } = connect(() => rowsOf([]));
      await db.customers.page({
        select: ["id"],
        orderBy: { archivedAt: direction },
        size: 2,
        after: cursor(after, `archived_at.${direction}.,id.${direction}.`),
      });

      return select().where;
    };

    const isNull = col("archived_at", "is", null);

    // asc puts nulls last, so they follow every timestamp.
    expect(await whereAfter(["2026-01-01", "c2"], "asc")).toEqual({
      kind: "or",
      items: [
        { kind: "or", items: [col("archived_at", "gt", "2026-01-01"), isNull] },
        {
          kind: "and",
          items: [
            col("archived_at", "eq", "2026-01-01"),
            col("id", "gt", "c2"),
          ],
        },
      ],
    });
    // Inside the trailing nulls only the tie-breaker moves on.
    expect(await whereAfter([null, "c2"], "asc")).toEqual({
      kind: "and",
      items: [isNull, col("id", "gt", "c2")],
    });
    // desc puts nulls first: after them come all the timestamps.
    expect(await whereAfter([null, "c2"], "desc")).toEqual({
      kind: "or",
      items: [
        { kind: "not", item: isNull },
        { kind: "and", items: [isNull, col("id", "lt", "c2")] },
      ],
    });
  });

  it("orders by the primary key alone without orderBy", async () => {
    const { db, select } = connect(() => rowsOf([{ id: "a" }, { id: "b" }]));

    const result = await db.customers.page({
      select: ["id"],
      size: 1,
      after: cursor(["0"], "id.asc."),
    });

    expect(result.data).toEqual({
      items: [{ id: "a" }],
      nextCursor: cursor(["a"], "id.asc."),
      hasMore: true,
    });
    expect(select().where).toEqual(col("id", "gt", "0"));
  });

  it("passes errors through", async () => {
    const { db } = connect(failing);

    expect(await db.customers.page({ size: 2, after: null })).toEqual(
      timeoutResult,
    );
  });

  it("rejects a cursor that is not bound to a sort", async () => {
    const { db, ops } = connect();

    expect(
      (await db.customers.page({ size: 2, after: encodeCursor(["c2"]) })).error,
    ).toMatchObject({ kind: "invalid_request", message: "Invalid cursor" });
    expect(ops).toHaveLength(0);
  });

  it("rejects a cursor made for another orderBy", async () => {
    const { db, ops } = connect(() =>
      rowsOf([
        { id: "c1", name: "A" },
        { id: "c2", name: "B" },
      ]),
    );

    const first = await db.customers
      .page({
        select: ["id", "name"],
        orderBy: { name: "asc" },
        size: 1,
        after: null,
      })
      .orThrow();

    if (!("nextCursor" in first)) {
      throw new Error("Expected a cursor page");
    }

    expect(first.nextCursor).not.toBeNull();

    const again = await db.customers.page({
      select: ["id", "name"],
      orderBy: { name: "asc" },
      size: 1,
      after: first.nextCursor,
    });

    expect(again.ok).toBe(true);

    const other = await db.customers.page({
      select: ["id", "name"],
      orderBy: { name: "desc" },
      size: 1,
      after: first.nextCursor,
    });

    expect(other.error).toMatchObject({
      kind: "invalid_request",
      message: expect.stringContaining("another orderBy"),
      table: "customers",
    });
    expect(ops).toHaveLength(2);
  });

  it("reads an int8 sort column it adds as exact text", async () => {
    const meta: SchemaMeta = {
      version: 1,
      casing: "camel",
      enums: {},
      functions: {},
      tables: {
        ledger: {
          key: "ledger",
          name: "ledger",
          schema: "public",
          kind: "table",
          columns: {
            id: {
              db: "id",
              type: "int8",
              nullable: false,
              hasDefault: true,
              codec: "bigint",
            },
            memo: {
              db: "memo",
              type: "text",
              nullable: false,
              hasDefault: false,
            },
          },
          primaryKey: ["id"],
          uniqueKeys: {},
          relations: {},
          flags: {},
        },
      },
    };

    const fake = scripted(() =>
      rowsOf([
        { memo: "a", id: "9007199254740993" },
        { memo: "b", id: "9007199254740995" },
      ]),
    );

    const db = createSupabase(defineSchema(meta)).connect(
      fake.executor,
    ) as never as {
      ledger: {
        page(args: object): {
          orThrow(): Promise<{ items: unknown[]; nextCursor: string | null }>;
        };
      };
    };

    const page = await db.ledger
      .page({ select: ["memo"], size: 1, after: null })
      .orThrow();

    expect(fake.select().selection.columns).toContainEqual({
      alias: "id",
      column: "id",
      cast: "text",
      codec: "bigint",
    });
    expect(page.items).toEqual([{ memo: "a" }]);
    expect(decodeCursor(page.nextCursor!)).toEqual(["9007199254740993"]);
  });
});

describe("plugins and options", () => {
  it("fails with the table when a hook throws a DbException", async () => {
    const plugin: AnyPlugin = {
      apiVersion: 1,
      name: "deny",
      transformQuery: () => {
        throw new DbException(dbError("forbidden", "Denied"));
      },
    };

    const { db, ops } = connect(undefined, [plugin]);

    expect(await db.customers.list()).toEqual({
      ok: false,
      data: null,
      error: {
        kind: "forbidden",
        status: 403,
        message: "Denied",
        table: "customers",
      },
    });
    expect(ops).toHaveLength(0);
  });

  it("turns any other hook error into an unexpected result", async () => {
    const plugin: AnyPlugin = {
      apiVersion: 1,
      name: "broken",
      beforeMutation: () => {
        throw new TypeError("bug");
      },
    };

    const { db, ops } = connect(undefined, [plugin]);
    const result = await db.customers.delete({ where: { status: "lead" } });

    expect(result.error).toMatchObject({ kind: "unexpected", message: "bug" });
    expect(ops).toHaveLength(0);
  });

  it("runs beforeMutation rewrites and logs afterMutation failures", async () => {
    const error = vi.fn();
    const logger = { debug() {}, info() {}, warn() {}, error };

    const plugin: AnyPlugin = {
      apiVersion: 1,
      name: "audit",
      beforeMutation: (op) =>
        op.kind === "delete" ? { ...op, where: col("id", "eq", "forced") } : op,
      afterMutation: () => {
        throw new Error("audit down");
      },
    };

    const fake = scripted(() => rowsOf([], 1));

    const db = createSupabase(schema, { logger })
      .use(plugin)
      .connect(fake.executor);

    expect(await db.customers.delete({ where: { status: "lead" } })).toEqual(
      ok({ count: 1 }),
    );
    expect(fake.op()).toMatchObject({ where: col("id", "eq", "forced") });
    expect(error).toHaveBeenCalledWith('plugin "audit" afterMutation threw', {
      cause: new Error("audit down"),
    });
  });

  it("reports upserts as upsert mutations and passes call options to hooks", async () => {
    const seen: unknown[] = [];

    const plugin: AnyPlugin = {
      apiVersion: 1,
      name: "spy",
      transformQuery: (op, args) => {
        seen.push(args.options);

        return op;
      },
      afterMutation: (event) => {
        seen.push(event.kind);
      },
    };

    const fake = scripted(() => rowsOf([{ id: "c1" }]));
    const betterSupabase = createSupabase(schema).use(plugin);
    const kinds: string[] = [];
    betterSupabase.on("mutation", (event) => kinds.push(event.kind));
    await betterSupabase
      .connect(fake.executor)
      .customers.upsert({ organizationId: "o", name: "A" }, {
        select: ["id"],
        audit: "x",
      } as never);

    expect(seen).toEqual([{ audit: "x" }, "upsert"]);
    expect(kinds).toEqual(["upsert"]);
  });

  it("copies the returned rows for a mutation listener only when it reads them", async () => {
    let copies = 0;

    const row = new Proxy(
      { id: "c1", organizationId: "o", name: "A" },
      {
        ownKeys: (target) => {
          copies += 1;

          return Reflect.ownKeys(target);
        },
      },
    );

    const fake = scripted(() => rowsOf([row]));
    const betterSupabase = createSupabase(schema);
    const keys: unknown[] = [];
    const names: unknown[] = [];

    betterSupabase.on("mutation", (event) => keys.push(event.keys));
    const db = betterSupabase.connect(fake.executor);

    await db.customers.create({ organizationId: "o", name: "A" });

    expect(keys).toEqual([[{ id: "c1" }]]);
    expect(copies).toBe(0);

    betterSupabase.on("mutation", (event) => names.push(event.rows));
    await db.customers.create({ organizationId: "o", name: "A" });

    expect(names).toEqual([[{ id: "c1", organizationId: "o", name: "A" }]]);
    expect(copies).toBe(1);
  });

  it("hands the abort signal to the executor", async () => {
    const { db, contexts } = connect();
    const controller = new AbortController();
    await db.customers.list({ signal: controller.signal });
    await db.customers.list({ signal: "nope" as never });

    expect(contexts[0]?.signal).toBe(controller.signal);
    expect(contexts[1]).not.toHaveProperty("signal");
  });
});

describe("write bounds and request options", () => {
  it("puts maxAffected and count on update and delete by filter", async () => {
    const { db, op } = connect(() => rowsOf([], 2));
    await db.customers.update(
      { where: { status: "lead" } },
      { status: "active" },
      { maxAffected: 5, count: "estimated" },
    );

    expect(op(0)).toMatchObject({
      kind: "update",
      maxAffected: 5,
      count: "estimated",
    });

    await db.customers.delete(
      { where: { status: "lead" } },
      { maxAffected: 0 },
    );

    expect(op(1)).toMatchObject({ kind: "delete", maxAffected: 0 });
    expect(op(1)).not.toHaveProperty("count");
  });

  it.each([-1, 1.5, "2"])(
    "rejects maxAffected %j before the executor",
    async (maxAffected) => {
      const { db, ops } = connect();

      const updated = await db.customers.update(
        { where: { status: "lead" } },
        { status: "active" },
        { maxAffected: maxAffected as number },
      );

      const deleted = await db.customers.delete(
        { where: { status: "lead" } },
        { maxAffected: maxAffected as number },
      );

      for (const result of [updated, deleted]) {
        expect(result.error).toMatchObject({
          kind: "invalid_request",
          message: `"maxAffected" must be a non-negative integer, got ${String(maxAffected)}`,
          table: "customers",
        });
      }

      expect(ops).toHaveLength(0);
    },
  );

  it("sets defaultToNull and count on createMany and upsertMany", async () => {
    const { db, op } = connect(() => rowsOf([], 2));

    const rows = [
      { organizationId: "o", name: "a" },
      { organizationId: "o", name: "b" },
    ];

    await db.tags.create(rows);
    await db.tags.create(rows, {
      defaultToNull: true,
      returning: false,
      count: "planned",
    });
    await db.tags.upsert(rows, { defaultToNull: true });

    expect(op(0)).toMatchObject({ kind: "insert", defaultToNull: false });
    expect(op(1)).toMatchObject({ defaultToNull: true, count: "planned" });
    expect(op(2)).toMatchObject({ defaultToNull: true });
  });

  it("keeps maxAffected when trash turns a delete by filter into an update", async () => {
    const { db, op } = connect(() => rowsOf([], 1), [trashExtension()]);
    await db.customers.delete(
      { where: { status: "lead" } },
      { maxAffected: 3 },
    );

    expect(op()).toMatchObject({
      kind: "update",
      intent: "softDelete",
      maxAffected: 3,
    });
  });

  it("passes retry to the executor, the call's over the connection's", async () => {
    const fake = scripted();
    const betterSupabase = createSupabase(schema);
    await betterSupabase.connect(fake.executor).tags.list({ retry: false });
    await betterSupabase
      .connect(fake.executor, {}, { retry: false })
      .tags.count();
    await betterSupabase
      .connect(fake.executor, {}, { retry: false })
      .tags.count({ retry: true })
      .map((n) => n > 0);
    await betterSupabase.connect(fake.executor).tags.list();

    expect(fake.contexts.map((context) => context.retry)).toEqual([
      false,
      false,
      true,
      undefined,
    ]);
  });

  it("times out a slow executor with the connection's or the call's timeout", async () => {
    const slow: Executor = {
      name: "slow",
      execute: (_op, context) =>
        new Promise((resolve) => {
          context.signal?.addEventListener("abort", () => {
            resolve(err(dbError("aborted", "aborted")));
          });
        }),
    };

    const betterSupabase = createSupabase(schema);

    const byConnection = await betterSupabase
      .connect(slow, {}, { timeout: 5 })
      .tags.list();

    expect(byConnection.error).toMatchObject({
      kind: "timeout",
      status: 504,
      message: "The request timed out after 5 ms",
      table: "tags",
    });

    const byCall = await betterSupabase
      .connect(slow, {}, { timeout: 60_000 })
      .tags.update({ where: { name: "a" } }, { name: "b" }, { timeout: 5 });

    expect(byCall.error).toMatchObject({
      kind: "timeout",
      message: "The request timed out after 5 ms",
    });
  });

  it("rejects a bad retry before the executor", async () => {
    const { db, ops } = connect();
    const result = await db.tags.list({ retry: "no" as never });

    expect(result.error).toMatchObject({
      kind: "invalid_request",
      message: '"retry" must be a boolean, got no',
    });
    expect(ops).toHaveLength(0);
  });

  it("applies timeout and retry to $rpc", async () => {
    const contexts: ExecuteContext[] = [];

    const executor: Executor = {
      name: "rpc",
      execute: () => Promise.resolve(rowsOf([])),
      rpc: (_name, _args, context) => {
        contexts.push(context);

        return new Promise((resolve) => {
          if (!context.signal) {
            resolve(ok(1));

            return;
          }

          context.signal.addEventListener("abort", () => {
            resolve(err(dbError("aborted", "aborted")));
          });
        });
      },
    };

    const betterSupabase = createSupabase(schema);
    const db = betterSupabase.connect(executor, {}, { retry: false });

    expect(await db.$rpc("rs_workspace_summary", { p: null })).toEqual(ok(1));
    expect(contexts[0]?.retry).toBe(false);

    const timedOut = await db.$rpc(
      "rs_workspace_summary",
      { p: null },
      { timeout: 5, retry: true },
    );

    expect(timedOut.error).toMatchObject({ kind: "timeout" });
    expect(contexts[1]?.retry).toBe(true);

    const invalid = await db.$rpc(
      "rs_workspace_summary",
      { p: null },
      { timeout: -1 },
    );

    expect(invalid.error).toMatchObject({ kind: "invalid_request" });
    expect(contexts).toHaveLength(2);
  });
});
