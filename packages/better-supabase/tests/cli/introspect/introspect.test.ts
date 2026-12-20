import { describe, expect, it } from "vitest";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { toCatalog } from "../../../src/cli/introspect/catalog.ts";
import { fromCatalog } from "../../../src/cli/introspect/from-catalog.ts";
import { managementSource } from "../../../src/cli/introspect/source.ts";
import { stabilizeMetadata } from "../../../src/cli/introspect/typegen.ts";
import { snapshotFixture as fixture } from "../fixtures/library.ts";

const snapshot = await parseSnapshot(fixture);

describe("managementSource", () => {
  it("posts SQL to the read-only endpoint and returns the rows", async () => {
    const calls: { url: string; init: RequestInit }[] = [];

    const source = managementSource({
      projectRef: "abc",
      accessToken: "sbp_token",
      fetch: (async (url: string, init: RequestInit) => {
        calls.push({ url, init });

        return Response.json([{ one: 1 }]);
      }) as typeof fetch,
    });

    expect(await source.queryable.query("select 1 as one")).toEqual({
      rows: [{ one: 1 }],
    });
    expect(calls[0]!.url).toBe(
      "https://api.supabase.com/v1/projects/abc/database/query/read-only",
    );
    expect(calls[0]!.init.headers).toMatchObject({
      authorization: "Bearer sbp_token",
    });
    expect(JSON.parse(calls[0]!.init.body as string)).toEqual({
      query: "select 1 as one",
    });
  });

  it("reports API errors with the status", async () => {
    const source = managementSource({
      projectRef: "abc",
      accessToken: "bad",
      fetch: async () =>
        new Response('{"message":"Unauthorized"}', { status: 401 }),
    });

    await expect(source.queryable.query("select 1")).rejects.toThrow(
      /for project abc failed \(401\)/,
    );
  });
});

describe("toCatalog", () => {
  const catalog = toCatalog(snapshot);

  const customers = catalog.tables.find(
    (table) => table.schema === "public" && table.name === "customers",
  )!;

  it("joins typegen metadata with the extras", () => {
    expect(customers.kind).toBe("table");
    expect(customers.rls).toBe(true);
    expect(customers.primaryKey).toEqual(["id"]);
    expect(customers.uniques.map((unique) => unique.name)).toContain(
      "customers_organization_id_kvk_key",
    );
    expect(
      customers.foreignKeys.find(
        (fk) => fk.name === "customers_organization_id_fkey",
      ),
    ).toMatchObject({
      refTable: "organizations",
      onDelete: "cascade",
      oneToOne: false,
    });
  });

  it("ignores the copies of a foreign key that point at a view", () => {
    const fk = snapshot.generator.relationships.find(
      (rel) => rel.foreign_key_name === "customers_organization_id_fkey",
    )!;

    const withView = {
      ...snapshot,
      generator: {
        ...snapshot.generator,
        views: [
          ...snapshot.generator.views,
          {
            id: 999_001,
            schema: "public",
            name: "organizations_overview",
            is_updatable: false,
            comment: null,
          },
        ],
        relationships: [
          ...snapshot.generator.relationships,
          { ...fk, referenced_relation: "organizations_overview" },
        ],
      },
    } as typeof snapshot;

    const keys = toCatalog(withView)
      .tables.find(
        (table) => table.schema === "public" && table.name === "customers",
      )!
      .foreignKeys.filter(
        (key) => key.name === "customers_organization_id_fkey",
      );

    expect(keys.map((key) => key.refTable)).toEqual(["organizations"]);
  });

  it("normalizes columns", () => {
    const id = customers.columns.find((column) => column.name === "id")!;

    expect(id).toMatchObject({ udt: "uuid", isArray: false, hasDefault: true });
    expect(catalog.enums.map((entry) => entry.name)).toContain("note_kind");
  });

  it("keeps functions with their signature and search_path", () => {
    const fn = catalog.functions.find(
      (entry) => entry.name === "current_tenant_id",
    )!;

    expect(fn).toMatchObject({
      schema: "better_supabase",
      volatility: "stable",
      searchPath: "",
    });
  });
});

describe("fromCatalog", () => {
  it("round-trips tables through a snapshot", () => {
    const catalog = toCatalog(snapshot);

    expect(toCatalog(fromCatalog(catalog)).tables).toEqual(catalog.tables);
  });
});

describe("stabilizeMetadata", () => {
  it("derives ids from names, so oids do not leak into snapshots", () => {
    // A live read reaches stabilizeMetadata without rpcFunctions.
    const { rpcFunctions: _resolved, ...read } = snapshot.generator;
    const shifted = structuredClone(read);
    // Larger than the table count, or a shifted id lands on another table's.
    const SHIFT = 100_000;

    for (const table of [
      ...shifted.tables,
      ...shifted.views,
      ...shifted.materializedViews,
      ...shifted.foreignTables,
    ]) {
      table.id += SHIFT;
    }

    for (const column of shifted.columns) {
      column.table_id += SHIFT;
    }

    for (const key of shifted.primaryKeys) {
      key.table_id += SHIFT;
    }

    // A reset renumbers every reference to a relation along with it.
    for (const type of shifted.types) {
      if (type.type_relation_id !== null) {
        type.type_relation_id += SHIFT;
      }
    }

    for (const fn of shifted.functions) {
      if (fn.return_type_relation_id !== null) {
        fn.return_type_relation_id += SHIFT;
      }
    }

    expect(stabilizeMetadata(shifted).metadata).toEqual(
      stabilizeMetadata(read).metadata,
    );
  });
});
