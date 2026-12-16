import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const NAMES = ["memberships", "permissions", "usage", "credits"];

const sqlOf = (names: readonly string[] = NAMES): string =>
  renderBlocks(names, {})
    .filter((file) => file.module === "credits")
    .map((file) => file.contents)
    .join("\n");

describe("credits module", () => {
  it("renders its tables and the usage trigger", () => {
    const sql = sqlOf();

    expect(sql).toContain("credit_grants");
    expect(sql).toContain("credit_usage_consume");
  });

  it("posts to the ledger only when the ledger is installed", () => {
    expect(sqlOf()).not.toContain("ledger_post");
    expect(
      sqlOf([
        "memberships",
        "permissions",
        "subjects",
        "ledger",
        "usage",
        "credits",
      ]),
    ).toContain("ledger_post");
  });
});
