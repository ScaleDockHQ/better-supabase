import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

type Layout = Parameters<typeof renderBlocks>[1];

const sqlOf = (options: Record<string, unknown> = {}): string =>
  renderBlocks(["memberships", "permissions", "custom-objects"], {
    modules: { "custom-objects": { options } },
  } satisfies Layout)
    .filter((file) => file.module === "custom-objects")
    .map((file) => file.contents)
    .join("\n");

describe("custom-objects module", () => {
  it("keeps records in one jsonb table with side tables for unique and indexed values", () => {
    const sql = sqlOf();

    expect(sql).toContain(
      'create table "better_supabase"."custom_object_records"',
    );
    expect(sql).toContain('using gin ("data" jsonb_path_ops)');
    expect(sql).toContain('primary key ("tenant_id", "field_id", "value")');
    expect(sql).toContain(
      'on "better_supabase"."custom_object_index_values" ("field_id", "value_number", "record_id")',
    );
    expect(sql).toContain(
      'alter table "better_supabase"."custom_object_unique_values" enable row level security',
    );
    expect(sql).toContain("before insert or update");
    expect(sql).not.toMatch(/execute\s+format\('(create|alter|drop) /iu);
  });

  it("caps objects and fields by its options", () => {
    expect(sqlOf()).toContain("at most 50 live custom objects");
    expect(sqlOf()).toContain("at most 200 fields");

    const capped = sqlOf({ maxObjects: 3, maxFields: 12 });

    expect(capped).toContain("at most 3 live custom objects");
    expect(capped).toContain("at most 12 fields");
    expect(() => sqlOf({ maxObjects: 0 })).toThrow(
      /maxObjects must be a whole number from 1 to 10000/u,
    );
  });

  it("checks the tenant keys, and the object scope when one is set", () => {
    const sql = sqlOf();

    expect(sql).toContain("custom_objects.manage");
    expect(sql).toContain("custom_objects.write");
    expect(sql).not.toContain("better_supabase.can('custom_object'");

    const scoped = sqlOf({ objectScope: "custom_object" });

    expect(scoped).toContain(
      `better_supabase.can('custom_object', "id"::text, 'custom_objects.read')`,
    );
    expect(() => sqlOf({ objectScope: "Not A Scope" })).toThrow(
      /objectScope must be a scope name/u,
    );
  });
});
