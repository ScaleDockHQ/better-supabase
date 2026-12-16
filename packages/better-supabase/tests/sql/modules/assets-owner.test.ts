import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const schemaOf = (owner: unknown): string =>
  renderBlocks(["assets"], { modules: { assets: { options: { owner } } } })
    .filter((file) => file.kind === "schema" && file.module === "assets")
    .map((file) => file.contents)
    .join("\n");

describe("the assets owner option", () => {
  it.each([
    [
      "a string",
      "customer",
      "must be { type, references?, tenant?, idType?, name? }",
    ],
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
    [
      "a name without references",
      { type: "customer", name: "name" },
      ".name needs references",
    ],
  ])("refuses %s", (_name, owner, message) => {
    expect(() => schemaOf(owner)).toThrow(message);
  });

  it.each([
    [
      "without an owner",
      undefined,
      { owners: "public.ids" },
      "needs blocks.assets.options.owner",
    ],
    [
      "a bare function name",
      { type: "customer" },
      { owners: "ids" },
      '"schema.function"',
    ],
    [
      "an unknown key",
      { type: "customer" },
      { owners: "public.ids", read: true },
      'unknown key "read"',
    ],
    [
      "a non-boolean update",
      { type: "customer" },
      { owners: "public.ids", update: "yes" },
      ".update must be a boolean",
    ],
    [
      "an unknown history",
      { type: "customer" },
      { owners: "public.ids", history: "mine" },
      '.history must be "own" or "all"',
    ],
  ])("refuses ownerAccess %s", (_name, owner, ownerAccess, message) => {
    expect(() =>
      renderBlocks(["assets"], {
        modules: { assets: { options: { owner, ownerAccess } } },
      }),
    ).toThrow(message);
  });

  it("adds the owner's function to the read policy", () => {
    const sql = renderBlocks(["assets"], {
      modules: {
        assets: {
          options: {
            owner: { type: "customer" },
            ownerAccess: { owners: "portal.customer_ids" },
          },
        },
      },
    })
      .filter((file) => file.kind === "schema" && file.module === "assets")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain(
      '"owner_id" = any(array(select "portal"."customer_ids"()))',
    );
    expect(sql).not.toContain("jsonb_object_keys(update_asset.patch)");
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

  it("limits an owner to its own ownership periods unless history is all", () => {
    const render = (history?: "own" | "all") =>
      renderBlocks(["assets"], {
        modules: {
          assets: {
            options: {
              owner: { type: "customer" },
              ownerAccess: {
                owners: "portal.customer_ids",
                ...(history === undefined ? {} : { history }),
              },
            },
          },
        },
      })
        .filter((file) => file.kind === "schema" && file.module === "assets")
        .map((file) => file.contents)
        .join("\n");

    const own =
      'p.owner_id::text = any(array(select o::text from "portal"."customer_ids"() o))';

    const policy =
      '"owner_id"::text = any(array(select o::text from "portal"."customer_ids"() o))';

    expect(render()).toContain(own);
    expect(render()).toContain(policy);
    expect(render("own")).toContain(own);
    expect(render("all")).not.toContain(own);
    expect(render("all")).not.toContain(policy);
  });
});
