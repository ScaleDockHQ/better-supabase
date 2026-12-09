import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const imports = (options: Record<string, unknown> = {}): string =>
  renderBlocks(["imports"], { modules: { imports: { options } } })
    .filter((file) => file.module === "imports")
    .map((file) => file.contents)
    .join("\n");

const counts = (options: Record<string, unknown> = {}): string =>
  renderBlocks(["catalog", "inventory"], {
    modules: { inventory: { options } },
  })
    .filter((file) => file.module === "inventory")
    .map((file) => file.contents)
    .join("\n");

describe("imports pull state", () => {
  it("adds nothing while pulls is unset", () => {
    const sql = imports();

    expect(sql).not.toContain("import_pulls");
    expect(sql).not.toContain("claim_import_pull");
    expect(sql).not.toContain("import_hashes(");
  });

  it("adds the table, its read policy and the service-role functions", () => {
    const sql = imports({ pulls: "cursor" });

    expect(sql).toContain('"import_pulls"');
    expect(sql).toContain("for select");
    expect(sql).toContain("claim_import_pull");
    expect(sql).toContain("advance_import_pull");
    expect(sql).toContain("store_import_chunk");
    expect(sql).toContain("complete_import_pull");
    expect(sql).toContain("fail_import_pull");
    expect(sql).toContain("due_import_pulls");
    expect(sql).toContain("import_hashes");
    expect(sql).toContain("IMPORT_PULL_NOT_HELD");
  });

  it("takes cursor only", () => {
    expect(() => imports({ pulls: true })).toThrow(/pulls/u);
  });
});

describe("imports client hashes", () => {
  it("hashes data unless clientHash is on", () => {
    expect(imports()).not.toContain("v_item ->> 'hash'");
    expect(imports({ clientHash: true })).toContain("v_item ->> 'hash'");
  });

  it("takes a boolean", () => {
    expect(() => imports({ clientHash: "yes" })).toThrow(/clientHash/u);
  });
});

describe("imports dry run across entities", () => {
  it("holds every chunk of a dry run in one rolled-back transaction", () => {
    const sql = imports();

    expect(sql).toContain("process_import_dry_run");
    expect(sql).toContain("better_supabase.import_dry_run_hold");
    expect(sql).toContain("IMPORT_NOT_DRY_RUN");
  });
});

describe("inventory defaultCountLocation", () => {
  it("renders nothing extra while unset", () => {
    expect(counts()).not.toContain("'MAIN'");
  });

  it("creates or reactivates the default location by code", () => {
    const sql = counts({
      defaultCountLocation: { code: "MAIN", name: "Main" },
    });

    expect(sql).toContain("'MAIN'");
    expect(sql).toContain("'Main'");
  });

  it("needs a code and a name", () => {
    expect(() => counts({ defaultCountLocation: { code: "" } })).toThrow(
      "blocks.inventory.options.defaultCountLocation.code must be a non-empty string",
    );
    expect(() =>
      counts({ defaultCountLocation: { code: "MAIN", name: "" } }),
    ).toThrow(
      "blocks.inventory.options.defaultCountLocation.name must be 1 to 200 characters",
    );
  });
});
