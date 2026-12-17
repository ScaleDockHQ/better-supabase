import { describe, expect, it } from "vitest";

import type {
  CustomObject,
  CustomObjectField,
} from "../../../src/blocks/custom-objects/index.ts";

import { customObjectSql } from "../../../src/blocks/custom-objects/index.ts";

const AT = Temporal.Instant.from("2026-12-01T10:00:00Z");

const field = (
  key: string,
  type: CustomObjectField["type"],
  extra: Partial<CustomObjectField> = {},
): CustomObjectField => ({
  id: key,
  key,
  label: key,
  type,
  settings: {},
  target: undefined,
  required: false,
  unique: false,
  indexed: false,
  position: 0,
  archivedAt: undefined,
  createdAt: AT,
  updatedAt: AT,
  ...extra,
});

const VEHICLE: CustomObject = {
  id: "obj",
  organizationId: "o",
  key: "vehicle",
  singularLabel: "Vehicle",
  pluralLabel: "Vehicles",
  icon: undefined,
  titleField: "plate",
  version: 4,
  archivedAt: undefined,
  createdBy: undefined,
  createdAt: AT,
  updatedAt: AT,
  fields: [
    field("plate", "text", { required: true, unique: true }),
    field("mileage", "number", { indexed: true }),
    field("fuel", "select", {
      settings: { options: [{ value: "diesel" }, { value: "o'hare" }] },
    }),
    field("tags", "multi_select", { settings: { options: [{ value: "a" }] } }),
    field("price", "money", { settings: { currency: "EUR" } }),
    field("owner", "relation", { target: "customer" }),
    field("old", "text", { archivedAt: AT }),
  ],
};

describe("customObjectSql", () => {
  it("writes a table with a column per live field and its constraints", () => {
    const sql = customObjectSql({ object: VEHICLE });

    expect(sql).toContain('create table "public"."vehicles" (');
    expect(sql).toContain('  "plate" text not null');
    expect(sql).toContain('  "mileage" numeric');
    expect(sql).toContain('  "tags" text[]');
    expect(sql).toContain('  "price" bigint');
    expect(sql).toContain(
      `  "price_currency" text default 'EUR' check ("price_currency" = 'EUR')`,
    );
    expect(sql).toContain(`  check ("fuel" in ('diesel', 'o''hare'))`);
    expect(sql).toContain(`  check ("tags" <@ array['a']::text[])`);
    expect(sql).toContain('  unique (organization_id, "plate")');
    expect(sql).toContain(
      'create index "vehicles_mileage_idx" on "public"."vehicles" (organization_id, "mileage");',
    );
    expect(sql).toContain(
      'alter table "public"."vehicles" enable row level security;',
    );
    expect(sql).toContain(
      `comment on column "public"."vehicles"."owner" is 'owner: relation to customer';`,
    );
    expect(sql).not.toContain('"old"');
  });

  it("takes a schema and a table name", () => {
    expect(
      customObjectSql({ object: VEHICLE, schema: "fleet", table: "cars" }),
    ).toContain('create table "fleet"."cars" (');
  });
});
