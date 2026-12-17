import * as v from "valibot";
import { describe, expect, it, vi } from "vitest";

import { operationTools as aiOperationTools } from "../../src/ai-sdk/operation.ts";
import { dbError } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import { operationTool as mcpOperationTool } from "../../src/mcp/operation.ts";
import { operationRoute } from "../../src/next/operation.ts";
import { inventoryOperations } from "../../src/operations/blocks.ts";
import {
  defineOperation,
  extractIdempotencyKey,
  operationActionSpec,
  runOperation,
} from "../../src/operations/operation.ts";
import { operationAction } from "../../src/server/operation.ts";

describe("operation projections and runtime branches", () => {
  const sampleOp = defineOperation({
    name: "items.update",
    title: "Update item",
    description: "Updates one item.",
    input: v.object({ id: v.string(), count: v.optional(v.number()) }),
    output: v.object({ id: v.string(), secret: v.optional(v.string()) }),
    permission: "items.write",
    enforcement: "rls",
    status: 201,
    emits: ["item.updated"],
    idempotent: true,
    handler: (input) => {
      if (input.id === "fail") {
        return err(dbError("conflict", "conflict"));
      }

      if (input.id === "throw-db") {
        return Promise.reject(dbError("forbidden", "thrown db error"));
      }

      if (input.id === "throw-raw") {
        throw new Error("boom");
      }

      if (input.id === "bad-output") {
        // SAFETY: intentional invalid output to test output schema validation.
        return ok({ id: 123 } as unknown as { id: string });
      }

      return ok({ id: input.id, secret: "s3cr3t" });
    },
  });

  const hideSecret = { secret: { read: false, write: false } } as const;

  it("extracts idempotency keys from Headers and Request", () => {
    expect(extractIdempotencyKey(undefined)).toBeUndefined();
    expect(
      extractIdempotencyKey(new Headers({ "Idempotency-Key": "  k1  " })),
    ).toBe("k1");
    expect(
      extractIdempotencyKey(new Headers({ "idempotency-key": "   " })),
    ).toBeUndefined();
    expect(
      extractIdempotencyKey(
        new Request("https://example.com", {
          headers: { "idempotency-key": "k2" },
        }),
      ),
    ).toBe("k2");
  });

  it("covers runOperation error, throw, output validation and automation action spec", async () => {
    expect((await runOperation(sampleOp, { id: "fail" }, {})).ok).toBe(false);
    expect((await runOperation(sampleOp, { id: "throw-db" }, {})).ok).toBe(
      false,
    );
    expect((await runOperation(sampleOp, { id: "throw-raw" }, {})).ok).toBe(
      false,
    );
    expect((await runOperation(sampleOp, { id: "bad-output" }, {})).ok).toBe(
      false,
    );

    const masked = await runOperation(
      sampleOp,
      { id: "ok" },
      { rowFields: hideSecret },
    );

    expect(masked).toMatchObject({ ok: true, data: { hidden: ["secret"] } });

    const spec = operationActionSpec(sampleOp, {
      context: () => ({ organizationId: "org-1" }),
    });

    const specOk = await spec.run({
      key: "idem-1",
      action: { kind: "items.update", config: { id: "a1" } },
      context: { organizationId: "org-2", payload: {} },
    } as never);

    expect(specOk.ok).toBe(true);

    const specErr = await spec.run({
      key: "idem-2",
      action: { kind: "items.update", config: { id: "fail" } },
      context: { organizationId: "org-2", payload: {} },
    } as never);

    expect(specErr.ok).toBe(false);
  });

  it("covers operationAction (server REST projection)", async () => {
    const action = operationAction(sampleOp, {
      context: () => ({ idempotencyKey: "k-rest" }),
    });

    const okRes = await action.handler(
      {
        db: {},
        context: { tenantId: "org-1", userId: "user-1" },
        request: new Request("https://example.com", { method: "POST" }),
      } as never,
      { data: { id: "r1" }, query: {} } as never,
    );

    expect(okRes).toEqual({ id: "r1", secret: "s3cr3t" });

    const byId = await action.handler(
      {
        db: {},
        context: {},
        request: new Request("https://example.com", { method: "POST" }),
      } as never,
      { id: "r2", query: {} } as never,
    );

    expect(byId).toEqual({ id: "r2", secret: "s3cr3t" });

    const byQuery = await action.handler(
      {
        db: {},
        context: {},
        request: new Request("https://example.com", { method: "POST" }),
      } as never,
      { query: { id: "r3" } } as never,
    );

    expect(byQuery).toEqual({ id: "r3", secret: "s3cr3t" });

    const errRes = await action.handler(
      {
        db: {},
        context: {},
        request: new Request("https://example.com", { method: "POST" }),
      } as never,
      { data: { id: "fail" }, query: {} } as never,
    );

    expect(errRes).toMatchObject({ ok: false });

    const maskedAction = operationAction(sampleOp, {
      status: 200,
      context: () => ({ rowFields: hideSecret }),
    });

    const maskedRes = await maskedAction.handler(
      {
        db: {},
        context: {},
        request: new Request("https://example.com", { method: "POST" }),
      } as never,
      { data: { id: "r4" }, query: {} } as never,
    );

    expect(maskedRes).toMatchObject({ hidden: ["secret"] });
  });

  it("covers operationRoute (Next.js App Router projection)", async () => {
    const handler = operationRoute(sampleOp, {
      context: () => ({ rowFields: hideSecret }),
    });

    const getRes = await handler(
      new Request("https://example.com/items?id=g1", { method: "GET" }),
      { params: Promise.resolve({ id: "g1" }) },
    );

    expect(getRes.status).toBe(201);

    const postMerged = await handler(
      new Request("https://example.com/items", {
        method: "POST",
        body: JSON.stringify({ count: 2 }),
      }),
      { params: { id: "p1" } },
    );

    expect(postMerged.status).toBe(201);

    const postEmpty = await handler(
      new Request("https://example.com/items", { method: "POST" }),
      { params: { id: "p2" } },
    );

    expect(postEmpty.status).toBe(201);

    const badJson = await handler(
      new Request("https://example.com/items", {
        method: "POST",
        body: "{not-json",
      }),
    );

    expect(badJson.status).toBe(422);

    const failRes = await handler(
      new Request("https://example.com/items", {
        method: "POST",
        body: JSON.stringify({ id: "fail" }),
      }),
    );

    expect(failRes.status).toBe(409);

    const noContent = operationRoute(sampleOp, { status: 204 });

    const ncRes = await noContent(
      new Request("https://example.com/items", {
        method: "POST",
        body: JSON.stringify({ id: "p3" }),
      }),
    );

    expect(ncRes.status).toBe(204);
  });

  it("covers MCP and AI SDK operationTool projections", async () => {
    const mcp = mcpOperationTool(sampleOp, {
      context: () => ({ rowFields: hideSecret }),
    });

    const mcpOk = await mcp.run(
      { id: "m1", idempotencyKey: "mk1" },
      {} as never,
    );

    expect(mcpOk).not.toMatchObject({ isError: true });

    const mcpErr = await mcp.run({ id: "fail" }, {} as never);

    expect(mcpErr).toMatchObject({ isError: true });

    const mcpNonObj = await mcp.run("raw", {} as never);

    expect(mcpNonObj).toMatchObject({ isError: true });

    const { tools } = aiOperationTools([sampleOp], {
      context: () => ({ rowFields: hideSecret }),
    });

    const ai = Object.values(tools)[0]!;

    const aiOk = await ai.execute({ id: "a1" });

    expect(aiOk).toMatchObject({ hidden: ["secret"] });

    const aiErr = await ai.execute({ id: "fail" });

    expect(aiErr).toMatchObject({ ok: false });

    const grouped = aiOperationTools([sampleOp], {
      group: { name: "items", description: "Item ops" },
      context: () => ({ rowFields: hideSecret }),
    });

    const groupTool = Object.values(grouped.tools)[0]!;

    expect(
      await groupTool.execute({ action: "items.update", id: "g1" }),
    ).toMatchObject({ ok: true });
    expect(await groupTool.execute({ action: "unknown" })).toMatchObject({
      ok: false,
    });

    const denied = await runOperation(
      sampleOp,
      { id: "ok" },
      {
        authorizer: {
          apiVersion: 1,
          name: "test",
          key: (r: string) => r,
          evaluate: () => ({ outcome: "denied" }),
        },
      },
    );

    expect(denied.ok).toBe(false);

    const allowed = await runOperation(
      sampleOp,
      { id: "ok" },
      {
        authorizer: {
          apiVersion: 1,
          name: "test",
          key: (r: string) => r,
          evaluate: () => ({ outcome: "granted" }),
        },
      },
    );

    expect(allowed.ok).toBe(true);
  });

  it("covers blockOperations RPC invocation, errors, and hooks", async () => {
    const [adjust] = inventoryOperations({
      permissions: { "inventory.adjust": "custom.perm" },
    });

    expect(adjust?.permission).toBe("custom.perm");

    const missingDb = await runOperation(adjust!, { variant_id: "v1" }, {});

    expect(missingDb.ok).toBe(false);

    const rpc = vi
      .fn()
      .mockResolvedValueOnce({ data: { level: 10 }, error: null })
      .mockResolvedValueOnce({
        data: null,
        error: dbError("conflict", "already used"),
      })
      .mockResolvedValueOnce({ data: null, error: { message: "pg err" } })
      .mockResolvedValueOnce({ data: null, error: "raw err" });

    const okCall = await runOperation(
      adjust!,
      { variant_id: "v1" },
      { db: { rpc }, idempotencyKey: "k1" },
    );

    expect(okCall.ok).toBe(true);
    expect(rpc).toHaveBeenCalledWith("adjust_stock", {
      variant_id: "v1",
      idempotency_key: "k1",
    });

    expect(
      (await runOperation(adjust!, { variant_id: "v1" }, { db: { rpc } })).ok,
    ).toBe(false);
    expect(
      (await runOperation(adjust!, { variant_id: "v1" }, { db: { rpc } })).ok,
    ).toBe(false);
    expect(
      (await runOperation(adjust!, { variant_id: "v1" }, { db: { rpc } })).ok,
    ).toBe(false);
  });
});
