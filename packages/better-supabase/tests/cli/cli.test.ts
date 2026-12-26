import { cp, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { BetterSupabaseConfig } from "../../src/config/index.ts";

import {
  buildContract,
  serializeContract,
} from "../../src/cli/contract/document.ts";
import { run } from "../../src/cli/core/run.ts";
import { buildModel } from "../../src/cli/gen/model.ts";
import {
  parseCheckNotNull,
  parseCheckUnion,
} from "../../src/cli/gen/shared.ts";
import { resolveConfig } from "../../src/config/index.ts";
import {
  stubProvider,
  withProvider,
} from "../fixtures/authorization-provider.ts";
import { libraryFixture, snapshotPath } from "./fixtures/library.ts";
import { getFixtureSnapshot, renderFixtures } from "./fixtures/render.ts";

const fixtures = fileURLToPath(libraryFixture(""));

describe("parseCheckUnion", () => {
  it("reads ANY(ARRAY[...]) constraints", () => {
    expect(
      parseCheckUnion(
        "CHECK ((status = ANY (ARRAY['lead'::text, 'active'::text, 'archived'::text])))",
      ),
    ).toEqual({ column: "status", values: ["lead", "active", "archived"] });
  });

  it("reads OR chains and unescapes quotes", () => {
    expect(
      parseCheckUnion("CHECK (((kind = 'it''s'::text) OR (kind = 'b'::text)))"),
    ).toEqual({ column: "kind", values: ["it's", "b"] });
  });

  it("ignores constraints that are not unions", () => {
    expect(parseCheckUnion("CHECK ((length(name) > 2))")).toBeUndefined();
    expect(
      parseCheckUnion("CHECK (((a = 'x'::text) OR (b = 'y'::text)))"),
    ).toBeUndefined();
  });
});

describe("parseCheckNotNull", () => {
  it.each<[string, string, string[]]>([
    ["one column", "CHECK ((slug IS NOT NULL))", ["slug"]],
    [
      "a top-level AND",
      "CHECK (((a IS NOT NULL) AND (b IS NOT NULL) AND (c > 0)))",
      ["a", "b"],
    ],
    ["a quoted name", 'CHECK (("Weird ""x""" IS NOT NULL))', ['Weird "x"']],
    ["an OR", "CHECK (((a IS NOT NULL) OR (b IS NOT NULL)))", []],
    ["a NOT", "CHECK ((NOT (a IS NOT NULL)))", []],
    [
      "an AND under an OR",
      "CHECK ((((a IS NOT NULL) AND (b IS NOT NULL)) OR (c IS NULL)))",
      [],
    ],
    ["a CASE", "CHECK ((CASE WHEN a THEN (b IS NOT NULL) ELSE true END))", []],
    ["a comparison", "CHECK (((a IS NOT NULL) = true))", []],
    ["a NOT VALID constraint", "CHECK ((slug IS NOT NULL)) NOT VALID", []],
    ["a string with AND in it", "CHECK ((note <> 'x AND y'))", []],
    ["something else", "UNIQUE (a)", []],
  ])("reads %s", (_name, definition, columns) => {
    expect(parseCheckNotNull(definition)).toEqual(columns);
  });
});

describe("fixtures", () => {
  // Renders every fixture: 16.6 s on a loaded CI shard.
  it("are in sync with the generator", { timeout: 60_000 }, async () => {
    for (const file of await renderFixtures()) {
      expect({
        path: file.path,
        contents: await readFile(file.path, "utf-8"),
      }).toEqual(file);
    }
  });
});

describe("relations", () => {
  it("names a composite tenant foreign key after its own column", async () => {
    const model = buildModel(
      await getFixtureSnapshot(),
      resolveConfig({ gen: { casing: "camel" } }, fixtures),
    );

    const relation = (table: string, name: string) =>
      model.tables
        .find((entry) => entry.key === table)
        ?.relations.find((entry) => entry.name === name)?.meta;

    expect(relation("customers", "primaryContact")).toMatchObject({
      table: "contacts",
      columns: ["primaryContactId", "organizationId"],
      references: ["id", "organizationId"],
    });
    expect(relation("locations", "customer")).toMatchObject({
      columns: ["customerId", "organizationId"],
    });
    expect(relation("customerTags", "tag")).toMatchObject({
      columns: ["tagId", "organizationId"],
    });
  });
});

describe("relations.nullableUnderRls", () => {
  const relation = async (nullableUnderRls: boolean, name: string) =>
    buildModel(
      await getFixtureSnapshot(),
      resolveConfig(
        { gen: { casing: "camel", relations: { nullableUnderRls } } },
        fixtures,
      ),
    )
      .tables.find((table) => table.key === "notes")
      ?.relations.find((entry) => entry.name === name)?.meta.nullable;

  it("types a to-one relation to a table with RLS as nullable", async () => {
    expect(await relation(false, "customer")).toBe(false);
    expect(await relation(true, "customer")).toBe(true);
  });
});

describe("relation names", () => {
  const withSimpleKeys = async (keys: readonly string[]) => {
    const fixture = await getFixtureSnapshot();

    const simple = (name: string) => ({
      foreign_key_name: name,
      schema: "public",
      relation: "locations",
      columns: ["customer_id"],
      referenced_schema: "public",
      referenced_relation: "customers",
      referenced_columns: ["id"],
      is_one_to_one: false,
    });

    const snapshot = {
      ...fixture,
      generator: {
        ...fixture.generator,
        relationships: [
          ...fixture.generator.relationships,
          ...keys.map(simple),
        ],
      },
      extras: {
        ...fixture.extras,
        tables: fixture.extras.tables.map((table) =>
          table.name === "locations"
            ? {
                ...table,
                foreignKeys: [
                  ...table.foreignKeys,
                  ...keys.map((name) => ({
                    name,
                    onDelete: "cascade" as const,
                    onUpdate: "no action" as const,
                  })),
                ],
              }
            : table,
        ),
      },
    };

    const model = buildModel(
      snapshot,
      resolveConfig({ gen: { casing: "camel" } }, fixtures),
    );

    return (table: string) =>
      model.tables
        .find((entry) => entry.key === table)
        ?.relations.filter((entry) => entry.meta.table !== "organizations")
        .map((entry) => entry.name)
        .toSorted();
  };

  it("keeps one name when a composite key starts with the single-column key", async () => {
    const names = await withSimpleKeys(["locations_customer_only_fkey"]);

    expect(names("locations")).toEqual(["customer"]);
    expect(names("customers")).not.toEqual(
      expect.arrayContaining(["locationsByCustomerOrganization"]),
    );
  });

  it("falls back to the constraint name when two single-column keys match", async () => {
    const names = await withSimpleKeys([
      "locations_customer_only_fkey",
      "locations_customer_again_fkey",
    ]);

    expect(names("locations")).toEqual([
      "customerByLocationsCustomerAgainFkey",
      "customerByLocationsCustomerOnlyFkey",
    ]);
  });
});

describe("storagePaths", () => {
  const model = async (config: BetterSupabaseConfig) =>
    buildModel(await getFixtureSnapshot(), resolveConfig(config, fixtures));

  const logo = (built: Awaited<ReturnType<typeof model>>) =>
    built.tables
      .find((table) => table.key === "customers")
      ?.columns.find((column) => column.db === "logo_path");

  it("types a column with the bucket id from a buckets key or a raw id", async () => {
    const byKey = await model({
      database: {
        buckets: { customerLogos: { path: "{organizationId}/{file}" } },
      },
      gen: { storagePaths: { "public.customers.logo_path": "customerLogos" } },
    });

    expect(logo(byKey)).toMatchObject({
      storage: "customer-logos",
      tsType: 'StoragePath<"customer-logos">',
    });
    expect(byKey.meta.tables["customers"]?.columns["logo_path"]?.storage).toBe(
      "customer-logos",
    );

    const byId = await model({
      gen: { storagePaths: { "customers.logo_path": "logos" } },
    });

    expect(logo(byId)?.tsType).toBe('StoragePath<"logos">');
  });

  it("rejects unknown and non-text columns", async () => {
    await expect(
      model({ gen: { storagePaths: { "customers.logo_url": "logos" } } }),
    ).rejects.toThrow('storagePaths["customers.logo_url"]: no such column');
    await expect(
      model({ gen: { storagePaths: { "customers.metadata": "logos" } } }),
    ).rejects.toThrow("is jsonb, not a text column");
  });
});

describe("function results", () => {
  const model = async (config: BetterSupabaseConfig) =>
    buildModel(await getFixtureSnapshot(), resolveConfig(config, fixtures));

  const fn = (built: Awaited<ReturnType<typeof model>>, name: string) =>
    built.functions.find((entry) => entry.key === name);

  it("types table rows with the model row and records in the casing", async () => {
    const camel = await model({ gen: { casing: "camel" } });

    expect(fn(camel, "customers_by_status")).toMatchObject({
      returns: `(Models["customers"]['Row'])[]`,
      meta: { result: { table: "customers" } },
    });
    expect(fn(camel, "customer_note_counts")).toMatchObject({
      returns:
        '{ "customerId": string | null; "lastNoteAt": string | null; "noteCount": string | null }[]',
      meta: {
        result: {
          columns: [
            { db: "customer_id", name: "customerId" },
            { db: "last_note_at", name: "lastNoteAt" },
            { db: "note_count", name: "noteCount", codec: "string" },
          ],
        },
      },
    });
  });

  it("records codecs and leaves results decoding wouldn't change out of the metadata", async () => {
    const snake = await model({
      gen: { casing: "snake", codecs: { int8: "number" } },
    });

    expect(fn(snake, "customers_by_status")?.meta.result).toBeUndefined();
    expect(fn(snake, "customer_note_counts")?.meta.result).toBeUndefined();

    const coded = await model({
      gen: {
        casing: "snake",
        codecs: { timestamptz: "instant", int8: "bigint" },
      },
    });

    expect(fn(coded, "customer_note_counts")).toMatchObject({
      returns:
        '{ "customer_id": string | null; "last_note_at": Temporal.Instant | null; "note_count": bigint | null }[]',
      meta: {
        result: {
          columns: [
            { db: "customer_id" },
            { db: "last_note_at", codec: "instant" },
            { db: "note_count", codec: "bigint" },
          ],
        },
      },
    });
    expect(fn(coded, "customers_by_status")?.meta.result).toEqual({
      table: "customers",
    });
  });
});

describe("function result nullability", () => {
  const withScalars = async (
    config: BetterSupabaseConfig = {},
    functionComments?: Record<string, string>,
  ) => {
    const fixture = await getFixtureSnapshot();

    const template = fixture.generator.functions.find(
      (fn) => fn.name === "rs_workspace_summary",
    )!;

    const customers = fixture.generator.tables.find(
      (table) => table.schema === "public" && table.name === "customers",
    )!;

    const scalar = (
      name: string,
      returnType: string,
      fields: Partial<typeof template> = {},
    ) => ({
      ...template,
      id: template.id + name.length * 1000,
      name,
      args: [],
      identity_argument_types: "",
      return_type: returnType,
      return_type_id: -1,
      return_type_relation_id: null,
      is_set_returning_function: false,
      ...fields,
    });

    const snapshot = {
      ...fixture,
      extras: functionComments
        ? { ...fixture.extras, functionComments }
        : fixture.extras,
      generator: {
        ...fixture.generator,
        functions: [
          ...fixture.generator.functions,
          scalar("open_count", "int4"),
          scalar("tag_names", "text", { is_set_returning_function: true }),
          scalar("touch", "void"),
          scalar("customer_row", "customers", {
            return_type_relation_id: customers.id,
          }),
        ],
      },
    };

    const model = buildModel(snapshot, resolveConfig(config, fixtures));

    return (name: string) =>
      model.functions.find((entry) => entry.key === name)?.returns;
  };

  it("types results as nullable by default", async () => {
    const returns = await withScalars();

    expect(returns("open_count")).toBe("number | null");
    expect(returns("tag_names")).toBe("(string | null)[]");
    expect(returns("touch")).toBe("undefined");
    expect(returns("customer_row")).toBe(`Models["customers"]['Row'] | null`);
    expect(returns("customers_by_status")).toBe(
      `(Models["customers"]['Row'])[]`,
    );
  });

  it("drops null where the config says a result is never null", async () => {
    const returns = await withScalars({
      gen: {
        functions: {
          open_count: { notNull: true },
          customer_note_counts: { notNull: ["customer_id", "note_count"] },
        },
      },
    });

    expect(returns("open_count")).toBe("number");
    expect(returns("customer_note_counts")).toBe(
      '{ "customer_id": string; "last_note_at": string | null; "note_count": string }[]',
    );
    await expect(
      withScalars({ gen: { functions: { nope: { notNull: true } } } }),
    ).rejects.toThrow('functions.nope: no function "nope" in public');
    await expect(
      withScalars({
        gen: { functions: { customer_note_counts: { notNull: ["missing"] } } },
      }),
    ).rejects.toThrow(
      'functions.customer_note_counts.notNull: "missing" is not a column the function returns',
    );
  });

  it("types a function result from the config returns option", async () => {
    const returns = await withScalars({
      gen: {
        functions: {
          open_count: { returns: { type: "{ open: number }" } },
          customer_row: { returns: { import: "./types.ts#CustomerSummary" } },
          tag_names: { returns: { schema: "./schemas.ts#tagNames" } },
        },
      },
    });

    expect(returns("open_count")).toBe("{ open: number }");
    expect(returns("customer_row")).toBe("CustomerSummary");
    expect(returns("tag_names")).toBe(
      "StandardSchemaV1.InferOutput<typeof tagNames>",
    );
    await expect(
      withScalars({
        gen: { functions: { open_count: { returns: { import: "nope" } } } },
      }),
    ).rejects.toThrow("functions.open_count.returns.import must look like");
    await expect(
      withScalars({
        gen: { functions: { open_count: { returns: { schema: "nope" } } } },
      }),
    ).rejects.toThrow("functions.open_count.returns.schema must look like");
  });

  it("types a result from the @bsb returns tag and refuses a malformed one", async () => {
    const tagged = await withScalars(
      {},
      { "public.open_count()": "@bsb returns=./totals.ts#openCount" },
    );

    expect(tagged("open_count")).toBe(
      "StandardSchemaV1.InferOutput<typeof openCount>",
    );

    await expect(
      withScalars({}, { "public.open_count()": "@bsb returns=totals" }),
    ).rejects.toThrow("@bsb returns on public.open_count must look like");
  });

  it("reads @notNull from the function comment, and the config wins", async () => {
    const tagged = {
      "public.open_count()": "Open tickets. @notNull",
      "public.customer_note_counts(p_customer_ids uuid[])":
        "@notNull(customer_id, note_count)",
    };

    const returns = await withScalars({}, tagged);

    expect(returns("open_count")).toBe("number");
    expect(returns("customer_note_counts")).toBe(
      '{ "customer_id": string; "last_note_at": string | null; "note_count": string }[]',
    );

    const configured = await withScalars(
      {
        gen: {
          functions: { customer_note_counts: { notNull: ["customer_id"] } },
        },
      },
      tagged,
    );

    expect(configured("customer_note_counts")).toBe(
      '{ "customer_id": string; "last_note_at": string | null; "note_count": string | null }[]',
    );
    await expect(
      withScalars(
        {},
        {
          "public.customer_note_counts(p_customer_ids uuid[])":
            "@notNull(nope)",
        },
      ),
    ).rejects.toThrow(
      'the @notNull tag on public.customer_note_counts: "nope" is not a column the function returns',
    );
  });

  it("types a returns table column of a NOT NULL domain as non-null", async () => {
    const fixture = await getFixtureSnapshot();
    const domainId = 9_999_001;
    const uuid = fixture.generator.types.find((type) => type.name === "uuid")!;

    const snapshot = {
      ...fixture,
      extras: {
        ...fixture.extras,
        domains: [{ schema: "public", name: "customer_ref", notNull: true }],
      },
      generator: {
        ...fixture.generator,
        types: [
          ...fixture.generator.types,
          {
            id: domainId,
            name: "customer_ref",
            schema: "public",
            format: "customer_ref",
            enums: [],
            attributes: [],
            comment: null,
            type_relation_id: null,
            base_type_id: uuid.id,
          },
        ],
        functions: fixture.generator.functions.map((fn) =>
          fn.name === "customer_note_counts"
            ? {
                ...fn,
                args: fn.args.map((arg) =>
                  arg.name === "customer_id"
                    ? { ...arg, type_id: domainId }
                    : arg,
                ),
              }
            : fn,
        ),
      },
    };

    const model = buildModel(snapshot, resolveConfig({}, fixtures));

    const returns = model.functions.find(
      (entry) => entry.key === "customer_note_counts",
    )?.returns;

    expect(returns).toBe(
      '{ "customer_id": string; "last_note_at": string | null; "note_count": string | null }[]',
    );
  });

  it("names returns table functions with nullable columns and no notNull promise", async () => {
    const fixture = await getFixtureSnapshot();

    const notice = (config: BetterSupabaseConfig) =>
      buildModel(fixture, resolveConfig(config, fixtures)).notices.find(
        (line) => line.includes("@notNull"),
      );

    expect(notice({})).toMatch(/customer_note_counts/u);
    expect(
      notice({ gen: { functions: { customer_note_counts: { notNull: [] } } } }),
    ).not.toMatch(/customer_note_counts/u);
  });
});

describe("CHECK not null", () => {
  it("narrows the column in the row, insert and update shapes", async () => {
    const fixture = await getFixtureSnapshot();

    const snapshot = {
      ...fixture,
      extras: {
        ...fixture.extras,
        tables: fixture.extras.tables.map((table) =>
          table.schema === "public" && table.name === "customers"
            ? {
                ...table,
                checks: [
                  ...table.checks,
                  {
                    name: "customers_kvk_present",
                    definition: "CHECK ((kvk IS NOT NULL))",
                  },
                  {
                    name: "customers_contact_or_logo",
                    definition:
                      "CHECK (((primary_contact_id IS NOT NULL) OR (logo_path IS NOT NULL)))",
                  },
                ],
              }
            : table,
        ),
      },
    };

    const model = buildModel(snapshot, resolveConfig({}, fixtures));

    const column = (name: string) =>
      model.tables
        .find((table) => table.key === "customers")
        ?.columns.find((entry) => entry.db === name);

    expect(column("kvk")).toMatchObject({ nullable: false, optional: false });
    expect(column("primary_contact_id")).toMatchObject({
      nullable: true,
      optional: true,
    });
    expect(
      model.meta.tables["customers"]?.columns["kvk"]?.nullable,
    ).toBeUndefined();
  });

  const customersWith = async (
    change: (table: Record<string, unknown>) => Record<string, unknown>,
    config: BetterSupabaseConfig = {},
  ) => {
    const fixture = await getFixtureSnapshot();

    const snapshot = {
      ...fixture,
      extras: {
        ...fixture.extras,
        tables: fixture.extras.tables.map((table) =>
          table.schema === "public" && table.name === "customers"
            ? change({
                ...table,
                checks: [
                  ...table.checks,
                  {
                    name: "customers_kvk_present",
                    definition: "CHECK ((kvk IS NOT NULL))",
                  },
                ],
              })
            : table,
        ),
      },
    };

    // SAFETY: change only adds catalog fields the snapshot type has.
    const model = buildModel(
      snapshot as typeof fixture,
      resolveConfig(config, fixtures),
    );

    return (name: string) => ({
      column: model.tables
        .find((table) => table.key === "customers")
        ?.columns.find((entry) => entry.db === name),
      meta: model.meta.tables["customers"]?.columns[name],
    });
  };

  it("keeps the column optional on insert when a before insert trigger can fill it", async () => {
    const trigger = (timing: string, events: string[], level = "row") => ({
      name: "fill",
      timing,
      events,
      level,
      function: "public.fill",
    });

    const filled = await customersWith((table) => ({
      ...table,
      triggers: [trigger("before", ["insert", "update"])],
    }));

    expect(filled("kvk").column).toMatchObject({
      nullable: false,
      optional: true,
    });
    expect(filled("kvk").meta).toMatchObject({ hasDefault: true });
    expect(filled("kvk").meta).not.toHaveProperty("nullable");

    for (const triggers of [
      [trigger("after", ["insert"])],
      [trigger("before", ["update"])],
      [trigger("before", ["insert"], "statement")],
    ]) {
      const unfilled = await customersWith((table) => ({ ...table, triggers }));

      expect(unfilled("kvk").column).toMatchObject({ optional: false });
    }
  });

  it("reads which columns a before insert trigger's body assigns", async () => {
    const withFills = (fills: string[]) =>
      customersWith((table) => ({
        ...table,
        triggers: [
          {
            name: "fill",
            timing: "before",
            events: ["insert"],
            level: "row",
            function: "public.fill",
            fills,
          },
        ],
      }));

    const assigns = await withFills(["kvk"]);

    expect(assigns("kvk").column).toMatchObject({ optional: true });

    const validates = await withFills([]);

    expect(validates("kvk").column).toMatchObject({
      nullable: false,
      optional: false,
    });
  });

  it("makes insertOptional columns optional on insert", async () => {
    const listed = await customersWith((table) => table, {
      gen: { tables: { customers: { insertOptional: ["kvk", "name"] } } },
    });

    expect(listed("kvk").column).toMatchObject({
      nullable: false,
      optional: true,
    });
    expect(listed("name").column).toMatchObject({ optional: true });
    expect(listed("name").meta?.hasDefault).toBe(true);
    await expect(
      customersWith((table) => table, {
        gen: { tables: { customers: { insertOptional: ["nope"] } } },
      }),
    ).rejects.toThrow(
      'tables.customers.insertOptional: "nope" is not a column of public.customers',
    );
  });

  it("makes numbering columns optional on insert", async () => {
    const numbered = (mode: "managed" | "custom") =>
      customersWith((table) => table, {
        blocks: {
          numbering: {
            ownership: mode,
            options: {
              entities: {
                customer: {
                  period: "none",
                  format: "C-{n}",
                  table: "customers",
                  column: "kvk",
                  sequenceColumn: "name",
                },
              },
            },
          },
        },
      });

    const managed = await numbered("managed");

    expect(managed("kvk").column).toMatchObject({
      nullable: false,
      optional: true,
    });
    expect(managed("kvk").meta?.hasDefault).toBe(true);
    expect(managed("name").column).toMatchObject({ optional: true });
    expect((await numbered("custom"))("kvk").column).toMatchObject({
      optional: false,
    });
  });
});

describe("contract file", () => {
  it("writes one line per table and function and parses back to the metadata", async () => {
    const model = buildModel(
      await getFixtureSnapshot(),
      resolveConfig({ gen: { casing: "camel" } }, fixtures),
    );

    const body = serializeContract(
      buildContract(model.meta, { hash: "sha256:0", objects: {} }),
    );

    expect(JSON.parse(body)).toHaveProperty(
      "schema",
      JSON.parse(JSON.stringify(model.meta)),
    );

    const lines = body.split("\n");

    expect(
      lines.filter((line) => line.startsWith('      "customers": {')),
    ).toHaveLength(1);
    expect(lines.length).toBeLessThan(
      Object.keys(model.meta.tables).length +
        Object.keys(model.meta.functions).length +
        Object.keys(model.meta.enums).length +
        20,
    );
  });
});

describe("function arguments", () => {
  it("accept null, and stay optional when they have a default", async () => {
    const snake = (await renderFixtures()).find((file) =>
      file.path.endsWith("/generated.ts"),
    );

    expect(snake?.contents).toContain("p_limit?: number | null | undefined;");
    expect(snake?.contents).toContain("p_status: string | null;");
  });
});

describe("extension flags", () => {
  it("rejects a soft-delete column that is not a timestamp", async () => {
    const config = resolveConfig(
      { blocks: { trash: { options: { deletedAt: "name" } } } },
      fixtures,
    );

    const snapshot = await getFixtureSnapshot();

    expect(() => buildModel(snapshot, config)).toThrow(
      "blocks.trash.options.deletedAt: public.customers.name is text, but the trash extension writes a timestamp",
    );
  });

  const flagsOf = async (config: BetterSupabaseConfig, key: string) =>
    buildModel(
      await getFixtureSnapshot(),
      resolveConfig(config, fixtures),
    ).tables.find((table) => table.key === key)?.meta.flags;

  it("takes the soft-delete column from the subject's deletedAt", async () => {
    const recordTypes = {
      customer: { table: "customers", deletedAt: "archived_at" },
    };

    expect(await flagsOf({ recordTypes }, "customers")).toMatchObject({
      softDelete: "archived_at",
    });
    expect(
      await flagsOf(
        {
          recordTypes,
          blocks: { trash: { options: { deletedAt: "created_at" } } },
        },
        "customers",
      ),
    ).toMatchObject({ softDelete: "archived_at" });
    expect(
      await flagsOf(
        {
          recordTypes: {
            customer: { table: "customers", deletedAt: "gone_at" },
          },
          blocks: { trash: { options: { deletedAt: "archived_at" } } },
        },
        "customers",
      ),
    ).toMatchObject({ softDelete: "archived_at" });
  });

  it("rejects a subject deletedAt that is not a timestamp", async () => {
    const config = resolveConfig(
      { recordTypes: { customer: { table: "customers", deletedAt: "name" } } },
      fixtures,
    );

    const snapshot = await getFixtureSnapshot();

    expect(() => buildModel(snapshot, config)).toThrow(
      "subjects.customer.deletedAt: public.customers.name is text, but the trash extension writes a timestamp",
    );
  });
});

describe("codecs", () => {
  const createdAt = async (config: BetterSupabaseConfig) =>
    buildModel(await getFixtureSnapshot(), resolveConfig(config, fixtures))
      .tables.find((table) => table.key === "customers")
      ?.columns.find((column) => column.db === "created_at");

  it("types timestamptz columns as Temporal.Instant with the instant codec", async () => {
    expect(
      await createdAt({ gen: { codecs: { timestamptz: "instant" } } }),
    ).toMatchObject({ codec: "instant", tsType: "Temporal.Instant" });
    expect(await createdAt({})).toMatchObject({
      codec: undefined,
      tsType: "string",
    });
  });

  it("keeps timestamptz columns as strings with the utc codec", async () => {
    expect(
      await createdAt({ gen: { codecs: { timestamptz: "utc" } } }),
    ).toMatchObject({ codec: "utcString", tsType: "string" });
  });
});

describe("config JSON Schema", () => {
  it("describes every config key", async () => {
    const schema = JSON.parse(
      await readFile(
        new URL(import.meta.resolve("better-supabase/schemas/config-v1.json")),
        "utf-8",
      ),
    ) as { properties: Record<string, unknown> };

    const keys: Record<keyof BetterSupabaseConfig, true> = {
      $schema: true,
      preset: true,
      database: true,
      auth: true,
      gen: true,
      api: true,
      tooling: true,
      recordTypes: true,
      shares: true,
      blocks: true,
      adapters: true,
      $env: true,
      $development: true,
      $production: true,
      $test: true,
      $ci: true,
    };

    expect(Object.keys(schema.properties).toSorted()).toEqual(
      Object.keys(keys).toSorted(),
    );
  });
});

describe("gen", () => {
  let dir: string;

  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "better-supabase-"));
    await cp(snapshotPath, join(dir, "snapshot.json"));
    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({ gen: { casing: "camel", file: "src/db/generated.ts" } }),
    );
  });

  afterEach(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it("writes, reports no changes, then detects drift with --check", async () => {
    const first = await run([
      "gen",
      "--snapshot",
      "snapshot.json",
      "--cwd",
      dir,
    ]);

    expect(first.code).toBe(0);
    expect(first.stdout).toContain("src/db/generated.ts");

    const generated = await readFile(join(dir, "src/db/generated.ts"), "utf-8");

    expect(generated).toContain('from "better-supabase"');
    expect(generated).toContain("customerTags");

    const again = await run([
      "gen",
      "--snapshot",
      "snapshot.json",
      "--cwd",
      dir,
    ]);

    expect(again.stdout).toContain("No changes");

    const check = await run([
      "gen",
      "--check",
      "--snapshot",
      "snapshot.json",
      "--cwd",
      dir,
    ]);

    expect(check.code).toBe(0);

    await writeFile(
      join(dir, "src/db/generated.ts"),
      `${generated}// edited\n`,
    );

    const drift = await run([
      "gen",
      "--check",
      "--snapshot",
      "snapshot.json",
      "--cwd",
      dir,
    ]);

    expect(drift.code).toBe(1);
    expect(drift.stderr).toContain("out of date");
  });

  it("writes database.types.ts next to the main module", async () => {
    await run(["gen", "--snapshot", "snapshot.json", "--cwd", dir]);

    const types = await readFile(
      join(dir, "src/db/database.types.ts"),
      "utf-8",
    );

    expect(types).toContain("export type Database = {");
    expect(types).toContain('PostgrestVersion: "13"');
  });

  it("emits realtime table metadata and rejects unknown tables", async () => {
    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({
        gen: { casing: "camel", file: "src/db/generated.ts" },
        auth: { tenant: { column: "organization_id" } },
        database: {
          realtime: {
            tables: ["customers", "public.tags", "organizations"],
            users: { "public.tags": "organization_id" },
          },
        },
      }),
    );

    expect(
      (await run(["gen", "--snapshot", "snapshot.json", "--cwd", dir])).code,
    ).toBe(0);

    const generated = await readFile(
      join(dir, "src/db/contract.json"),
      "utf-8",
    );

    expect(generated).toMatch(
      /"realtime": \{\s+"customers": \{"tenant":"organizationId"\},\s+"tags": \{"user":"organizationId"\},\s+"organizations": \{\}/,
    );

    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({ database: { realtime: { tables: ["nope"] } } }),
    );

    const failed = await run([
      "gen",
      "--snapshot",
      "snapshot.json",
      "--cwd",
      dir,
    ]);

    expect(failed.code).not.toBe(0);
    expect(failed.stderr).toContain('realtime.tables: unknown table "nope"');

    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({
        database: {
          realtime: { tables: ["customers"], users: { customers: "nope" } },
        },
      }),
    );

    const noColumn = await run([
      "gen",
      "--snapshot",
      "snapshot.json",
      "--cwd",
      dir,
    ]);

    expect(noColumn.code).not.toBe(0);
    expect(noColumn.stderr).toContain(
      'realtime.users: "customers" has no column "nope"',
    );
  });

  it("refuses bucket policies with keys the provider doesn't answer for completely", async () => {
    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({
        gen: { file: "src/db/generated.ts" },
        auth: {
          authorization: withProvider({
            permissions: [
              { key: "docs.read", sqlComplete: false },
              { key: "docs.write" },
            ],
          }),
        },
        database: {
          buckets: {
            docs: {
              path: "{organizationId}/{file}",
              policy: {
                access: { read: "docs.read", write: "docs.write" },
                scope: "organization",
                sql: {
                  idsWith: stubProvider.functions.idsWith,
                  isPlatform: stubProvider.functions.isPlatform,
                },
              },
            },
          },
        },
      }),
    );

    const refused = await run([
      "gen",
      "--snapshot",
      "snapshot.json",
      "--cwd",
      dir,
    ]);

    expect(refused.code).toBe(1);
    expect(refused.stderr).toContain(
      `buckets.docs: "docs.read" has conditions the authorization provider (stub)'s SQL functions don't check (sqlComplete: false)`,
    );
    expect(refused.stderr).toContain(
      'buckets.docs: "docs.write" has no sqlComplete flag in authorization.permissions',
    );
  });

  it("rejects an unknown introspect --kind", async () => {
    const result = await run([
      "gen",
      "--save-snapshot",
      "--kind",
      "nope",
      "--cwd",
      dir,
    ]);

    expect(result.code).toBe(2);
  });

  it("prints help and version", async () => {
    const help = (await run(["--help"])).stdout;

    expect(help).toContain("Usage: better-supabase <command> [options]");

    for (const command of ["init", "add", "upgrade", "gen", "doctor"]) {
      expect(help).toMatch(new RegExp(`^ +${command} +\\S`, "m"));
    }

    expect((await run(["--version"])).stdout).toMatch(/\d+\.\d+\.\d+/);
  });
});

describe("sql", () => {
  let dir: string;

  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "better-supabase-"));
    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({ blocks: ["invitations"] }),
    );
  });

  afterEach(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it("adds modules with their dependencies and lists them in the config", async () => {
    const added = await run(["add", "queue", "pgtap", "--cwd", dir]);

    expect(added.code).toBe(0);
    expect(added.stdout).toMatch(
      /Created supabase\/schemas\/900_better_supabase_\d{3}_queue\.sql/,
    );
    expect(added.stdout).toContain(
      "supabase/tests/000_better_supabase_pgtap.test.sql",
    );
    expect(added.stdout).toContain(
      "Added queue, pgtap, housekeeping to blocks in better-supabase.config.json.",
    );
    expect(
      JSON.parse(
        await readFile(join(dir, "better-supabase.config.json"), "utf-8"),
      ),
    ).toEqual({ blocks: ["invitations", "queue", "pgtap", "housekeeping"] });

    const list = await run(["blocks", "list", "--installed", "--cwd", dir]);

    expect(list.stdout).not.toMatch(/○ jobs/);
    expect(list.stdout).toMatch(/^ {2}audit/m);
  });

  it("names module files that schema_paths misses", async () => {
    await mkdir(join(dir, "supabase"), { recursive: true });
    await writeFile(
      join(dir, "supabase/config.toml"),
      '[db.migrations]\nschema_paths = [\n  "./schemas/010_app.sql",\n]\n',
    );
    const added = await run(["add", "audit", "--cwd", dir]);

    expect(added.stdout).toContain("no entry matches these files");
    expect(added.stdout).toMatch(
      /^ {2}"\.\/schemas\/900_better_supabase_\d{3}_audit\.sql",$/m,
    );

    await writeFile(
      join(dir, "supabase/config.toml"),
      '[db.migrations]\nschema_paths = ["./schemas/9*.sql"]\n',
    );
    const listed = await run(["add", "audit", "--cwd", dir]);

    expect(listed.stdout).not.toContain("no entry matches");
    expect(listed.stderr).toMatch(
      /^Next steps:\n {2}supabase db diff -f better_supabase_module {2}creates a migration/m,
    );
  });

  it("names the pg-delta sync and skips the schema_paths note under pg-delta", async () => {
    await mkdir(join(dir, "supabase"), { recursive: true });
    await writeFile(
      join(dir, "supabase/config.toml"),
      '[db.migrations]\nschema_paths = ["./schemas/010_app.sql"]\n\n[experimental.pgdelta]\nenabled = true\n',
    );
    const added = await run(["add", "audit", "--cwd", dir]);

    expect(added.stdout).not.toContain("no entry matches");
    expect(added.stderr).toContain(
      "supabase db schema declarative sync -f better_supabase_module",
    );
  });

  it("syncs blocks and detects stale files with --check", async () => {
    expect((await run(["upgrade", "--check", "--cwd", dir])).code).toBe(1);

    const sync = await run(["upgrade", "--cwd", dir]);

    expect(sync.stdout).toContain("memberships");
    expect(sync.stdout).toContain("invitations");

    const pending = await run(["upgrade", "--check", "--cwd", dir]);

    expect(pending.code).toBe(1);
    expect(pending.stderr).toContain("in no data migration");
    expect((await run(["add", "--adopt", "--cwd", dir])).code).toBe(0);
    expect((await run(["upgrade", "--check", "--cwd", dir])).code).toBe(0);

    const list = await run(["blocks", "list", "--installed", "--cwd", dir]);

    expect(list.stdout).toMatch(/● invitations/);
    expect(list.stdout).toMatch(/○ memberships/);
  });

  it("stops before writing the tenant module when the provider's hook owns memberships", async () => {
    await writeFile(
      join(dir, "better-supabase.config.json"),
      JSON.stringify({
        blocks: ["invitations"],
        auth: { authorization: stubProvider },
      }),
    );
    const stopped = await run(["add", "memberships", "--cwd", dir]);

    expect(stopped.code).toBe(1);
    expect(stopped.stderr).toContain(
      "The access token hook of the authorization provider (stub) writes the memberships claim.",
    );
    expect(stopped.stderr).toContain("memberships would add a second source");
    expect(
      (await run(["blocks", "list", "--installed", "--cwd", dir])).stdout,
    ).toMatch(/^ {2}memberships/m);
    expect((await run(["add", "audit", "--cwd", dir])).code).toBe(0);

    const forced = await run([
      "add",
      "memberships",
      "--allow-hook-overlap",
      "--cwd",
      dir,
    ]);

    expect(forced.code).toBe(0);
    expect(forced.stdout).toMatch(/900_better_supabase_\d{3}_memberships\.sql/);
  });

  it("writes entitlements on the provider's member functions", async () => {
    const config = (
      authorization: unknown,
      memberships?: "tenant" | "provider",
    ) =>
      writeFile(
        join(dir, "better-supabase.config.json"),
        JSON.stringify({
          auth: {
            authorization,
            entitlements: {
              customer: "organizations.stripe_customer_id",
              ...(memberships ? { memberships } : {}),
            },
          },
        }),
      );

    await config(stubProvider);
    const added = await run(["add", "entitlements", "--cwd", dir]);

    expect(added.code).toBe(0);
    expect(added.stdout).not.toContain("came along as a dependency");

    const path =
      /supabase\/schemas\/900_better_supabase_\d{3}_entitlements\.sql/.exec(
        added.stdout,
      )![0];

    expect(await readFile(join(dir, path), "utf-8")).toContain(
      "authz.member_organization_ids_for(feature_claims.user_id)",
    );

    await config(withProvider({ tenantScope: "team" }));
    const invalid = await run(["add", "entitlements", "--cwd", dir]);

    expect(invalid.code).toBe(2);
    expect(invalid.stderr).toContain('tenantScope "team" is not a scope');

    await config(stubProvider, "tenant");

    const tenant = await run([
      "add",
      "entitlements",
      "--allow-hook-overlap",
      "--cwd",
      dir,
    ]);

    expect(tenant.stdout).toContain("memberships came along as a dependency");
  });

  it("prints a module and rejects unknown ones", async () => {
    const print = await run(["blocks", "view", "--sql", "audit", "--cwd", dir]);

    expect(print.stdout).toContain('"better_supabase"."audit_events"');
    expect((await run(["add", "nope", "--cwd", dir])).code).toBe(2);
    expect(
      (await run(["add", "--dry-run", "audit", "--cwd", dir])).stdout,
    ).toContain("Would create");
  });
});
