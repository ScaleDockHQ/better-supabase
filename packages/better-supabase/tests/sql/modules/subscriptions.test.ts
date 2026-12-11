import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const NAMES = [
  "memberships",
  "permissions",
  "subjects",
  "state-machine",
  "ledger",
  "invoices",
  "subscriptions",
];

const sqlOf = (): string =>
  renderBlocks(NAMES, {})
    .filter((file) => file.module === "subscriptions")
    .map((file) => file.contents)
    .join("\n");

describe("subscriptions module", () => {
  it("renders", () => {
    expect(sqlOf().length).toBeGreaterThan(1000);
  });
});
