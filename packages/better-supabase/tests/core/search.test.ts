import { describe, expect, it } from "vitest";

import { compileSql } from "../../src/compile/sql.ts";
import { createSupabase } from "../../src/core/define.ts";
import { ok } from "../../src/core/result.ts";
import { vectorLiteral } from "../../src/core/search.ts";
import { IrBuilder } from "../../src/ir/build.ts";
import { defineSchema } from "../../src/schema/define.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

const betterSupabase = createSupabase(schema);

describe("db.$search", () => {
  it("POSTs to search_<table> and filters and renames the rows", async () => {
    const { client, last } = capturingClient(() => ({
      body: [{ id: "n1", customerId: "c1" }],
    }));

    const rows = await betterSupabase
      .connect(client)
      .$search("notes", {
        vector: [0.1, 0.2],
        k: 3,
        select: ["id", "customerId"],
        where: { customerId: "c1" },
      })
      .orThrow();

    expect(rows).toEqual([{ id: "n1", customerId: "c1" }]);

    const request = last();

    expect(request.method).toBe("POST");
    expect(request.path).toBe("/rest/v1/rpc/search_notes");
    expect(request.body).toEqual({ query: "[0.1,0.2]", k: 3 });
    expect(request.params.get("select")).toBe(
      "id::text,customerId:customer_id",
    );
    expect(request.params.get("customer_id")).toBe("eq.c1");
    expect(request.params.get("limit")).toBe("3");
  });

  it("reads from the function in SQL", () => {
    const table = schema.meta.tables["notes"]!;

    const plan = compileSql({
      kind: "select",
      table,
      selection: new IrBuilder(schema.meta).selection(table, ["id"], undefined),
      where: undefined,
      orderBy: [],
      limit: 2,
      offset: undefined,
      count: undefined,
      head: false,
      single: undefined,
      source: {
        schema: "public",
        name: "search_notes",
        args: { query: "[1,0]", k: 2 },
      },
    });

    expect(plan.rows?.text).toContain(
      'from "public"."search_notes"("query" => $1, "k" => $2) as t0',
    );
    expect(plan.rows?.params.slice(0, 2)).toEqual(["[1,0]", 2]);
  });

  it("rejects bad input and executors without function sources", async () => {
    const { client } = capturingClient();
    const db = betterSupabase.connect(client);
    const empty = await db.$search("notes", { vector: [] });

    expect(empty.error?.kind).toBe("invalid_input");

    const zero = await db.$search("notes", { vector: [1], k: 0 });

    expect(zero.error?.kind).toBe("invalid_input");

    const plain = betterSupabase.connect({
      name: "custom",
      execute: () => Promise.resolve(ok({ rows: [], count: null })),
    });

    const unsupported = await plain.$search("notes", { vector: [1] });

    expect(unsupported.error).toMatchObject({
      kind: "invalid_request",
      message: expect.stringContaining("custom executor"),
    });
  });

  it("loads a lazy table and the tables its include reaches before searching", async () => {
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
    );

    const { client, last } = capturingClient(() => ({ body: [] }));

    const rows = await lazy
      .connect(client)
      .$search("notes", { vector: [1, 0], k: 2, include: { customer: true } })
      .orThrow();

    expect(rows).toEqual([]);
    expect(loaded.toSorted()).toEqual(["customers", "notes"]);
    expect(last().path).toBe("/rest/v1/rpc/search_notes");
  });

  it("still rejects a table the schema does not have", async () => {
    const { client } = capturingClient();

    const result = await betterSupabase
      .connect(client)
      // @ts-expect-error a table the schema does not have, on purpose
      .$search("missing", { vector: [1] });

    expect(result.error?.message).toContain('unknown table "missing"');
  });

  it("passes model to the search function and rejects a blank model on vector queries", async () => {
    const { client, last } = capturingClient(() => ({ body: [] }));

    await betterSupabase
      .connect(client)
      .$search("notes", {
        vector: [1, 0],
        k: 2,
        model: "text-embedding-3-small",
      })
      .orThrow();

    expect(last().path).toBe("/rest/v1/rpc/search_notes");
    expect(last().body).toMatchObject({
      query: "[1,0]",
      k: 2,
      model: "text-embedding-3-small",
    });

    const blank = await betterSupabase
      .connect(client)
      .$search("notes", { vector: [1, 0], k: 2, model: "   " });

    expect(blank.ok).toBe(false);
    expect(blank.ok ? undefined : blank.error.hint).toBe(
      "VECTOR_SEARCH_MODEL_REQUIRED",
    );
  });

  it("formats vectors as pgvector text", () => {
    expect(vectorLiteral([1, 0.5, -2])).toBe("[1,0.5,-2]");
    expect(vectorLiteral(" [1,2] ")).toBe("[1,2]");
    expect(vectorLiteral([Number.NaN])).toBeUndefined();
    expect(vectorLiteral("1,2")).toBeUndefined();
  });
});
