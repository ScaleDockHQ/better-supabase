import { describe, expect, it } from "vitest";

import { blockOperations } from "../../src/operations/blocks.ts";
import { runOperation } from "../../src/operations/operation.ts";
import { renderBlocks } from "../../src/sql/render.ts";

const BLOCKS = [
  "inventory",
  "assets",
  "rentals",
  "leases",
  "bookings",
  "contracts",
  "subscriptions",
  "invoices",
];

const sql = renderBlocks(BLOCKS, {
  modules: { assets: { options: { holds: true } } },
})
  .map((file) => file.contents)
  .join("\n");

/** The argument names of a function the blocks render, or undefined. */
function argumentsOf(fn: string): string[] | undefined {
  const [, rest] = sql.split(
    new RegExp(`create or replace function "?better_supabase"?\\."?${fn}"?\\(`),
  );

  return rest
    ?.slice(0, rest.search(/\)\s*\nreturns/))
    .split(",")
    .map((argument) => argument.trim().split(" ")[0] ?? "")
    .filter((name) => name !== "");
}

const operations = blockOperations({
  blocks: Object.fromEntries(BLOCKS.map((block) => [block, {}])),
});

describe("block operations and their SQL functions", () => {
  it.each(operations.map((operation) => [operation.name, operation] as const))(
    "%s calls a function that takes what a keyed call sends",
    async (_name, operation) => {
      const calls: { fn: string; args: string[] }[] = [];

      await runOperation(
        operation,
        {},
        {
          idempotencyKey: "k1",
          db: {
            rpc: (fn, args = {}) => {
              calls.push({ fn, args: Object.keys(args) });

              return Promise.resolve({ data: {}, error: null });
            },
          },
        },
      );

      const [call] = calls;
      const accepted = argumentsOf(call?.fn ?? "");

      expect(accepted, `${call?.fn} is not rendered`).toBeDefined();

      // The key is sent exactly when the function can take it.
      expect(call?.args).toEqual(
        accepted?.includes("idempotency_key") ? ["idempotency_key"] : [],
      );
    },
  );
});
