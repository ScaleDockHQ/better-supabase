import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import {
  blocksByName,
  resolveInstances,
} from "../../../src/config/instances.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { lifecycleRows } from "../../fixtures/lifecycle-rows.ts";

/** The blocks to install and the layout they render with. */
function installOf(
  blocks: AnyBlocksConfig,
  ownTables: Readonly<Record<string, string>> = {},
): readonly [readonly string[], BlockSqlLayout] {
  const instances = resolveInstances(blocks);

  const names = [
    ...new Set(Object.values(instances).map((instance) => instance.block)),
  ];

  return [names, { modules: blocksByName(instances), instances, ownTables }];
}

/** The SQL of every installed module, or of `module` alone. */
const sqlOf = (
  blocks: AnyBlocksConfig,
  module?: string,
  ownTables?: Readonly<Record<string, string>>,
): string =>
  renderBlocks(...installOf(blocks, ownTables))
    .filter((file) => file.kind !== "test")
    .filter((file) => module === undefined || file.module === module)
    .map((file) => file.contents)
    .join("\n");

const lifecycleOf = (blocks: AnyBlocksConfig): string =>
  sqlOf({ "data-lifecycle": {}, ...blocks }, "data-lifecycle");

/**
 * What `data_lifecycle_tables()` returns for an organization, as
 * `schema.table.column` and what is special about the table.
 */
async function rowsOf(
  blocks: AnyBlocksConfig,
  ownTables?: Readonly<Record<string, string>>,
): Promise<readonly string[]> {
  const rows = await lifecycleRows(
    ...installOf({ "data-lifecycle": {}, ...blocks }, ownTables),
  );

  return rows
    .filter((row) => row.startsWith("organization "))
    .map((row) => row.slice("organization ".length));
}

/** The names of its tables in the `better_supabase` schema. */
const listed = async (blocks: AnyBlocksConfig): Promise<readonly string[]> =>
  (await rowsOf(blocks)).flatMap((row) => {
    const [, schema, table] = /^([^.]+)\.([^.]+)\./.exec(row) ?? [];

    return schema === "better_supabase" && table !== undefined ? [table] : [];
  });

const FACILITIES = {
  block: "tasks",
  entities: { task: "maintenance_request", project: "maintenance_project" },
};

describe("data-lifecycle over block instances", () => {
  it("lists the tables of every instance under their own names", async () => {
    const tables = await listed({ tasks: {}, facilities: FACILITIES });

    expect(tables).toEqual(
      expect.arrayContaining([
        "tasks",
        "task_assignees",
        "maintenance_requests",
        "maintenance_request_assignees",
        "facilities_milestones",
      ]),
    );
    expect(new Set(tables).size).toBe(tables.length);
  });

  it("lists only the renamed instance of a block installed once", async () => {
    const tables = await listed({ facilities: FACILITIES });

    expect(tables).toContain("maintenance_requests");
    expect(tables).not.toContain("tasks");
  });

  it("leaves out a table the instance maps to null", async () => {
    expect(
      await listed({
        tasks: {},
        facilities: { ...FACILITIES, tables: { iterations: null } },
      }),
    ).not.toContain("facilities_iterations");
  });

  it("archives the fiscal rows of a second invoices instance before the purge", () => {
    const sql = lifecycleOf({
      invoices: {},
      "purchase-invoices": {
        block: "invoices",
        entities: { invoice: "purchase_bill" },
      },
    });

    const archive = sql.slice(sql.indexOf("archive_fiscal_rows"));

    expect(archive).toContain(`from "better_supabase"."invoices" x`);
    expect(archive).toContain(`from "better_supabase"."purchase_bills" x`);
  });

  it("reads a second custom-fields instance through its own reveal function", () => {
    const sql = lifecycleOf({
      subjects: {},
      "custom-fields": {},
      "extra-fields": {
        block: "custom-fields",
        entities: { field_definition: "extra_field" },
      },
    });

    expect(sql).toContain(`"better_supabase"."get_field_values"(v_tenant`);
    expect(sql).toContain(
      `"better_supabase"."extra_fields_get_field_values"(v_tenant`,
    );
  });
});

describe("tables behind an option", () => {
  const options = { custody: true, holds: true };

  it("lists each one only with its option", async () => {
    const names = [
      "asset_custody",
      "asset_holds",
      "catalog_listings",
      "stored_value_products",
    ];

    const off = await listed({ assets: {}, catalog: {}, "stored-value": {} });

    const on = await listed({
      assets: { options },
      catalog: { options: { listings: true } },
      "stored-value": { options: { products: true } },
    });

    expect(names.filter((name) => off.includes(name))).toEqual([]);
    expect(names.filter((name) => !on.includes(name))).toEqual([]);
  });

  it("keeps their table names when the app renames the asset", async () => {
    const blocks = {
      "data-lifecycle": {},
      assets: { options, entities: { asset: "vehicle" } },
    };

    expect(await listed(blocks)).toEqual(
      expect.arrayContaining(["vehicles", "asset_custody", "asset_holds"]),
    );
    expect(sqlOf(blocks, "assets")).toContain(
      `create table "better_supabase"."asset_custody"`,
    );
  });

  it("reads the app's own table in their place", async () => {
    const blocks = {
      "data-lifecycle": {},
      assets: { options, tables: { custody: "public.custody_log" } },
      catalog: {
        options: { listings: true },
        tables: { listings: "public.shop_listings" },
      },
      "stored-value": {
        options: { products: true },
        tables: { products: "public.gift_cards" },
      },
    };

    const own = {
      "public.custody_log": "app.sql",
      "public.shop_listings": "app.sql",
      "public.gift_cards": "app.sql",
    };

    const lifecycle = await rowsOf(blocks, own);

    for (const [module, table] of [
      ["assets", "custody_log"],
      ["catalog", "shop_listings"],
      ["stored-value", "gift_cards"],
    ] as const) {
      const sql = sqlOf(blocks, module, own);

      expect(sql).not.toMatch(
        new RegExp(`create table (?:if not exists )?"public"\\."${table}"`),
      );
      expect(sql).toMatch(
        new RegExp(
          `alter table "public"\\."${table}" add column if not exists "?tenant_id"?`,
        ),
      );
      expect(lifecycle).toContain(`public.${table}.tenant_id`);
    }
  });

  it("prefixes them in another instance", async () => {
    const blocks = {
      "data-lifecycle": {},
      assets: { options },
      fleet: {
        block: "assets",
        options,
        entities: { asset: "vehicle", asset_location: "depot" },
      },
    };

    expect(await listed(blocks)).toEqual(
      expect.arrayContaining(["asset_holds", "fleet_asset_holds"]),
    );
    expect(sqlOf(blocks, "assets")).toContain(
      `create table "better_supabase"."fleet_asset_holds"`,
    );
  });

  it("follows the tenant column of the table they belong to", async () => {
    const blocks = (custody?: string): AnyBlocksConfig => ({
      "data-lifecycle": {},
      assets: {
        options,
        columns: {
          assets: { tenant: "org_id" },
          ...(custody === undefined ? {} : { custody: { tenant: custody } }),
        },
      },
    });

    expect(await rowsOf(blocks())).toContain(
      "better_supabase.asset_custody.org_id",
    );
    expect(sqlOf(blocks(), "assets")).toMatch(
      /create table "better_supabase"\."asset_custody" \(\s+id [^,]+,\s+"?org_id"? uuid not null/,
    );
    expect(await rowsOf(blocks("owner_org"))).toContain(
      "better_supabase.asset_custody.owner_org",
    );
  });
});
