import { describe, expect, it } from "vitest";

import type { ResolveInput } from "../../../src/config/index.ts";
import type { Snapshot } from "../../../src/config/snapshot.ts";

import { emitModule } from "../../../src/cli/gen/emit.ts";
import { buildModel } from "../../../src/cli/gen/model.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { libraryFixture } from "../fixtures/library.ts";
import { getFixtureSnapshot } from "../fixtures/render.ts";

const root = libraryFixture("").pathname;
const BOTH = ["public", "better_supabase"];

type Generator = Snapshot["generator"];

type Edit = (generator: Generator) => Partial<Generator>;

async function model(
  edit: Edit,
  config: ResolveInput = {},
  extras: Partial<Snapshot["extras"]> = {},
) {
  const fixture = await getFixtureSnapshot();

  const snapshot: Snapshot = {
    ...fixture,
    generator: { ...fixture.generator, ...edit(fixture.generator) },
    extras: { ...fixture.extras, ...extras },
  };

  return buildModel(
    snapshot,
    resolveConfig({ ...config, gen: { casing: "camel", ...config.gen } }, root),
  );
}

const tableNamed = (generator: Generator, name: string) =>
  generator.tables.find(
    (table) => table.schema === "public" && table.name === name,
  )!;

/** A copy of `public.<name>` and its columns under another schema or name. */
const copyTable =
  (name: string, as: { schema?: string; name?: string }): Edit =>
  (generator) => {
    const source = tableNamed(generator, name);
    const id = source.id + 900_000;

    return {
      tables: [
        ...generator.tables,
        {
          ...source,
          id,
          schema: as.schema ?? source.schema,
          name: as.name ?? source.name,
        },
      ],
      columns: [
        ...generator.columns,
        ...generator.columns
          .filter((column) => column.table_id === source.id)
          .map((column) => ({
            ...column,
            table_id: id,
            schema: as.schema ?? column.schema,
            table: as.name ?? column.table,
          })),
      ],
    };
  };

describe("buildModel collisions", () => {
  it("rejects two columns that share a camel-case name", async () => {
    await expect(
      model((generator) => {
        const tags = tableNamed(generator, "tags");

        const column = generator.columns.find(
          (entry) =>
            entry.table_id === tags.id && entry.name === "organization_id",
        )!;

        return {
          columns: [
            ...generator.columns,
            { ...column, name: "organizationId", ordinal_position: 99 },
          ],
        };
      }),
    ).rejects.toThrow(
      /public\.tags: columns "organization_id" and "organizationId" both become "organizationId"/,
    );
  });

  it("rejects two tables that share a model key", async () => {
    await expect(
      model(copyTable("customer_tags", { name: "customerTags" })),
    ).rejects.toThrow(/both generate the model key "customerTags"/);
  });
});

describe("buildModel config keys", () => {
  it("accepts schema.table keys", async () => {
    const built = await model(
      copyTable("tags", { schema: "better_supabase" }),
      {
        database: { schemas: BOTH },
        gen: {
          tables: {
            "better_supabase.tags": { exclude: true },
            tags: { casing: "snake" },
            "nope.tags": {},
          },
        },
      },
    );

    expect(
      built.tables.filter((table) => table.snapshot.name === "tags"),
    ).toHaveLength(1);
    expect(built.tables.find((table) => table.key === "tags")?.casing).toBe(
      "snake",
    );
    expect(built.warnings).toEqual([
      expect.stringContaining('tables["nope.tags"]: no table by that name'),
      expect.stringContaining("better_supabase.client_notes_reveal:"),
      expect.stringContaining("better_supabase.my_profile:"),
      expect.stringContaining("better_supabase.update_my_profile:"),
    ]);
  });

  it("warns about a bare key two schemas share", async () => {
    const built = await model(copyTable("tags", { schema: "app" }), {
      database: { schemas: ["public", "app"] },
      gen: { tables: { tags: { casing: "snake" } } },
    });

    expect(built.warnings).toEqual([
      'tables["tags"]: app.tags and public.tags share the name, so the entry applies to each. Key it `schema.table` to pick one.',
    ]);
  });
});

describe("buildModel functions", () => {
  const addFunction =
    (schema: string, name: string, argType?: number): Edit =>
    (generator) => {
      const template = generator.functions[0]!;

      return {
        functions: [
          ...generator.functions,
          {
            ...template,
            id: template.id + 900_000 + name.length,
            schema,
            name,
            args:
              argType === undefined
                ? []
                : [
                    {
                      mode: "in",
                      name: "kind",
                      type_id: argType,
                      has_default: false,
                    },
                  ],
            identity_argument_types: "",
            return_type: "void",
            return_type_id: -1,
            return_type_relation_id: null,
            is_set_returning_function: false,
          },
        ],
      };
    };

  it("types an enum argument from the enum's own schema", async () => {
    const built = await model(
      (generator) => {
        const kind = generator.types.find((type) => type.name === "note_kind")!;

        return addFunction("better_supabase", "log_kind", kind.id)(generator);
      },
      { database: { schemas: BOTH } },
    );

    expect(
      built.functions.find((fn) => fn.key === "log_kind")?.args[0]?.tsType,
    ).toBe('"call" | "meeting" | "email"');
  });

  it("keeps the function from the first schema when a name repeats", async () => {
    const built = await model(
      (generator) => {
        const first = addFunction("better_supabase", "ping")(generator);

        const both = addFunction(
          "public",
          "ping",
        )({ ...generator, functions: first.functions ?? [] });

        return {
          functions: (both.functions ?? []).map((fn, index, all) =>
            index === all.length - 1 ? { ...fn, id: fn.id + 1 } : fn,
          ),
        };
      },
      { database: { schemas: BOTH } },
    );

    const ping = built.functions.filter((fn) => fn.key === "ping");

    expect(ping.map((fn) => fn.meta.schema)).toEqual(["public"]);
    expect(built.warnings).toContainEqual(
      expect.stringContaining(
        "better_supabase.ping: public.ping has the same name",
      ),
    );
  });

  /**
   * `public.area(side int4)`, `area(label text, scale int4 default)` and
   * `area()`, shuffled.
   */
  const addOverloads: Edit = (generator) => {
    const template = generator.functions[0]!;

    const typeId = (name: string) =>
      generator.types.find(
        (type) => type.schema === "pg_catalog" && type.name === name,
      )!.id;

    const overload = (
      offset: number,
      signature: string,
      args: { name: string; type: string; has_default: boolean }[],
      returns: string,
    ) => ({
      ...template,
      id: template.id + 910_000 + offset,
      schema: "public",
      name: "area",
      args: args.map((arg) => ({
        mode: "in" as const,
        name: arg.name,
        type_id: typeId(arg.type),
        has_default: arg.has_default,
      })),
      argument_types: signature,
      identity_argument_types: signature,
      return_type: returns,
      return_type_id: typeId(returns),
      return_type_relation_id: null,
      is_set_returning_function: false,
    });

    return {
      functions: [
        ...generator.functions,
        overload(
          1,
          "label text, scale integer",
          [
            { name: "label", type: "text", has_default: false },
            { name: "scale", type: "int4", has_default: true },
          ],
          "text",
        ),
        overload(2, "", [], "bool"),
        overload(
          3,
          "side integer",
          [{ name: "side", type: "int4", has_default: false }],
          "int4",
        ),
      ],
    };
  };

  it("keeps every overload, in signature order", async () => {
    const built = await model(addOverloads);

    expect(
      built.functions
        .filter((fn) => fn.key === "area")
        .map((fn) => fn.args.map((arg) => arg.name)),
    ).toEqual([[], ["label", "scale"], ["side"]]);
    expect(built.meta.functions["area"]).toEqual({
      name: "area",
      schema: "public",
      args: [],
      returns: "bool",
      returnsSet: false,
      volatility: built.meta.functions["area"]?.volatility,
      overloads: [
        expect.objectContaining({ args: [], returns: "bool" }),
        expect.objectContaining({
          args: [
            { name: "label", type: "text" },
            { name: "scale", type: "int4", optional: true },
          ],
          returns: "text",
        }),
        expect.objectContaining({
          args: [{ name: "side", type: "int4" }],
          returns: "int4",
        }),
      ],
    });
  });

  it("emits a union of Args and Returns for an overloaded function", async () => {
    const built = await model(addOverloads);

    const reversed = await model((generator) => {
      const edited = addOverloads(generator);

      return { functions: (edited.functions ?? []).toReversed() };
    });

    const emit = (input: typeof built) =>
      emitModule(input, { importPathFor: (from) => from });

    const source = emit(built);

    expect(emit(reversed)).toBe(source);

    const area = source.slice(
      source.indexOf("area:"),
      source.indexOf("};", source.lastIndexOf("Returns: number | null;")) + 2,
    );

    expect(area).toBe(
      [
        "area:",
        "  | {",
        "    Args: Record<PropertyKey, never>;",
        "    Returns: boolean | null;",
        "  }",
        "  | {",
        "    Args: {",
        "      label: string | null;",
        "      scale?: number | null | undefined;",
        "    };",
        "    Returns: string | null;",
        "  }",
        "  | {",
        "    Args: {",
        "      side: number | null;",
        "    };",
        "    Returns: number | null;",
        "  };",
      ].join("\n  "),
    );
  });
});

describe("buildModel enums", () => {
  it("prefixes a non-public enum that repeats a public enum's name", async () => {
    const built = await model(
      (generator) => {
        const kind = generator.types.find((type) => type.name === "note_kind")!;

        return {
          types: [
            ...generator.types,
            {
              ...kind,
              id: kind.id + 900_000,
              schema: "better_supabase",
              enums: ["a", "b"],
            },
          ],
        };
      },
      { database: { schemas: BOTH } },
    );

    expect(
      built.enums.map((entry) => [entry.key, entry.constant, entry.typeName]),
    ).toEqual(
      expect.arrayContaining([
        ["note_kind", "noteKindValues", "NoteKind"],
        [
          "better_supabase_note_kind",
          "betterSupabaseNoteKindValues",
          "BetterSupabaseNoteKind",
        ],
      ]),
    );
    expect(Object.keys(built.meta.enums)).toEqual(
      expect.arrayContaining(["note_kind", "better_supabase_note_kind"]),
    );
  });

  it("turns an enum name into a valid identifier and rejects reserved ones", async () => {
    const withEnum = (name: string) =>
      model((generator) => {
        const kind = generator.types.find((type) => type.name === "note_kind")!;

        return {
          types: [
            ...generator.types,
            { ...kind, id: kind.id + 900_000, name, enums: ["x"] },
          ],
        };
      });

    const odd = await withEnum("2fa level");

    expect(odd.enums.find((entry) => entry.name === "2fa level")).toMatchObject(
      { constant: "_2fa_levelValues", typeName: "_2fa_level" },
    );

    const reserved = await withEnum("schema");

    expect(() =>
      emitModule(reserved, { importPathFor: (from) => from }),
    ).toThrow(
      /enum public\.schema and the generated module both export "Schema"/,
    );
  });
});

describe('bucket policies with sql: "provider"', () => {
  const idsWith = "authz.ids_{scope}({permission})";
  const isPlatform = "authz.is_platform({permission})";

  const buckets = {
    docs: {
      path: "{organizationId}/{...rest}",
      policy: {
        access: { read: "documents.read", write: "documents.write" },
        sql: "provider" as const,
      },
    },
  };

  it("copies the provider's templates into the bucket meta", async () => {
    const { meta } = await model(() => ({}), {
      database: { buckets },
      auth: {
        authorization: {
          apiVersion: 1,
          name: "stub",
          scopes: [{ name: "organization", idType: "uuid" }],
          tenantScope: "organization",
          functions: { idsWith, isPlatform },
        },
      },
    });

    expect(meta.buckets?.["docs"]?.policy).toMatchObject({
      sql: { idsWith, isPlatform },
    });
  });

  it("fails without an authorization provider", async () => {
    await expect(model(() => ({}), { database: { buckets } })).rejects.toThrow(
      /buckets\.docs: sql "provider" needs `authorization`/,
    );
  });
});

describe("buildModel claims", () => {
  const provider = (tokenHook: object) => ({
    apiVersion: 1 as const,
    name: "stub",
    scopes: [{ name: "organization", idType: "uuid" }],
    tenantScope: "organization",
    functions: {
      idsWith: "authz.ids_{scope}({permission})",
      isPlatform: "authz.is_platform({permission})",
    },
    tokenHook: { function: "authz.hook", ownedClaims: ["roles"], ...tokenHook },
  });

  it("writes the provider's truncated marker, then the budget's", async () => {
    const own = await model(() => ({}), {
      auth: {
        authorization: provider({
          truncatedClaim: "perms_partial",
          budget: { claims: ["roles"], bytes: 10, truncatedClaim: "other" },
        }),
      },
    });

    expect(own.meta.claims?.permissionsTruncated).toBe("perms_partial");

    const budget = await model(() => ({}), {
      auth: {
        authorization: provider({
          budget: { claims: ["roles"], bytes: 10, truncatedClaim: "other" },
        }),
      },
    });

    expect(budget.meta.claims?.permissionsTruncated).toBe("other");

    const none = await model(() => ({}));

    expect(none.meta.claims?.permissionsTruncated).toBeUndefined();
  });

  it("writes the provider's share facts on the tables it lists", async () => {
    const shared = await model(() => ({}), {
      auth: {
        authorization: {
          ...provider({}),
          tables: {
            "public.customers": {
              share: "tenant",
              permissions: ["customer.update", "customer.read"],
            },
            notes: { share: "row", permissions: ["customer.read"] },
          },
        },
      },
    });

    expect(shared.meta.tables["customers"]?.share).toEqual({
      kind: "tenant",
      permissions: ["customer.read", "customer.update"],
    });
    expect(shared.meta.tables["notes"]?.share).toEqual({
      kind: "row",
      permissions: ["customer.read"],
    });
    expect(shared.meta.tables["contacts"]?.share).toBeUndefined();
  });

  it("writes the provider's shared functions with their tables as app keys", async () => {
    const shared = await model(() => ({}), {
      auth: {
        authorization: {
          ...provider({}),
          sharedFunctions: {
            "api.customer_payload": {
              tables: ["public.customers", "notes", "notes"],
              permissions: ["customer.read"],
            },
            unknown_payload: { tables: ["ghosts"], permissions: [] },
          },
        },
      },
    });

    expect(shared.meta.functionShares).toEqual({
      customer_payload: {
        schema: "api",
        tables: ["customers", "notes"],
        permissions: ["customer.read"],
      },
      unknown_payload: {
        schema: "public",
        tables: ["ghosts"],
        permissions: [],
      },
    });

    const none = await model(() => ({}));

    expect(none.meta.functionShares).toBeUndefined();
  });

  it("writes the team truncation claim from the sessions hook, then the provider", async () => {
    const fromHook = await model(() => ({}), {
      auth: { authorization: provider({ teamIdsTruncatedClaim: "teams_cut" }) },
      blocks: {
        sessions: {
          options: { hook: { teamIdsTruncatedClaim: "teams_hook" } },
        },
      },
    });

    expect(fromHook.meta.claims?.teamIdsTruncated).toBe("teams_hook");

    const fromProvider = await model(() => ({}), {
      auth: { authorization: provider({ teamIdsTruncatedClaim: "teams_cut" }) },
    });

    expect(fromProvider.meta.claims?.teamIdsTruncated).toBe("teams_cut");

    const defaults = await model(() => ({}), {
      auth: {
        authorization: provider({
          teamIdsTruncatedClaim: "team_ids_truncated",
        }),
      },
    });

    expect(defaults.meta.claims?.teamIdsTruncated).toBeUndefined();
  });
});

describe("buildModel bootstrap", () => {
  const bootstrap = { home: "public.home_data" };

  it("records the sessions block's API schema for bsb.currentUser()", async () => {
    const viaSql = await model(() => ({}), {
      database: { sql: { api: "api" } },
      blocks: { sessions: { options: { bootstrap } } },
    });

    const viaBlock = await model(() => ({}), {
      blocks: { sessions: { api: "rpc", options: { bootstrap } } },
    });

    const ownSchema = await model(() => ({}), {
      blocks: { sessions: { schema: "auth_x", options: { bootstrap } } },
    });

    expect(viaSql.meta.bootstrap).toEqual({ schema: "api" });
    expect(viaBlock.meta.bootstrap).toEqual({ schema: "rpc" });
    expect(ownSchema.meta.bootstrap).toEqual({ schema: "auth_x" });
  });

  it("records nothing for the default schema or without bootstrap wrappers", async () => {
    const plain = await model(() => ({}), {
      blocks: { sessions: { options: { bootstrap } } },
    });

    const none = await model(() => ({}), {
      database: { sql: { api: "api" } },
      blocks: { sessions: {} },
    });

    const filtered = await model(() => ({}), {
      blocks: {
        sessions: {
          api: { schema: "api", functions: ["session_active"] },
          options: { bootstrap },
        },
      },
    });

    expect(plain.meta.bootstrap).toBeUndefined();
    expect(none.meta.bootstrap).toBeUndefined();
    expect(filtered.meta.bootstrap).toBeUndefined();
  });
});

describe("buildModel bootstrap tables", () => {
  const sources = {
    "public.home_data": `select jsonb_build_object('n', (select count(*) from public.customers c join notes n on n.customer_id = c.id), 'x', (select 1 from public.nope))`,
  };

  const build = (
    bootstrap: Record<string, string | { function: string; tables?: string[] }>,
    withSources = true,
  ) =>
    model(
      () => ({}),
      { blocks: { sessions: { options: { bootstrap } } } },
      withSources ? { functionSources: sources } : {},
    );

  it("derives the tables a function body reads, as model keys", async () => {
    const built = await build({ home: "public.home_data" });

    expect(built.meta.bootstrap).toEqual({
      schema: "better_supabase",
      tables: { home: ["customers", "notes"] },
    });
  });

  it("takes declared tables over the body", async () => {
    const built = await build({
      home: { function: "public.home_data", tables: ["tags"] },
    });

    expect(built.meta.bootstrap).toEqual({
      schema: "better_supabase",
      tables: { home: ["tags"] },
    });
  });

  it("leaves the meta alone when nothing is read or declared", async () => {
    const built = await build({ home: "public.home_data" }, false);

    expect(built.meta.bootstrap).toBeUndefined();
  });
});

describe("buildModel comments", () => {
  it("puts table and column comments in the meta, mapping @deprecated", async () => {
    const built = await model((generator) => {
      const tags = tableNamed(generator, "tags");

      return {
        tables: generator.tables.map((table) =>
          table.id === tags.id
            ? { ...table, comment: "Labels.\n@deprecated use labels" }
            : table,
        ),
        columns: generator.columns.map((column) =>
          column.table_id === tags.id && column.name === "name"
            ? { ...column, comment: 'Shown name.\n@example "VIP"' }
            : column,
        ),
      };
    });

    const tags = built.tables.find((table) => table.key === "tags")!.meta;

    expect(tags.description).toBe("Labels.");
    expect(tags.deprecated).toBe(true);
    expect(tags.columns["name"]?.description).toBe("Shown name.");
    expect(tags.columns["name"]?.deprecated).toBeUndefined();
    expect(Object.keys(tags.columns["id"]!)).not.toContain("description");
  });

  it("adds no keys to the meta of tables without comments", async () => {
    const built = await model(() => ({}));
    const tags = built.tables.find((table) => table.key === "tags")!.meta;

    expect(tags).not.toHaveProperty("description");
    expect(tags).not.toHaveProperty("deprecated");

    const customers = built.tables.find(
      (table) => table.key === "customers",
    )!.meta;

    expect(customers.description).toBe("Companies the organization sells to.");
    expect(customers.columns["name"]?.description).toBe("Trading name.");
  });

  it("marks an app table column with access server as not selectable", async () => {
    const built = await model(() => ({}), {
      appTables: {
        customers: { columns: { name: { type: "text", access: "server" } } },
      },
    });

    const customers = built.tables.find((table) => table.key === "customers")!;

    expect(customers.meta.columns["name"]?.selectable).toBe(false);
    expect(customers.meta.columns["id"]).not.toHaveProperty("selectable");
    expect(emitModule(built, { importPathFor: (from) => from })).toMatch(
      /\bname\?: string;/u,
    );
  });

  it("leaves the columns the updated-at extension stamps out of Insert", async () => {
    const noDefault: Edit = (generator) => ({
      columns: generator.columns.map((column) =>
        column.table === "customers" &&
        (column.name === "created_at" || column.name === "updated_at")
          ? { ...column, default_value: null, has_default: false }
          : column,
      ),
    });

    const optional = (built: Awaited<ReturnType<typeof model>>) =>
      Object.fromEntries(
        built.tables
          .find((table) => table.key === "customers")!
          .columns.filter((column) =>
            ["created_at", "updated_at"].includes(column.db),
          )
          .map((column) => [column.app, column.optional]),
      );

    expect(optional(await model(noDefault))).toEqual({
      createdAt: false,
      updatedAt: false,
    });
    expect(
      optional(await model(noDefault, { blocks: { "updated-at": {} } })),
    ).toEqual({ createdAt: true, updatedAt: true });
    // The trigger fills them, and the extension still refuses a value
    // without `override: true`, so Insert can't require them either.
    expect(
      optional(
        await model(noDefault, {
          blocks: { "updated-at": { options: { stamp: "trigger" } } },
        }),
      ),
    ).toEqual({ createdAt: true, updatedAt: true });
  });

  it("leaves an actor column without a default out of Insert", async () => {
    const required: Edit = (generator) => ({
      columns: generator.columns.map((column) =>
        column.table === "customers" &&
        (column.name === "created_by" || column.name === "updated_by")
          ? {
              ...column,
              default_value: null,
              has_default: false,
              is_nullable: false,
            }
          : column,
      ),
    });

    const optional = (built: Awaited<ReturnType<typeof model>>) =>
      built.tables
        .find((table) => table.key === "customers")!
        .columns.filter((column) =>
          ["created_by", "updated_by"].includes(column.db),
        )
        .map((column) => column.optional);

    expect(optional(await model(required))).toEqual([false, false]);
    expect(
      optional(await model(required, { blocks: { "created-by": {} } })),
    ).toEqual([true, true]);
  });

  it("types an encrypted app table column as its configured type", async () => {
    const built = await model(() => ({}), {
      appTables: {
        customers: { columns: { name: { type: "integer", encrypted: true } } },
      },
    });

    const customers = built.tables.find((table) => table.key === "customers")!;

    expect(customers.meta.columns["name"]?.selectable).toBe(false);
    expect(emitModule(built, { importPathFor: (from) => from })).toMatch(
      /\bname\??: number( \| null)?;/u,
    );
  });
});

describe("views", () => {
  // An app table's `<table>_view` joins its rollups and lookups laterally,
  // so Postgres reports it as neither insertable nor updatable.
  it("reads a view Postgres can't update as a read-only model", async () => {
    const built = await model((generator) => {
      const tags = tableNamed(generator, "tags");
      const id = tags.id + 900_000;

      return {
        views: [
          ...generator.views,
          {
            comment: null,
            id,
            is_updatable: false,
            is_insert_enabled: false,
            is_update_enabled: false,
            name: "tags_view",
            schema: "public",
          },
        ],
        columns: [
          ...generator.columns,
          ...generator.columns
            .filter((column) => column.table_id === tags.id)
            .map((column) => ({
              ...column,
              table_id: id,
              table: "tags_view",
              is_updatable: false,
            })),
        ],
      };
    });

    const view = built.tables.find((table) => table.key === "tagsView")!;

    expect(view.columns.length).toBeGreaterThan(0);
    expect(view.columns.every((column) => !column.insertable)).toBe(true);
    expect(view.columns.every((column) => !column.updatable)).toBe(true);
  });

  /**
   * An auto-updatable view over `public.customers`. Postgres reports no
   * defaults on a view, and its columns keep the table's NOT NULL.
   */
  const customersView: Edit = (generator) => {
    const customers = tableNamed(generator, "customers");
    const id = customers.id + 900_000;

    return {
      views: [
        ...generator.views,
        {
          comment: null,
          id,
          is_updatable: true,
          is_insert_enabled: true,
          is_update_enabled: true,
          name: "customers_view",
          schema: "public",
        },
      ],
      columns: [
        ...generator.columns,
        ...generator.columns
          .filter((column) => column.table_id === customers.id)
          .map((column) => ({
            ...column,
            table_id: id,
            table: "customers_view",
            default_value: null,
            has_default: false,
            is_updatable: true,
          })),
      ],
    };
  };

  const insertBlock = (source: string, key: string): string => {
    const start = source.indexOf(`\n  ${key}: {\n`);
    const insert = source.indexOf("    Insert: {", start);

    return source.slice(insert, source.indexOf("    };", insert));
  };

  it.each([
    ["client", {}],
    ["trigger", { stamp: "trigger" }],
  ] as const)(
    "leaves the columns the extensions fill out of a view's Insert, stamp %s",
    async (_, options) => {
      const built = await model(customersView, {
        blocks: { "updated-at": { options }, "created-by": { options } },
      });

      const source = emitModule(built, { importPathFor: (from) => from });

      for (const key of ["customers", "customersView"]) {
        const table = built.tables.find((entry) => entry.key === key)!;

        const filled = table.columns.filter((column) =>
          ["created_at", "updated_at", "created_by", "updated_by"].includes(
            column.db,
          ),
        );

        expect(table.meta.flags.timestamps).toEqual({
          createdAt: "createdAt",
          updatedAt: "updatedAt",
        });
        expect(filled.map((column) => [column.app, column.optional])).toEqual(
          filled.map((column) => [column.app, true]),
        );

        const insert = insertBlock(source, key);

        expect(insert).toMatch(/\bcreatedAt\?: string;/u);
        expect(insert).toMatch(/\bupdatedAt\?: string;/u);
        expect(insert).toMatch(/\bname: string;/u);
      }
    },
  );
});

describe("subject types", () => {
  it("emits SubjectType and RecordRef from config.recordTypes", async () => {
    const input = await model(() => ({}), {
      recordTypes: {
        task: { table: "public.tasks" },
        customer: { table: "public.customers" },
      },
    });

    const source = emitModule(input, { importPathFor: (from) => from });

    expect(source).toContain(
      'export const subjectTypes = ["task", "customer"] as const;',
    );
    expect(source).toContain(
      "export const schema: Schema<Models, Database, Functions, SubjectType> = contractSchema(contract);",
    );
  });

  it("keeps the three-parameter schema without a registry", async () => {
    const source = emitModule(await model(() => ({})), {
      importPathFor: (from) => from,
    });

    expect(source).not.toContain("SubjectType");
  });
});

describe("app tables over the app's own tables", () => {
  /**
   * `public.tags` as `public.<name>`, with `organization_id` renamed and
   * nullable.
   */
  const appTable =
    (name: string, tenant: string): Edit =>
    (generator) => {
      const copied = copyTable("tags", { name })(generator);
      const id = tableNamed(generator, "tags").id + 900_000;

      return {
        ...copied,
        columns: copied.columns!.map((column) =>
          column.table_id === id && column.name === "organization_id"
            ? { ...column, name: tenant, is_nullable: true }
            : column,
        ),
      };
    };

  it("types the scope column an enriched table adds nullable and filters on it", async () => {
    const input = await model(appTable("invoices", "organization_id"), {
      auth: { tenant: { column: "organization_id" } },
      appTables: { invoices: {} },
    });

    const invoices = input.tables.find((table) => table.key === "invoices")!;

    expect(
      invoices.columns.find((column) => column.db === "organization_id"),
    ).toMatchObject({ app: "organizationId", nullable: true });
    expect(invoices.meta.flags.tenant).toBe("organizationId");
  });

  it("filters a block-over-app table on the tenant column its subject names", async () => {
    const input = await model(appTable("client_rows", "company_id"), {
      auth: { tenant: { column: "organization_id" } },
      recordTypes: {
        client: { table: "public.client_rows", tenant: "company_id" },
      },
    });

    const rows = input.tables.find((table) => table.key === "clientRows")!;

    expect(rows.meta.flags.tenant).toBe("companyId");

    const source = emitModule(input, { importPathFor: (from) => from });

    expect(source).toMatch(
      /clientRows: \{\n {4}Row: \{[^}]*companyId: string \| null;[\s\S]*?Flags: \{[^}]*tenant: "companyId";/u,
    );
  });

  it("leaves the tenant table unscoped when its record type's tenant is its id", async () => {
    const input = await model(copyTable("tags", { name: "workspaces" }), {
      auth: { tenant: { column: "organization_id" } },
      recordTypes: { workspace: { table: "public.workspaces", tenant: "id" } },
    });

    const workspaces = input.tables.find(
      (table) => table.key === "workspaces",
    )!;

    expect(workspaces.meta.flags.tenant).not.toBe("id");
  });
});

describe("buildModel bucket meta", () => {
  it("writes the id, limits, versioning, lifecycle and tenant claim", async () => {
    const { meta } = await model(() => ({}), {
      claims: { tenant: "app_metadata.org" },
      database: {
        buckets: {
          userDocs: {
            id: "docs",
            path: "{organizationId}/{name}",
            policy: "tenant",
            fileSizeLimit: "5MB",
            allowedMimeTypes: ["image/png"],
            versioning: true,
            lifecycle: { expireAfterDays: 30 },
          },
          avatarImages: { path: "{userId}" },
        },
      },
    } as unknown as ResolveInput);

    expect(meta.buckets?.["userDocs"]).toMatchObject({
      id: "docs",
      public: false,
      policy: "tenant",
      tenant: { claim: expect.anything() },
      fileSizeLimit: "5MB",
      allowedMimeTypes: ["image/png"],
      versioning: true,
      lifecycle: { expireAfterDays: 30 },
    });
    expect(meta.buckets?.["avatarImages"]).toEqual({
      id: "avatar-images",
      public: false,
      path: "{userId}",
    });
  });
});

describe("buildModel config edges", () => {
  const column = (built: Awaited<ReturnType<typeof model>>, name: string) =>
    built.tables
      .find((table) => table.key === "tags")!
      .columns.find((each) => each.db === name)!;

  it("makes a numbered column optional and skips malformed entries", async () => {
    const plain = await model(() => ({}));

    const built = await model(() => ({}), {
      blocks: {
        numbering: {
          options: {
            entities: {
              tag: {
                period: "none",
                format: "T-{n}",
                table: "public.tags",
                column: "name",
              },
              broken: { table: 1 },
            },
          },
        },
      },
    } as unknown as ResolveInput);

    expect(column(plain, "name").optional).toBe(false);
    expect(column(built, "name").optional).toBe(true);
  });

  it("marks sensitive columns by table or by schema and table", async () => {
    const built = await model(() => ({}), {
      sensitive: ["tags.name", "public.tags.id"],
    } as ResolveInput);

    const meta = built.tables.find((table) => table.key === "tags")!.meta;

    expect(meta.columns["name"]?.sensitive).toBe(true);
    expect(meta.columns["id"]?.sensitive).toBe(true);
  });

  it("rejects a json import without a type name", async () => {
    await expect(
      model(() => ({}), {
        json: {
          "accounting_budget_lines.dimensions": { import: "./types.ts" },
        },
        schemas: BOTH,
      } as ResolveInput),
    ).rejects.toThrow(
      'json["accounting_budget_lines.dimensions"].import must look like "./path.ts#TypeName"',
    );
  });

  it("keeps only the actor columns a table has", async () => {
    const flags = async (options: Record<string, string>) =>
      (
        await model(() => ({}), { blocks: { "created-by": { options } } })
      ).tables.find((table) => table.key === "tags")!.meta.flags;

    expect(
      (await flags({ createdBy: "name", updatedBy: "x", impersonatedBy: "y" }))
        .actor,
    ).toEqual({ createdBy: "name" });
    expect(
      (await flags({ createdBy: "x", updatedBy: "name", impersonatedBy: "id" }))
        .actor,
    ).toEqual({ updatedBy: "name", impersonatedBy: "id" });
  });
});

describe("buildModel column types", () => {
  it("notices one list of column types it cannot map", async () => {
    const built = await model((generator) => ({
      columns: generator.columns.map((column) =>
        column.schema === "public" &&
        column.table === "tags" &&
        column.name === "name"
          ? { ...column, data_type: "USER-DEFINED", format: "widget" }
          : column,
      ),
    }));

    expect(built.meta.tables["tags"]?.columns["name"]?.type).toBe("widget");
    expect(built.notices).toContain(
      "gen left these column types unknown: public.tags.name (widget). Map them in gen.json, or name the column in standardSchema({ json }).",
    );
    expect(built.notices.join("\n")).not.toContain("note_kind");
  });

  it("resolves a domain column to its base type and checks", async () => {
    const built = await model(
      (generator) => ({
        columns: generator.columns.map((column) =>
          column.schema === "public" &&
          column.table === "notes" &&
          column.name === "body"
            ? {
                ...column,
                data_type: "integer",
                format: "int4",
                type_schema: "pg_catalog",
                domain: { schema: "public", name: "score" },
                is_nullable: true,
              }
            : column,
        ),
      }),
      {},
      {
        domains: [
          {
            schema: "public",
            name: "score",
            notNull: true,
            checks: ["CHECK ((VALUE >= 0))"],
          },
        ],
      },
    );

    expect(built.meta.tables["notes"]?.columns["body"]).toMatchObject({
      type: "int4",
      minimum: 0,
    });

    const body = built.tables
      .find((table) => table.key === "notes")
      ?.columns.find((column) => column.db === "body");

    expect({
      nullable: body?.nullable,
      resolved: body?.resolved.type,
      minimum: body?.resolved.bounds?.minimum,
    }).toEqual({ nullable: false, resolved: "int4", minimum: 0 });
  });
});

describe("buildModel codecs", () => {
  /** `public.tags` with a `bigint[]` and a `timestamptz[]` column. */
  const arrays: Edit = (generator) => {
    const tags = tableNamed(generator, "tags");

    const column = generator.columns.find(
      (entry) => entry.table_id === tags.id && entry.name === "organization_id",
    )!;

    return {
      columns: [
        ...generator.columns,
        {
          ...column,
          id: `${tags.id}.97`,
          name: "counts",
          data_type: "ARRAY",
          format: "_int8",
          type_schema: "pg_catalog",
          ordinal_position: 97,
        },
        {
          ...column,
          id: `${tags.id}.98`,
          name: "seen_at",
          data_type: "ARRAY",
          format: "_timestamptz",
          type_schema: "pg_catalog",
          ordinal_position: 98,
        },
      ],
    };
  };

  it("gives array columns no codec, since they are read as a Postgres array literal", async () => {
    const built = await model(arrays, {
      gen: { codecs: { int8: "bigint", timestamptz: "instant" } },
    });

    const tags = built.tables.find((table) => table.key === "tags")!;

    const column = (db: string) =>
      tags.columns.find((entry) => entry.db === db)!;

    expect(column("counts").codec).toBeUndefined();
    expect(column("seen_at").codec).toBeUndefined();
    expect(column("counts").tsType).toBe("number[]");
    expect(column("seen_at").tsType).toBe("string[]");
  });

  it("omits table and column descriptions when gen.descriptions is false while keeping deprecated", async () => {
    const withComments: Edit = (generator) => ({
      tables: generator.tables.map((table) =>
        table.name === "tags"
          ? { ...table, comment: "Tag labels.\n@deprecated Use categories." }
          : table,
      ),
      columns: generator.columns.map((column) =>
        column.name === "name"
          ? { ...column, comment: "Display name.\n@deprecated" }
          : column,
      ),
    });

    const withDesc = await model(withComments);

    const withoutDesc = await model(withComments, {
      gen: { descriptions: false },
    });

    const tagsWith = withDesc.tables.find((table) => table.key === "tags")!;

    const tagsWithout = withoutDesc.tables.find(
      (table) => table.key === "tags",
    )!;

    expect(tagsWith.meta.description).toBe("Tag labels.");
    expect(tagsWith.meta.deprecated).toBe(true);
    expect(tagsWithout.meta.description).toBeUndefined();
    expect(tagsWithout.meta.deprecated).toBe(true);

    expect(tagsWith.meta.columns["name"]?.description).toBe("Display name.");
    expect(tagsWith.meta.columns["name"]?.deprecated).toBe(true);
    expect(tagsWithout.meta.columns["name"]?.description).toBeUndefined();
    expect(tagsWithout.meta.columns["name"]?.deprecated).toBe(true);
  });
});
