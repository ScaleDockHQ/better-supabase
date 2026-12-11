import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const schemaOf = (owner: unknown): string =>
  renderBlocks(["assets"], { modules: { assets: { options: { owner } } } })
    .filter((file) => file.kind === "schema" && file.module === "assets")
    .map((file) => file.contents)
    .join("\n");

describe("the assets owner option", () => {
  it.each([
    ["a string", "customer", "must be { type, references?, tenant?, idType? }"],
    ["no type", { references: "public.customers" }, "must be { type"],
    [
      "an upper case type",
      { type: "Customer" },
      ".type must be a lowercase record type",
    ],
    ["an unknown key", { type: "customer", table: "x" }, 'unknown key "table"'],
    [
      "a references that is not text",
      { type: "customer", references: 1 },
      ".references must be",
    ],
    [
      "a tenant that is not a column name",
      { type: "customer", references: "public.customers", tenant: "org id" },
      ".tenant must be a column name",
    ],
    [
      "a tenant without references",
      { type: "customer", tenant: "organization_id" },
      ".tenant needs references",
    ],
    [
      "an unknown id type",
      { type: "customer", idType: "int" },
      ".idType must be uuid, text or bigint",
    ],
  ])("refuses %s", (_name, owner, message) => {
    expect(() => schemaOf(owner)).toThrow(message);
  });

  it("keeps a plain owner column without references", () => {
    const sql = schemaOf({ type: "customer", idType: "text" });

    expect(sql).toMatch(/"owner_id" text,/u);
    expect(sql).not.toMatch(/"owner_id" text references/u);
    expect(sql).toContain("asset_ownerships");
  });

  it("references the owner table and checks its tenant", () => {
    const sql = schemaOf({
      type: "customer",
      references: "public.customers",
      tenant: "organization_id",
      idType: "bigint",
    });

    expect(sql).toMatch(
      /"owner_id" bigint references "public"\."customers" \(id\) on delete set null/u,
    );
    expect(sql).toContain("organization_id");
  });

  it("renders nothing for the history without an owner", () => {
    expect(schemaOf(undefined)).not.toContain("asset_ownerships");
  });
});
