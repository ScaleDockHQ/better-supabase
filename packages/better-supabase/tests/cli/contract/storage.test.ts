import { describe, expect, it } from "vitest";

import type { Snapshot } from "../../../src/cli/introspect/types.ts";

import { storageOf } from "../../../src/cli/contract/storage.ts";
import { getFixtureSnapshot } from "../fixtures/render.ts";

const scope = { schemas: ["public"], whole: [] };

const withTables = (
  snapshot: Snapshot,
  change: (
    table: Snapshot["extras"]["tables"][number],
  ) => Snapshot["extras"]["tables"][number],
): Snapshot => ({
  ...snapshot,
  extras: { ...snapshot.extras, tables: snapshot.extras.tables.map(change) },
});

const changedObjects = (from: Snapshot, to: Snapshot): string[] => {
  const before = storageOf(from, scope).objects;
  const after = storageOf(to, scope).objects;

  return Object.keys(after).filter((label) => before[label] !== after[label]);
};

describe("storageOf", () => {
  it("ignores order, object ids, statistics and comments", async () => {
    const snapshot = await getFixtureSnapshot();

    const shuffled = withTables(
      {
        ...snapshot,
        generator: {
          ...snapshot.generator,
          columns: snapshot.generator.columns
            .toReversed()
            .map((column) => ({
              ...column,
              ordinal_position: 100 - column.ordinal_position,
              comment: "changed",
            })),
          tables: snapshot.generator.tables.toReversed(),
        },
      },
      (table) => ({
        ...table,
        large: true,
        policies: table.policies.toReversed(),
        indexes: table.indexes.toReversed(),
        grants: table.grants.toReversed(),
      }),
    );

    expect(storageOf(shuffled, scope)).toEqual(storageOf(snapshot, scope));
  });

  it("names the table whose policy changed", async () => {
    const snapshot = await getFixtureSnapshot();

    const target = snapshot.extras.tables.find(
      (table) => table.schema === "public" && table.policies.length > 0,
    );

    expect(target).toBeDefined();

    const loosened = withTables(snapshot, (table) =>
      table === target
        ? {
            ...table,
            policies: table.policies.map((policy) => ({
              ...policy,
              using: "true",
            })),
          }
        : table,
    );

    expect(changedObjects(snapshot, loosened)).toEqual([
      `table public.${String(target?.name)}`,
    ]);
    expect(storageOf(loosened, scope).hash).not.toBe(
      storageOf(snapshot, scope).hash,
    );
  });

  it("sees a changed function body and not its trailing blanks", async () => {
    const snapshot = await getFixtureSnapshot();

    const first = snapshot.generator.functions.find(
      (fn) => fn.schema === "public",
    );

    expect(first).toBeDefined();

    const body = (definition: string): Snapshot => ({
      ...snapshot,
      generator: {
        ...snapshot.generator,
        functions: snapshot.generator.functions.map((fn) =>
          fn === first ? { ...fn, definition } : fn,
        ),
      },
    });

    const definition = String(first?.definition);

    expect(
      changedObjects(
        snapshot,
        body(`${definition.replaceAll("\n", "  \r\n")}\n`),
      ),
    ).toEqual([]);
    expect(
      changedObjects(snapshot, body(`${definition} -- more`)),
    ).toHaveLength(1);
  });

  it("holds a whole schema as one entry", async () => {
    const snapshot = await getFixtureSnapshot();

    const { objects, hash } = storageOf(snapshot, {
      schemas: [],
      whole: ["public"],
    });

    expect(Object.keys(objects)).toEqual(["schema public"]);
    expect(hash).toMatch(/^sha256:[0-9a-f]{64}$/);
  });
});
