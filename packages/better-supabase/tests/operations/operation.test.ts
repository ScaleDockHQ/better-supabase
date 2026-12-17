import type { StandardSchemaV1 } from "@standard-schema/spec";
import { describe, expect, it, vi } from "vitest";

import type { IdempotencyClaims } from "../../src/core/idempotent-write.ts";

import { operationTools } from "../../src/ai-sdk/operation.ts";
import { dbError } from "../../src/core/errors.ts";
import { OPERATION_PREFIXES } from "../../src/core/operations.ts";
import { AsyncResult, err, ok } from "../../src/core/result.ts";
import { operationTool } from "../../src/mcp/operation.ts";
import { operationRoute } from "../../src/next/operation.ts";
import {
  assetsOperations,
  blockOperations,
  bookingsOperations,
  contractsOperations,
  inventoryOperations,
  leasesOperations,
  rentalsOperations,
  subscriptionsOperations,
} from "../../src/operations/blocks.ts";
import {
  defineOperation,
  describeOperation,
  maskOperationResult,
  operationActionSpec,
  operationAuthorization,
  runOperation,
  toOperationError,
} from "../../src/operations/operation.ts";
import { operationAction } from "../../src/server/operation.ts";

function makeMemoryClaims(): IdempotencyClaims {
  const store = new Map<
    string,
    { fingerprint: string; holder: string; body?: unknown; done: boolean }
  >();

  return {
    begin({ key, fingerprint, scope }) {
      const k = `${scope}:${key}`;
      const existing = store.get(k);

      if (existing !== undefined) {
        if (existing.fingerprint !== fingerprint) {
          return new AsyncResult(
            Promise.resolve(
              ok({
                state: "mismatch" as const,
                status: null,
                body: null,
                holder: undefined,
              }),
            ),
          );
        }

        if (existing.done) {
          return new AsyncResult(
            Promise.resolve(
              ok({
                state: "replay" as const,
                status: 200,
                body: existing.body,
                holder: undefined,
              }),
            ),
          );
        }

        return new AsyncResult(
          Promise.resolve(
            ok({
              state: "running" as const,
              status: null,
              body: null,
              holder: undefined,
            }),
          ),
        );
      }

      const holder = `h-${String(store.size + 1)}`;
      store.set(k, { fingerprint, holder, done: false });

      return new AsyncResult(
        Promise.resolve(
          ok({
            state: "started" as const,
            status: null,
            body: null,
            holder,
          }),
        ),
      );
    },
    complete({ key, holder, scope, body }) {
      const k = `${scope}:${key}`;
      const existing = store.get(k);

      if (existing && existing.holder === holder) {
        existing.body = body;
        existing.done = true;
      }

      return new AsyncResult(Promise.resolve(ok(true)));
    },
    release({ key, holder, scope }) {
      const k = `${scope}:${key}`;
      const existing = store.get(k);

      if (existing && existing.holder === holder) {
        store.delete(k);
      }

      return new AsyncResult(Promise.resolve(ok(true)));
    },
  };
}

const receiveSchema: StandardSchemaV1<
  unknown,
  { readonly id: string; readonly qty: number }
> = {
  "~standard": {
    version: 1,
    vendor: "test",
    validate(value) {
      if (
        typeof value === "object" &&
        value !== null &&
        "id" in value &&
        typeof (value as { id: unknown }).id === "string" &&
        "qty" in value &&
        typeof (value as { qty: unknown }).qty === "number"
      ) {
        return {
          value: value as { readonly id: string; readonly qty: number },
        };
      }

      return {
        issues: [{ message: "Expected { id: string, qty: number }" }],
      };
    },
  },
};

describe("defineOperation and projections (O1, O7)", () => {
  it("registers operation under OPERATION_PREFIXES.operation and derives AuthorizationOperation", () => {
    const op = defineOperation({
      name: "inventory.receive",
      title: "Receive stock",
      description: "Receives a purchase order line.",
      permission: "inventory.manage",
      meta: { risk: "medium", effects: ["write"] },
      idempotent: true,
      handler: () => ok({ received: true }),
    });

    expect(op.operationKey).toBe(`${OPERATION_PREFIXES.operation}inventory.receive`);
    expect(operationAuthorization(op)).toEqual({
      permission: "inventory.manage",
      meta: { risk: "medium", effects: ["write"], title: "Receive stock" },
    });
    expect(describeOperation(op).idempotent).toBe(true);
  });

  it("shares one idempotency scope across REST and MCP so a replay executes once", async () => {
    const claims = makeMemoryClaims();
    const handler = vi.fn((input: { readonly id: string; readonly qty: number }) =>
      ok({ orderId: input.id, qty: input.qty, cost: 500 }),
    );

    const op = defineOperation({
      name: "purchase_order.receive",
      title: "Receive PO",
      description: "Receives lines on a PO.",
      input: receiveSchema,
      permission: "inventory.manage",
      idempotent: true,
      handler,
    });

    const route = operationRoute(op, {
      context: () => ({
        claims,
        callerId: "user-1",
        rowFields: {
          orderId: { read: true, write: false },
          qty: { read: true, write: false },
          cost: { read: false, write: false },
        },
      }),
    });

    const restRes = await route(
      new Request("https://example.com/api/receive", {
        method: "POST",
        headers: {
          "content-type": "application/json",
          "idempotency-key": "req-42",
        },
        body: JSON.stringify({ id: "po-1", qty: 5 }),
      }),
    );

    expect(restRes.status).toBe(200);
    expect(await restRes.json()).toEqual({
      data: { orderId: "po-1", qty: 5 },
      hidden: ["cost"],
    });
    expect(handler).toHaveBeenCalledTimes(1);

    const tool = operationTool(op, {
      context: () => ({
        claims,
        callerId: "user-1",
      }),
    });

    const mcpRes = (await tool.run(
      { id: "po-1", qty: 5, idempotencyKey: "req-42" },
      { db: {} } as never,
    )) as { readonly isError?: boolean };

    expect(mcpRes.isError).toBeUndefined();
    expect(handler).toHaveBeenCalledTimes(1);
  });

  it("projects to REST ResourceAction, automation ActionSpec, and grouped AI SDK tools with byte report", async () => {
    const opA = defineOperation({
      name: "inventory.adjust",
      title: "Adjust stock",
      description: "Adjusts stock.",
      permission: "inventory.manage",
      idempotent: true,
      meta: { risk: "medium", effects: ["write"] },
      handler: () => ok({ ok: true }),
    });
    const opB = defineOperation({
      name: "inventory.fail",
      title: "Fail stock",
      description: "Returns an error.",
      handler: () =>
        err(dbError("conflict", "Closed period", { hint: "STOCK_PERIOD_CLOSED" })),
    });

    const action = operationAction(opA);
    expect(action.method).toBe("POST");
    expect(action.path).toBe("/inventory/adjust");
    expect(action.permission).toBe("inventory.manage");

    const auto = operationActionSpec(opA);
    expect(auto.kind).toBe("inventory.adjust");

    const projected = operationTools([opA, opB], {
      group: { name: "inventory_ops", discriminator: "action" },
    });

    expect(projected.report.totalBytes).toBeGreaterThan(0);
    expect(projected.tools["inventory_ops"]).toBeDefined();

    const failRes = await projected.tools["inventory_ops"]!.execute({
      action: "inventory.fail",
    });

    expect(failRes.ok).toBe(false);
    if (!failRes.ok) {
      expect(failRes.error.code).toBe("STOCK_PERIOD_CLOSED");
    }

    const opErr = toOperationError(
      dbError("conflict", "Closed period", { hint: "STOCK_PERIOD_CLOSED" }),
    );
    expect(opErr.status).toBe(409);
  });

  it("masks unreadable fields recursively and returns sorted hidden list", () => {
    const masked = maskOperationResult(
      { id: "1", cost: 100, supplier: "Acme" },
      {
        id: { read: true, write: false },
        cost: { read: false, write: false },
        supplier: { read: false, write: false },
      },
    );

    expect(masked.data).toEqual({ id: "1" });
    expect(masked.hidden).toEqual(["cost", "supplier"]);
  });

  it("exports operations for every O7 block and filters by installed config", () => {
    expect(inventoryOperations().length).toBeGreaterThanOrEqual(5);
    expect(assetsOperations().length).toBeGreaterThanOrEqual(4);
    expect(rentalsOperations().length).toBeGreaterThanOrEqual(4);
    expect(leasesOperations().length).toBeGreaterThanOrEqual(4);
    expect(bookingsOperations().length).toBeGreaterThanOrEqual(3);
    expect(contractsOperations().length).toBeGreaterThanOrEqual(3);
    expect(subscriptionsOperations().length).toBeGreaterThanOrEqual(5);

    const installed = blockOperations({
      blocks: { inventory: {}, assets: {} },
    });
    expect(installed.map((o) => o.name)).toContain("inventory.receive");
    expect(installed.map((o) => o.name)).toContain("assets.hold");
    expect(installed.map((o) => o.name)).not.toContain("leases.activate");
  });

  it("rejects invalid input through runOperation", async () => {
    const op = defineOperation({
      name: "inventory.test",
      title: "Test",
      description: "Test op",
      input: receiveSchema,
      handler: () => ok(true),
    });

    const res = await runOperation(op, { bad: true });
    expect(res.ok).toBe(false);
    if (!res.ok) {
      expect(res.error.kind).toBe("validation");
    }
  });
});
