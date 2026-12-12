import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const NAMES = [
  "memberships",
  "permissions",
  "subjects",
  "ledger",
  "stored-value",
];

const sqlOf = (names: readonly string[] = NAMES): string =>
  renderBlocks(names, {})
    .filter((file) => file.module === "stored-value")
    .map((file) => file.contents)
    .join("\n");

describe("stored-value module", () => {
  it("renders", () => {
    expect(sqlOf().length).toBeGreaterThan(1000);
  });
});
