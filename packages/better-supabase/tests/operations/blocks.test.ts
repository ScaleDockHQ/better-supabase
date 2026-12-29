import { describe, expect, it } from "vitest";

import { resolveConfig } from "../../src/config/index.ts";
import { blockOperations } from "../../src/operations/blocks.ts";
import { listOperations } from "../../src/sql/listings.ts";

const SUBSCRIPTIONS = [
  "subscriptions.activate",
  "subscriptions.change_quantity",
  "subscriptions.pause",
  "subscriptions.resume",
  "subscriptions.close",
];

const namesOf = (config: Parameters<typeof blockOperations>[0]): string[] =>
  blockOperations(config).map((operation) => operation.name);

describe("blockOperations", () => {
  it.each([
    ["a list of names", { blocks: ["subscriptions"] }],
    [
      "a list of names with sql defaults",
      { blocks: ["subscriptions"], sql: { schema: "app_blocks" } },
    ],
    ["a list of objects", { blocks: [{ block: "subscriptions" }] }],
    ["a map by name", { blocks: { subscriptions: {} } }],
  ])("returns a block's operations for %s", (_form, input) => {
    // SAFETY: each case is a form of `blocks` the config accepts.
    expect(namesOf(resolveConfig(input as never, "/app"))).toEqual(
      SUBSCRIPTIONS,
    );
  });

  it("returns a renamed block's operations once", () => {
    const config = resolveConfig(
      {
        blocks: {
          subscriptions: {},
          licenses: {
            block: "subscriptions",
            entities: { subscription: "license" },
          },
        },
      } as never,
      "/app",
    );

    expect(namesOf(config)).toEqual(SUBSCRIPTIONS);
  });

  it("returns nothing for blocks without operations or no blocks", () => {
    expect(namesOf(resolveConfig({ blocks: ["audit"] }, "/app"))).toEqual([]);
    expect(namesOf(resolveConfig({}, "/app"))).toEqual([]);
  });

  it("reads the keys of blocks for an object without blockNames", () => {
    expect(namesOf({ blocks: { subscriptions: {} } })).toEqual(SUBSCRIPTIONS);
  });
});

describe("listOperations", () => {
  it("lists the key each operation checks, as the config names it", () => {
    const config = resolveConfig(
      {
        blocks: [
          { block: "inventory", permissions: { purchase: "stock.buy" } },
        ],
      } as never,
      "/app",
    );

    const keys = Object.fromEntries(
      listOperations(config).map(({ name, permission }) => [name, permission]),
    );

    expect(keys["inventory.receive"]).toBe("stock.buy");
    expect(keys["inventory.adjust"]).toBe("inventory.manage");
  });
});
