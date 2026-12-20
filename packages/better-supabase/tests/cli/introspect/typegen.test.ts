import { describe, expect, it } from "vitest";

import type { GeneratorMetadata } from "../../../src/cli/introspect/typegen.ts";

import {
  generateDatabaseTypes,
  generatorJsonSchema,
  getGeneratorMetadata,
  restrictSchemas,
  restrictTables,
  serializeGenerator,
  stabilizeMetadata,
  tsTypeOf,
  validateGeneratorMetadata,
} from "../../../src/cli/introspect/typegen.ts";
import { apiExtraSearchPath } from "../../../src/cli/supabase-config.ts";
import { fakeSql } from "../fixtures/fake-sql.ts";
import { moduleSnapshotFixture as fixture } from "../fixtures/library.ts";

const generator = await validateGeneratorMetadata(fixture.generator);

type TypeRow = GeneratorMetadata["types"][number];

const type = (
  id: number,
  schema: string,
  name: string,
  attributes: number[] = [],
): TypeRow => ({
  id,
  name,
  schema,
  format: name,
  enums: [],
  attributes: attributes.map((typeId, index) => ({
    name: `a${index}`,
    type_id: typeId,
  })),
  comment: null,
  type_relation_id: null,
});

const column = (format: string, typeSchema: string) => ({
  table_id: 20_000,
  schema: "public",
  table: "notes",
  id: "20000.1",
  ordinal_position: 1,
  name: format,
  default_value: null,
  data_type: format,
  format,
  type_schema: typeSchema,
  is_identity: false,
  identity_generation: null,
  is_generated: false,
  is_nullable: true,
  is_updatable: true,
  is_unique: false,
  enums: [],
  check: null,
  comment: null,
});

describe("readGeneratorMetadata", () => {
  it("keeps the types the read schemas reference and drops the rest", async () => {
    const db = fakeSql([
      [
        "sane arg_modes",
        [
          {
            id: "30000",
            schema: "public",
            name: "make_address",
            return_type: "node",
            return_type_id: "300",
            args: [{ mode: "in", name: "a", type_id: 200, has_default: false }],
          },
          {
            id: 30_001,
            schema: "public",
            name: "touch",
            return_type: "trigger",
            return_type_id: 16,
            args: [],
          },
        ],
      ],
      [
        "Adapted from information_schema.columns",
        [
          column("int4", "pg_catalog"),
          column("_text", "pg_catalog"),
          column("mood", "public"),
          column("missing", "pg_catalog"),
        ],
      ],
      [
        "t_enums",
        [
          type(100, "public", "mood"),
          type(23, "pg_catalog", "int4"),
          type(25, "pg_catalog", "text"),
          type(1009, "pg_catalog", "_text"),
          type(200, "extensions", "address", [25, 999]),
          type(300, "extensions", "node", [300]),
          type(16, "pg_catalog", "bool"),
          type(700, "extensions", "unused"),
        ],
      ],
    ]);

    const metadata = await getGeneratorMetadata(db.pg, ["public"]);

    expect(
      metadata.types.map((entry) => entry.id).toSorted((a, b) => a - b),
    ).toEqual([23, 25, 100, 200, 300, 1009]);
    expect(metadata.functions.map((fn) => fn.name)).toEqual(["make_address"]);
    expect(metadata.functions[0]!.id).toBe(30_000);
    expect(metadata).not.toHaveProperty("rpcFunctions");
    expect(db.calls.length).toBeGreaterThan(5);
  });
});

describe("stabilizeMetadata", () => {
  const { rpcFunctions: _resolved, ...base } = structuredClone(generator);

  const metadata: GeneratorMetadata = {
    ...base,
    tables: [],
    columns: [],
    primaryKeys: [],
    schemas: [{ id: 50_000, name: "public", owner: "postgres" }],
    views: [
      {
        id: 40_001,
        schema: "public",
        name: "b_view",
        comment: null,
        is_updatable: false,
      },
    ],
    foreignTables: [
      { id: 40_002, schema: "public", name: "a_remote", comment: null },
    ],
    materializedViews: [
      {
        id: 40_003,
        schema: "public",
        name: "c_mat",
        comment: null,
        is_populated: true,
      },
    ],
    types: [
      {
        ...type(41_000, "public", "b_view", [23, 41_001]),
        type_relation_id: 40_001,
      },
      type(41_001, "public", "addr"),
      type(23, "pg_catalog", "int4"),
      type(3802, "pg_catalog", "jsonb"),
    ],
    functions: [
      {
        ...base.functions[0]!,
        id: 42_000,
        schema: "public",
        name: "f",
        argument_types: "x addr",
        identity_argument_types: "x addr",
        return_type_id: 41_000,
        return_type_relation_id: 40_001,
        args: [{ mode: "in", name: "x", type_id: 41_001, has_default: false }],
      },
      {
        ...base.functions[0]!,
        id: 42_001,
        schema: "public",
        name: "hook",
        argument_types: "jsonb",
        identity_argument_types: "jsonb",
        return_type_id: 3802,
        return_type_relation_id: null,
        args: [{ mode: "in", name: "", type_id: 3802, has_default: false }],
      },
    ],
  };

  it("hashes every id from its object's name and pairs the relation ids", () => {
    const { metadata: stable, ids } = stabilizeMetadata(metadata);
    const view = stable.views[0]!.id;

    expect(ids.get(40_001)).toBe(view);
    expect(ids.get(40_002)).toBe(stable.foreignTables[0]!.id);
    expect(ids.get(40_003)).toBe(stable.materializedViews[0]!.id);
    expect([...ids.values()]).not.toContain(40_001);

    const rowType = stable.types.find((entry) => entry.name === "b_view")!;
    const addr = stable.types.find((entry) => entry.name === "addr")!;

    expect(rowType.type_relation_id).toBe(view);
    expect(rowType.attributes[1]!.type_id).toBe(addr.id);
    expect(stable.types.find((entry) => entry.name === "int4")!.id).not.toBe(
      23,
    );
    expect(stable.functions.find((fn) => fn.name === "f")).toMatchObject({
      return_type_id: rowType.id,
      return_type_relation_id: view,
      args: [{ type_id: addr.id }],
    });
  });

  it("resolves rpcFunctions before it hashes the json, jsonb and text oids", () => {
    const { metadata: stable } = stabilizeMetadata(metadata);

    expect(stable.rpcFunctions?.map((fn) => fn.name)).toEqual(["f", "hook"]);

    const hook = stable.functions.find((fn) => fn.name === "hook")!;

    expect(
      stable.rpcFunctions?.find((fn) => fn.name === "hook")?.overloads[0]
        ?.function_id,
    ).toBe(hook.id);
  });

  it("gives the same document whatever the oids", () => {
    const shifted = structuredClone(metadata);

    for (const entry of [
      ...shifted.views,
      ...shifted.foreignTables,
      ...shifted.materializedViews,
    ]) {
      entry.id += 7;
    }

    shifted.types[0]!.type_relation_id = 40_008;
    shifted.functions[0]!.return_type_relation_id = 40_008;
    shifted.functions[0]!.id = 99_999;

    expect(stabilizeMetadata(shifted).metadata).toEqual(
      stabilizeMetadata(metadata).metadata,
    );
  });

  it("zeroes table sizes", () => {
    const shifted = structuredClone(generator);
    const table = shifted.tables[0]!;
    table.bytes = 8192;
    table.live_rows_estimate = 12;
    const { metadata: stable } = stabilizeMetadata(shifted);

    expect(
      stable.tables.every(
        (entry) =>
          entry.bytes === 0 &&
          entry.size === "0 bytes" &&
          entry.live_rows_estimate === 0,
      ),
    ).toBe(true);
  });

  it("refuses a reference to an object the document does not contain", () => {
    const dangling = structuredClone(metadata);
    dangling.functions[0]!.return_type_id = 77_777;

    expect(() => stabilizeMetadata(dangling)).toThrow(
      /stabilizeGeneratorMetadata: type 77777/u,
    );
  });

  it("keeps rpcFunctions through restrictSchemas and restrictTables", () => {
    const { metadata: stable } = stabilizeMetadata(metadata);

    expect(restrictSchemas(stable, ["public"]).rpcFunctions).toEqual(
      stable.rpcFunctions,
    );
    expect(restrictSchemas(stable, ["private"]).rpcFunctions).toEqual([]);

    const f = restrictTables(stable, ["a_remote"]).rpcFunctions?.find(
      (fn) => fn.name === "f",
    );

    expect(f?.overloads[0]?.returns.relation_id).toBeNull();
    expect(f?.overloads[0]?.setof_options?.to).toBe("b_view");
  });
});

describe("restrictSchemas", () => {
  it("keeps only the listed schemas", () => {
    const only = restrictSchemas(generator, ["public"]);

    expect(only.schemas.map((schema) => schema.name)).toEqual(["public"]);

    for (const list of [
      only.tables,
      only.columns,
      only.primaryKeys,
      only.relationships,
      only.functions,
    ]) {
      expect(list.length).toBeGreaterThan(0);
      expect(list.every((entry) => entry.schema === "public")).toBe(true);
    }

    expect(only.tables.length).toBeLessThan(generator.tables.length);
    expect(restrictSchemas(generator, []).tables).toEqual([]);
  });

  it("keeps only the named tables", () => {
    const [first, second] = generator.tables;

    expect(first).toBeDefined();
    expect(second).toBeDefined();

    const only = restrictTables(generator, [`${first!.schema}.${first!.name}`]);

    expect(only.tables.map((table) => table.name)).toEqual([first!.name]);
    expect(only.columns.every((column) => column.table_id === first!.id)).toBe(
      true,
    );
    expect(
      only.relationships.every(
        (relationship) =>
          relationship.relation === first!.name &&
          relationship.referenced_relation === first!.name,
      ),
    ).toBe(true);
    expect(only.tables.some((table) => table.name === second!.name)).toBe(
      false,
    );
  });

  it("drops a relationship whose other end is dropped, and adds no rpcFunctions", () => {
    const relationship = (relation: string, referenced: string) => ({
      foreign_key_name: `${relation}_${referenced}_fkey`,
      schema: "public",
      relation,
      columns: ["id"],
      is_one_to_one: false,
      referenced_schema: "public",
      referenced_relation: referenced,
      referenced_columns: ["id"],
    });

    const { rpcFunctions: _dropped, ...rest } = generator;

    const metadata: GeneratorMetadata = {
      ...rest,
      relationships: [relationship("a", "b"), relationship("a", "a")],
    };

    const only = restrictTables(metadata, ["public.a"]);

    expect(only.relationships.map((entry) => entry.foreign_key_name)).toEqual([
      "a_a_fkey",
    ]);
    expect(only).not.toHaveProperty("rpcFunctions");
  });

  it("filters views, materialized views and foreign tables by schema", () => {
    const relation = (schema: string, name: string) => ({
      id: 1,
      schema,
      name,
      comment: null,
      is_updatable: false,
      is_populated: true,
    });

    const metadata = {
      ...generator,
      views: [relation("public", "v"), relation("private", "v")],
      materializedViews: [relation("private", "m"), relation("public", "m")],
      foreignTables: [relation("private", "f"), relation("public", "f")],
    } as GeneratorMetadata;

    const only = restrictSchemas(metadata, ["public"]);

    for (const list of [
      only.views,
      only.materializedViews,
      only.foreignTables,
    ]) {
      expect(list.map((entry) => entry.schema)).toEqual(["public"]);
    }
  });
});

describe("generator documents", () => {
  it("serializes metadata that validates again", async () => {
    const text = await serializeGenerator(generator);
    const parsed = await validateGeneratorMetadata(JSON.parse(text));

    expect(await serializeGenerator(parsed)).toBe(text);
    expect(parsed.tables).toHaveLength(generator.tables.length);
  });

  it("rejects metadata that does not match the contract", async () => {
    await expect(validateGeneratorMetadata({ version: 1 })).rejects.toThrow(
      /^Invalid GeneratorMetadata: schemas must be an array \(was missing\)\n/,
    );
  });

  it("embeds the contract's JSON Schema without its dialect", async () => {
    const schema = await generatorJsonSchema();

    expect(schema).not.toHaveProperty("$schema");
    expect(schema["type"]).toBe("object");
  });
});

describe("tsTypeOf", () => {
  it("resolves built-ins, enums and arrays like the Database type", () => {
    expect(tsTypeOf(generator, "public", "int4")).toBe("number");
    expect(tsTypeOf(generator, "nowhere", "text")).toBe("string");
    expect(tsTypeOf(generator, "public", "_text")).toBe("(string)[]");
  });
});

describe("extraSearchPath and defaultSchema", () => {
  it("reads api.extra_search_path and passes it without exposing helper schemas", async () => {
    expect(
      apiExtraSearchPath({
        api: { extra_search_path: ["public", "extensions", " extensions "] },
      }),
    ).toEqual(["public", "extensions"]);
    expect(apiExtraSearchPath({})).toEqual([]);

    const db = fakeSql([
      [
        "Adapted from information_schema.columns",
        [column("int4", "pg_catalog")],
      ],
      ["t_enums", [type(23, "pg_catalog", "int4")]],
    ]);

    const metadata = await getGeneratorMetadata(db.pg, ["public"], {
      extraSearchPath: ["extensions"],
    });

    expect(metadata.schemas.map((entry) => entry.name)).not.toContain(
      "extensions",
    );
    expect(db.calls.some((call) => call.text.includes("extensions"))).toBe(
      true,
    );
  });

  it("supports explicit defaultSchema while keeping omitted defaultSchema byte-compatible", async () => {
    const base = await generateDatabaseTypes(generator, {
      schemas: ["public"],
      postgrestVersion: "14",
    });

    const explicitPublic = await generateDatabaseTypes(generator, {
      schemas: ["public"],
      postgrestVersion: "14",
      defaultSchema: "public",
    });

    expect(explicitPublic).toBe(base);

    const customMetadata: GeneratorMetadata = {
      ...generator,
      schemas: [
        ...generator.schemas,
        { id: 99_999, name: "app", owner: "postgres" },
      ],
    };

    const custom = await generateDatabaseTypes(customMetadata, {
      schemas: ["public", "app"],
      postgrestVersion: "14",
      defaultSchema: "app",
    });

    expect(custom).toContain(
      'type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "app">]',
    );
    expect(base).toContain(
      'type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]',
    );
  });
});
