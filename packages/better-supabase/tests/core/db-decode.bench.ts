/**
 * Run `node tests/core/db-decode.bench.ts` from the package. One document
 * payload mixes full rows with projections and decodes each section in
 * parallel. First use includes loading fresh table metadata from memory, not
 * module I/O, constructing the connection or parsing JSON.
 */
import type { TableMeta } from "../../src/schema/types.ts";

import { provideConnectionRuntime } from "../../src/core/define-runtime-full.ts";
import { createSupabase } from "../../src/core/define.ts";
import { defineSchema } from "../../src/schema/define.ts";

provideConnectionRuntime();

const executor = {
  name: "none",
  execute: () => {
    throw new Error("Decoding should not query the database");
  },
};

function fixture(lines: number, coded: boolean) {
  const tables = new Map<string, TableMeta>();
  const sections: { key: string; value: unknown; many: boolean }[] = [];
  let rows = 0;
  let fields = 0;

  function section(
    key: string,
    width: number,
    renamed: number,
    relations: number,
    count: number | "one",
    selected = width,
  ) {
    const names = Array.from({ length: width }, (_, i) =>
      i < renamed ? `${key}_field${i}` : `${key}${i}`,
    );

    if (!tables.has(key)) {
      tables.set(key, {
        key,
        name: key,
        schema: "public",
        kind: "table",
        primaryKey: [],
        uniqueKeys: {},
        flags: {},
        columns: Object.fromEntries(
          names.map((db, i) => [
            db.replace("_f", "F"),
            coded && i === 0
              ? { db, type: "int8", codec: "bigint" }
              : { db, type: "text" },
          ]),
        ),
        relations: Object.fromEntries(
          Array.from({ length: relations }, (_, i) => [
            `related${i}`,
            {
              table: `extra${i}`,
              kind: "one",
              nullable: true,
              foreignKey: `fk${i}`,
              direction: "forward",
              columns: [],
              references: [],
            },
          ]),
        ),
      });
    }

    const size = count === "one" ? 1 : count;

    const items = Array.from({ length: size }, (_, row) =>
      Object.fromEntries(
        names.slice(0, selected).map((name, i) => [name, String(i + row)]),
      ),
    );

    rows += size;
    fields += size * selected;
    sections.push({
      key,
      value: count === "one" ? items[0] : items,
      many: count !== "one",
    });
  }

  section("documents", 73, 62, 26, "one");
  section("parties", 20, 14, 5, 2);
  section("discounts", 11, 6, 3, 2);
  section("lines", 48, 40, 13, lines);
  section("history", 10, 8, 2, 12);
  section("tasks", 5, 4, 3, 10, 2);
  section("payments", 35, 29, 3, 1);
  section("charges", 11, 7, 3, 2);
  section("documents", 73, 62, 26, 1, 4);
  section("stock", 11, 7, 0, lines, 2);
  section("contacts", 13, 10, 10, 4, 2);
  section("profiles", 13, 8, 3, 4, 3);
  section("templates", 18, 10, 19, 1);
  section("customers", 45, 36, 34, "one", 11);
  section("profiles", 13, 8, 3, "one", 2);
  section("locations", 17, 12, 3, "one", 4);

  const tableGetters: Record<string, () => Promise<TableMeta>> = {};

  for (const [key, table] of tables) {
    // Each first-use sample must miss caches keyed on both schema and table.
    tableGetters[key] = () => Promise.resolve({ ...table });
  }

  for (let i = 0; i < 289 - tables.size; i += 1) {
    tableGetters[`extra${i}`] = () => {
      throw new Error("Unrelated table loaded");
    };
  }

  const connect = () => {
    const schema = defineSchema({
      version: 1,
      casing: "camel",
      tables: {},
      tableGetters,
      lazyTables: true,
      enums: {},
      functions: {},
    });

    const db = createSupabase(schema).connect(executor);

    return () =>
      Promise.all(
        sections.map(({ key, value, many }) => {
          const decoder = db.$decode(key);

          return (many ? decoder.rows(value) : decoder.row(value)).orThrow();
        }),
      );
  };

  return { connect, rows, fields };
}

async function median(
  connect: () => () => Promise<unknown>,
  samples: number,
  runs: number,
): Promise<string> {
  const times = [];

  for (let i = 0; i < samples; i += 1) {
    const decode = connect();
    const start = performance.now();

    for (let run = 0; run < runs; run += 1) {
      await decode();
    }

    times.push(((performance.now() - start) * 1000) / runs);
  }

  return times.toSorted((a, b) => a - b)[Math.floor(samples / 2)]!.toFixed(2);
}

for (const [lines, coded] of [
  [3, false],
  [100, false],
  [100, true],
] as const) {
  const { connect, rows, fields } = fixture(lines, coded);
  const warm = connect();

  for (let i = 0; i < 200; i += 1) {
    await warm();
  }

  console.log({
    lines,
    coded,
    rows,
    fields,
    "first payload µs": await median(connect, 51, 1),
    "repeated payload µs": await median(() => warm, 9, 100),
  });
}
