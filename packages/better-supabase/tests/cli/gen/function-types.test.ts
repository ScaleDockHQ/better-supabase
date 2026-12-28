import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

import type { Snapshot } from "../../../src/cli/introspect/types.ts";

import { generatorBlocks } from "../../../src/cli/gen/blocks.ts";
import { notNullPrecedence } from "../../../src/cli/gen/model-functions.ts";
import { buildModel, generatorModel } from "../../../src/cli/gen/model.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { libraryFixture } from "../fixtures/library.ts";
import { getFixtureSnapshot } from "../fixtures/render.ts";

const fixtures = fileURLToPath(libraryFixture(""));
const config = resolveConfig({ gen: { casing: "camel" } }, fixtures);

async function withGenerator(
  change: (generator: Snapshot["generator"]) => void,
): Promise<Snapshot> {
  const snapshot = structuredClone(await getFixtureSnapshot());
  change(snapshot.generator);

  return snapshot;
}

describe("view columns", () => {
  it("keeps a computed view column out of inserts and updates", async () => {
    const snapshot = await withGenerator((generator) => {
      const notes = generator.tables.find((table) => table.name === "notes")!;
      const id = 1_999_001;
      generator.views.push({
        id,
        schema: "public",
        name: "note_view",
        is_updatable: true,
        comment: null,
      });

      for (const column of generator.columns.filter(
        (entry) => entry.table_id === notes.id,
      )) {
        generator.columns.push({
          ...column,
          table_id: id,
          table: "note_view",
          id: `${id}.${column.ordinal_position}`,
          is_updatable: column.name !== "body",
        });
      }
    });

    const view = buildModel(snapshot, config).tables.find(
      (table) => table.key === "noteView",
    );

    const column = (name: string) =>
      view?.columns.find((entry) => entry.db === name);

    expect(column("body")).toMatchObject({
      insertable: false,
      updatable: false,
    });
    expect(column("customer_id")).toMatchObject({
      insertable: true,
      updatable: true,
    });
  });
});

describe("function types", () => {
  it("resolves argument and return types in the type's own schema", async () => {
    const snapshot = await withGenerator((generator) => {
      const enumType = (id: number, schema: string, values: string[]) => ({
        id,
        name: "mood",
        schema,
        format: "mood",
        enums: values,
        attributes: [],
        comment: null,
        type_relation_id: null,
      });

      generator.types.push(
        enumType(1_999_100, "public", ["plain"]),
        enumType(1_999_101, "better_supabase", ["calm", "busy"]),
      );

      const template = generator.functions.find(
        (fn) => fn.name === "purge_rate_limits",
      )!;

      generator.functions.push({
        ...template,
        id: 1_999_200,
        schema: "public",
        name: "next_mood",
        args: [
          {
            mode: "in",
            name: "current",
            type_id: 1_999_101,
            has_default: false,
          },
        ],
        argument_types: "current better_supabase.mood",
        identity_argument_types: "current better_supabase.mood",
        return_type_id: 1_999_101,
        return_type: "better_supabase.mood",
      });
    });

    const fn = buildModel(snapshot, config).functions.find(
      (entry) => entry.key === "next_mood",
    );

    expect(fn?.args[0]?.tsType).toBe('"calm" | "busy"');
    expect(fn?.returns).toBe('"calm" | "busy" | null');

    const view = generatorModel(buildModel(snapshot, config)).functions.find(
      (entry) => entry.key === "next_mood",
    );

    expect(view).toEqual({
      key: "next_mood",
      schema: "public",
      args: [
        {
          name: "current",
          tsType: '"calm" | "busy"',
          optional: false,
          values: ["calm", "busy"],
        },
      ],
      returns: '"calm" | "busy" | null',
      returnsSet: false,
      volatility: view?.volatility,
    });
  });
});

describe("block not-null results", () => {
  async function returnsOf(
    blocks: object,
    functions: object = {},
  ): Promise<string | undefined> {
    const snapshot = await withGenerator((generator) => {
      const template = generator.functions.find(
        (fn) => fn.name === "purge_rate_limits",
      )!;

      generator.functions.push({
        ...template,
        id: 1_999_300,
        schema: "better_supabase",
        name: "dismiss_announcement",
        args: [],
        argument_types: "",
        identity_argument_types: "",
        // Snapshot ids are hashed, so look the type up rather than use its oid.
        return_type_id: generator.types.find((type) => type.name === "bool")!
          .id,
        return_type: "boolean",
      });
    });

    const withBlocks = resolveConfig(
      // SAFETY: the test passes only keys the config accepts.
      {
        gen: { casing: "camel" },
        schemas: ["public", "better_supabase"],
        blocks,
        functions,
      } as never,
      fixtures,
    );

    return buildModel(snapshot, withBlocks).functions.find(
      (entry) => entry.key === "dismiss_announcement",
    )?.returns;
  }

  it("types a result the installed block declares not null", async () => {
    expect(await returnsOf({ announcements: {} })).toBe("boolean");
    expect(await returnsOf(["announcements"])).toBe("boolean");
  });

  it("leaves another project's function of that name nullable", async () => {
    expect(await returnsOf({})).toBe("boolean | null");
  });

  it("orders config, tag, block declaration, then the body", () => {
    expect(
      notNullPrecedence({ configured: [], tagged: true, declared: true }),
    ).toEqual([]);
    expect(
      notNullPrecedence({ tagged: ["a"], declared: true, inferred: true }),
    ).toEqual(["a"]);
    expect(notNullPrecedence({ declared: true, inferred: true })).toBe(true);
    expect(notNullPrecedence({ inferred: true })).toBe(true);
    expect(notNullPrecedence({})).toBeUndefined();
  });

  it("lets the app's own entry win", async () => {
    expect(
      await returnsOf(
        { announcements: {} },
        { dismiss_announcement: { notNull: [] } },
      ),
    ).toBe("boolean | null");
  });
});

describe("generator model blocks", () => {
  it("lists the installed blocks with their final names", async () => {
    const snapshot = await getFixtureSnapshot();

    const blockConfig = resolveConfig(
      {
        gen: { casing: "camel" },
        blocks: {
          memberships: {},
          permissions: {},
          tasks: { names: { task: { url: "/tasks/{id}" } } },
        },
      },
      fixtures,
    );

    const model = generatorModel(
      buildModel(snapshot, blockConfig),
      generatorBlocks(blockConfig),
    );

    const block = model.blocks.find((entry) => entry.name === "tasks");

    expect(block?.client).toEqual({
      export: "tasksBlock",
      subpath: "better-supabase/blocks/tasks",
    });
    expect(block?.entities.find((entity) => entity.key === "task")).toEqual({
      key: "task",
      from: { singular: "task", plural: "tasks" },
      to: { singular: "task", plural: "tasks" },
      primary: true,
      table: "tasks",
      url: "/tasks/{id}",
      schemas: {
        input: expect.objectContaining({ title: "TaskInput" }),
        change: expect.objectContaining({ title: "TaskChange" }),
        listFilter: expect.objectContaining({ title: "TaskListOptions" }),
      },
    });
    expect(
      model.blocks.find((entry) => entry.name === "tenant")?.client,
    ).toBeUndefined();
  });
});
