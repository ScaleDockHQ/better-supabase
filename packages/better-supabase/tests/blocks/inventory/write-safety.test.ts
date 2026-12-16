import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import { createInventory } from "../../../src/blocks/inventory/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const ORDER = {
  organizationId: "org-1",
  input: { locationId: "l1", currency: "EUR", lines: [] },
};

function claims(state: "started" | "replay", completed: string[]) {
  return {
    begin: ({ key }) =>
      AsyncResult.ok({
        state,
        status: 200,
        body: { id: `first-${key}` },
        holder: "h",
      }),
    complete: ({ key }) => {
      completed.push(key);

      return AsyncResult.ok(true);
    },
    release: () => AsyncResult.ok(true),
  } satisfies IdempotencyClaims;
}

describe("inventory write safety", () => {
  it.each([
    ["started", "po1", 1, ["k1"]],
    ["replay", "first-k1", 0, []],
  ] as const)(
    "saves a purchase order once per key (%s)",
    async (state, id, calls, done) => {
      const sent: string[] = [];
      const completed: string[] = [];

      const inventory = createInventory({
        transport: {
          call: (_schema, fn) => {
            sent.push(fn);

            return Promise.resolve({ id: "po1" });
          },
        },
        idempotency: claims(state, completed),
      });

      const saved = await inventory
        .savePurchaseOrder({ ...ORDER, idempotencyKey: "k1" })
        .orThrow();

      expect(saved.id).toBe(id);
      expect(sent).toHaveLength(calls);
      expect(completed).toEqual(done);
    },
  );
});
