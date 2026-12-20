import { describe, expect, it } from "vitest";

import type { BlockSqlContext } from "../../../src/sql/context.ts";

import { assetImportTargets } from "../../../src/sql/modules/assets-import.ts";
import { ASSETS } from "../../../src/sql/modules/assets.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

type Layout = Parameters<typeof renderBlocks>[1];

const sqlOf = (modules: readonly string[], layout: Layout = {}): string =>
  renderBlocks(modules, layout)
    .filter((file) => file.module === "assets")
    .map((file) => file.contents)
    .join("\n");

const postgis: Layout = { modules: { assets: { options: { postgis: true } } } };

describe("assets module", () => {
  it("renders nothing and imports nothing in custom mode", () => {
    const sql = renderBlocks(["assets"], {
      modules: { assets: { mode: "custom" } },
    })
      .filter((file) => file.module === "assets")
      .map((file) => file.contents)
      .join("\n");

    // SAFETY: custom mode returns before reading anything else on the context.
    const custom = { mode: "custom" } as unknown as BlockSqlContext;

    expect(sql).not.toContain("create table");
    expect(ASSETS.build(custom, {})).toBe("");
    expect(assetImportTargets(custom)).toEqual([]);
  });

  it("stores plain coordinates and searches by distance without PostGIS", () => {
    const sql = sqlOf(["assets"]);

    expect(sql).not.toContain("create extension");
    expect(sql).not.toContain("extensions.geography");
    expect(sql).toContain("ASSETS_POSTGIS_REQUIRED");
    expect(sql).toContain("2 * 6371008.8 * asin(");
  });

  it("adds geography columns, GiST indexes and area lookups with PostGIS", () => {
    const sql = sqlOf(["assets"], postgis);

    expect(sql).toContain(
      "create extension if not exists postgis with schema extensions;",
    );
    expect(sql).toContain(
      "point extensions.geography(Point, 4326) generated always as",
    );
    expect(sql).toContain("area extensions.geography(MultiPolygon, 4326)");
    expect(sql).toContain("using gist");
    expect(sql).toContain("extensions.st_dwithin(");
    expect(sql).toContain("extensions.st_covers(");
    expect(sql).not.toContain("ASSETS_POSTGIS_REQUIRED");
  });

  it("links booking resources and work items when those modules are installed", () => {
    const alone = sqlOf(["assets"]);

    expect(alone).not.toContain('"booking_resources"');
    expect(alone).not.toContain('"tasks"');

    const linked = sqlOf(["bookings", "tasks", "assets"]);

    expect(linked).toContain(
      'alter table "better_supabase"."booking_resources" add column asset_id uuid',
    );
    expect(linked).toContain(
      'alter table "better_supabase"."tasks" add column asset_id uuid',
    );
    expect(linked).toContain("'bookingResources'");
  });

  it("lets order, invoice and quote lines name an asset when those modules are installed", () => {
    const alone = sqlOf(["assets"]);

    expect(alone).not.toContain('"order_lines" add column');
    expect(alone).toContain("'orderLines', '[]'::jsonb");

    const linked = sqlOf(["orders", "invoices", "quotes", "assets"]);

    for (const table of ["order_lines", "invoice_lines", "quote_lines"]) {
      expect(linked).toContain(
        `alter table "better_supabase"."${table}" add column asset_id uuid`,
      );
    }

    expect(linked).toContain("when 'order_line' then");
    expect(linked).toContain("when 'invoice_line' then");
    expect(linked).toContain("when 'quote_line' then");
  });

  it("transfers ownership, fits parts and moves holders on a merge", () => {
    const sql = sqlOf(["assets"], {
      subjects: { company: { table: "app.companies", idType: "uuid" } },
    });

    expect(sql).toContain('"better_supabase"."transfer_asset"(asset_id uuid');
    expect(sql).toContain('"better_supabase"."set_asset_parent"(asset_id uuid');
    expect(sql).toContain("ASSETS_PARENT_CYCLE");
    expect(sql).toContain("when 'app.companies' then array['company']");
    expect(sql).toContain(
      'update "better_supabase"."asset_assignments" x set "assignee_id" = v_keep',
    );
  });

  it("checks the location tree for cycles and other tenants", () => {
    const sql = sqlOf(["assets"]);

    expect(sql).toContain("ASSETS_LOCATION_CYCLE");
    expect(sql).toContain("asset_location_check_parent");
  });

  it("uses the app's own link column or leaves a link target out", () => {
    const sql = sqlOf(["bookings", "tasks", "invoices", "quotes", "assets"], {
      modules: {
        assets: {
          options: {
            links: {
              tasks: "customer_asset_id",
              invoiceLines: "customer_asset_id",
              quoteLines: null,
              bookingResources: null,
            },
          },
        },
      },
    });

    expect(sql).not.toContain('"tasks" add column');
    expect(sql).not.toContain('"invoice_lines" add column');
    expect(sql).not.toContain('"quote_lines" add column');
    expect(sql).not.toContain('"booking_resources" add column');
    expect(sql).toContain('where y."customer_asset_id" = ');
    expect(sql).toContain('set "customer_asset_id" = set_asset_link.asset_id');
    expect(sql).toContain("when 'task' then");
    expect(sql).toContain("when 'invoice_line' then");
    expect(sql).not.toContain("when 'quote_line' then");
    expect(sql).not.toContain("when 'booking_resource' then");
    expect(sql).toContain("'quoteLines', '[]'::jsonb");
  });

  it.each([
    ["an unknown target", { lines: null }, 'unknown key "lines"'],
    [
      "a column that is not a name",
      { tasks: "asset id" },
      "a column name or null",
    ],
    ["a value that is not text", { tasks: 1 }, "a column name or null"],
  ])("refuses links with %s", (_name, links, message) => {
    expect(() =>
      sqlOf(["tasks", "assets"], {
        modules: { assets: { options: { links } } },
      }),
    ).toThrow(message);
  });

  it("leaves out the optional tables an app maps to null", () => {
    const sql = sqlOf(["assets"], {
      modules: {
        assets: {
          tables: {
            meterReadings: null,
            dueChecks: null,
            vehicles: null,
            identifiers: null,
            depreciations: null,
          },
        },
      },
    });

    for (const table of [
      "asset_meter_readings",
      "asset_due_checks",
      "asset_vehicles",
      "asset_vehicle_reports",
      "asset_identifiers",
      "asset_depreciations",
    ]) {
      expect(sql).not.toContain(`"${table}"`);
    }

    expect(sql).not.toContain("save_asset_vehicle");
    expect(sql).not.toContain("import_meter_reading");
    expect(sql).not.toContain("import_due_check");
    expect(sql).not.toContain("import_asset_identifier");
    expect(sql).toContain("import_asset");
    expect(sql).toContain("asset_assignments");
  });

  it("refuses vehicle reports without vehicles mapped off too", () => {
    expect(() =>
      sqlOf(["assets"], {
        modules: { assets: { tables: { vehicleReports: null } } },
      }),
    ).toThrow(
      "tables.vehicleReports can be null only with tables.vehicles null",
    );
  });
});
