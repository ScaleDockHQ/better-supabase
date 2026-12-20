import { describe, expect, it, vi } from "vitest";

import { createSupabase } from "../../src/core/define.ts";
import { defineSchema } from "../../src/schema/define.ts";
import { schema } from "../fixtures/generated-camel.ts";

const executor = {
  name: "none",
  execute: () => {
    throw new Error("not called");
  },
};

const db = createSupabase(schema).connect(executor);

const codedDefinition = createSupabase(
  defineSchema({
    ...schema.meta,
    tables: {
      ...schema.meta.tables,
      tags: {
        ...schema.meta.tables["tags"]!,
        columns: {
          ...schema.meta.tables["tags"]!.columns,
          createdAt: {
            ...schema.meta.tables["tags"]!.columns["createdAt"]!,
            codec: "instant",
          },
        },
      },
    },
  }),
);

const coded = codedDefinition.connect(executor);

describe("db.$decode", () => {
  it("renames database columns to the configured casing", async () => {
    const result = await db.$decode("tags").row({ id: "t1", created_at: "x" });

    expect(result.ok && result.data).toMatchObject({
      id: "t1",
      createdAt: "x",
    });
  });

  it("keeps app keys even when null or undefined, without filling missing columns", async () => {
    const input = [
      { createdAt: null, created_at: "ignored", extra: false },
      { createdAt: undefined, created_at: "ignored" },
      { id: "a" },
    ];

    const rows = await db.$decode("tags").rows(input).orThrow();

    expect(rows).toStrictEqual([
      { createdAt: null },
      { createdAt: undefined },
      { id: "a" },
    ]);
    expect(rows[2]).not.toBe(input[2]);
  });

  it("does not expose columns omitted from the full selection", async () => {
    const tags = schema.meta.tables["tags"]!;

    const restricted = createSupabase(
      defineSchema({
        ...schema.meta,
        tables: {
          tags: {
            ...tags,
            columns: {
              ...tags.columns,
              createdAt: { ...tags.columns["createdAt"]!, selectable: false },
            },
          },
        },
      }),
    ).connect(executor);

    const row = await restricted
      .$decode("tags")
      .row({ id: "a", createdAt: "app", created_at: "database" });

    expect(row.ok && row.data).toStrictEqual({ id: "a" });
  });

  it("returns a validation error for a value that is not an object", async () => {
    const result = await db.$decode("tags").row(null);

    expect(!result.ok && result.error.kind).toBe("validation");
  });

  it("decodes a list and reports a value that is not a list", async () => {
    const rows = await db.$decode("tags").rows([{ id: "a" }, { id: "b" }]);

    expect(rows.ok && rows.data.map((row) => row.id)).toEqual(["a", "b"]);
    expect((await db.$decode("tags").rows({})).ok).toBe(false);
  });

  it("throws for an unknown table", () => {
    // @ts-expect-error the table does not exist
    expect(() => db.$decode("nope")).toThrow(/unknown table/);
  });

  it("reports a value a column codec rejects instead of throwing", async () => {
    const row = await coded
      .$decode("tags")
      .row({ id: "t1", created_at: "infinity" });

    expect(!row.ok && row.error.kind).toBe("invalid_value");
  });

  it("returns text the codec can't parse as an invalid_value error", async () => {
    const row = await coded
      .$decode("tags")
      .row({ id: "t1", created_at: "nope" });

    // The message comes from the Temporal engine: the polyfill says
    // "Cannot parse: nope", Node 26's native Temporal a RangeError text.
    expect(!row.ok && row.error).toMatchObject({
      kind: "invalid_value",
      message: expect.stringMatching(/Cannot parse|Invalid character/),
    });
  });

  it("stops a list at the first row that fails to decode", async () => {
    const rows = await coded.$decode("tags").rows([
      { id: "a", created_at: "2026-01-01T00:00:00Z" },
      { id: "b", created_at: "infinity" },
      { id: "c", created_at: "infinity" },
    ]);

    expect(!rows.ok && rows.error.kind).toBe("invalid_value");
  });

  it("decodes embedded relations at every depth", async () => {
    const row = await coded
      .$decode("customerTags")
      .row({
        customer_id: "c1",
        tag: { id: "t1", created_at: "2026-01-01T00:00:00Z" },
      });

    expect(row.ok && row.data).toMatchObject({
      customerId: "c1",
      tag: { id: "t1" },
    });
    expect(
      row.ok &&
        typeof (row.data as { tag: { createdAt: unknown } }).tag.createdAt,
    ).toBe("object");
  });

  it("reports an embedded row that fails to decode", async () => {
    const row = await coded
      .$decode("customerTags")
      .row({ customer_id: "c1", tag: { id: "t1", created_at: "infinity" } });

    expect(!row.ok && row.error.kind).toBe("invalid_value");
  });

  it("keeps the target codecs of each schema when both use the same parent metadata", async () => {
    const value = { tag: { createdAt: "infinity" } };

    for (let repeat = 0; repeat < 2; repeat += 1) {
      expect(await db.$decode("customerTags").row(value).orThrow()).toEqual(
        value,
      );
      expect(await coded.$decode("customerTags").row(value)).toMatchObject({
        ok: false,
        error: { kind: "invalid_value", column: "createdAt" },
      });
    }
  });

  it("reports the first invalid embedded list item with the nested table name", async () => {
    const result = await coded
      .$decode("customers")
      .rows([
        { customerTags: [{ customer_id: "a" }, null] },
        { customerTags: [{ tag: { created_at: "infinity" } }] },
      ]);

    expect(result).toMatchObject({
      ok: false,
      error: {
        table: "customerTags",
        kind: "validation",
        issues: [{ message: "customerTags: expected a row object" }],
      },
    });
  });
});

describe("db.$decode with lazy tables", () => {
  function lazyDb() {
    const loaded: string[] = [];

    const tableGetters = Object.fromEntries(
      Object.entries(schema.meta.tables).map(([key, table]) => [
        key,
        () => {
          loaded.push(key);

          return Promise.resolve(table);
        },
      ]),
    );

    const lazy = createSupabase(
      defineSchema({
        ...schema.meta,
        tables: {},
        lazyTables: true,
        tableGetters,
      }),
    ).connect(executor);

    return { lazy, loaded };
  }

  it("loads the table and the embedded relations before it decodes", async () => {
    const { lazy, loaded } = lazyDb();

    const row = await lazy
      .$decode("customerTags")
      .row({ customer_id: "c1", tag: { id: "t1", created_at: "x" } });

    expect(row.ok && row.data).toMatchObject({
      customerId: "c1",
      tag: { id: "t1", createdAt: "x" },
    });
    expect(loaded.toSorted()).toEqual(["customerTags", "tags"]);
  });

  it("ignores relation names inside JSON, unknown fields and non-embeds", async () => {
    const { lazy, loaded } = lazyDb();
    const ownKeys = vi.fn(Reflect.ownKeys);

    const metadata = new Proxy(
      { notes: [], names: ["primaryContact"] },
      { ownKeys },
    );

    const row = await lazy
      .$decode("customers")
      .row({
        metadata,
        unknown: { organization: {} },
        locations: null,
        customerTags: "text",
      })
      .orThrow();

    expect(ownKeys).not.toHaveBeenCalled();
    expect(row).toStrictEqual({ metadata });
    expect(loaded).toEqual(["customers"]);
  });

  it("reads each warm embed once, including nested lists", async () => {
    const { lazy } = lazyDb();
    const customers = lazy.$decode("customers");
    const tag = vi.fn(() => ({ created_at: "x" }));

    const links = vi.fn(() => [
      {
        get tag() {
          return tag();
        },
      },
    ]);

    await customers.row({ customerTags: [{ tag: {} }] }).orThrow();

    const rows = await customers
      .rows([
        {
          get customerTags() {
            return links();
          },
        },
      ])
      .orThrow();

    expect(rows).toEqual([{ customerTags: [{ tag: { createdAt: "x" } }] }]);
    expect(links).toHaveBeenCalledOnce();
    expect(tag).toHaveBeenCalledOnce();
  });

  it("keeps load failures ahead of row errors and the first nested codec error ahead of later rows", async () => {
    const load = vi
      .fn(() => Promise.resolve(schema.meta.tables["customers"]!))
      .mockRejectedValueOnce(new Error("offline"));

    const lazy = createSupabase(
      defineSchema({
        ...schema.meta,
        tables: { customerTags: schema.meta.tables["customerTags"]! },
        lazyTables: true,
        tableGetters: {
          customers: load,
          tags: () => Promise.resolve(codedDefinition.meta.tables["tags"]!),
        },
      }),
    ).connect(executor);

    const decoder = lazy.$decode("customerTags");

    expect(await decoder.rows([null, { customer: {} }])).toMatchObject({
      ok: false,
      error: { message: "offline" },
    });
    expect(
      await decoder.rows([{ tag: { created_at: "infinity" } }, null]),
    ).toMatchObject({
      ok: false,
      error: { kind: "invalid_value", column: "createdAt" },
    });
  });

  it("loads relations first seen in later rows and later calls, including repeated tables", async () => {
    const { lazy, loaded } = lazyDb();
    const customers = lazy.$decode("customers");

    expect(await customers.rows([{ id: "a" }]).orThrow()).toEqual([
      { id: "a" },
    ]);
    expect(loaded).toEqual(["customers"]);

    const input = [
      { id: "a" },
      {
        customerTags: [
          { tag_id: "t1" },
          { tag: { created_at: "x" }, customer: { notes: [{ id: "n1" }] } },
        ],
      },
    ];

    const result = await Promise.all([
      customers.rows(input),
      customers.rows(input),
    ]);

    expect(result[0].data).toStrictEqual([
      { id: "a" },
      {
        customerTags: [
          { tagId: "t1" },
          { tag: { createdAt: "x" }, customer: { notes: [{ id: "n1" }] } },
        ],
      },
    ]);
    expect(result[1]).toEqual(result[0]);
    expect(loaded.toSorted()).toEqual([
      "customerTags",
      "customers",
      "notes",
      "tags",
    ]);
  });

  it("retries a failed target load on the next call", async () => {
    const load = vi
      .fn(() => Promise.resolve(schema.meta.tables["tags"]!))
      .mockRejectedValueOnce(new Error("offline"));

    const lazy = createSupabase(
      defineSchema({
        ...schema.meta,
        tables: { customerTags: schema.meta.tables["customerTags"]! },
        lazyTables: true,
        tableGetters: { tags: load },
      }),
    ).connect(executor);

    const decoder = lazy.$decode("customerTags");
    const value = { tag: { created_at: "x" } };

    expect(await decoder.row(value)).toMatchObject({
      ok: false,
      error: { message: "offline" },
    });
    expect(await decoder.row(value).orThrow()).toEqual({
      tag: { createdAt: "x" },
    });
    expect(load).toHaveBeenCalledTimes(2);
  });
});
