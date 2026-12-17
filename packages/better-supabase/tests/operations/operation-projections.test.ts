import * as v from "valibot";
import { describe, expect, it, vi } from "vitest";

import { operationTools as aiOperationTools } from "../../src/ai-sdk/operation.ts";
import { resolveConfig } from "../../src/config/resolve.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../src/core/result.ts";
import { operationTool as mcpOperationTool } from "../../src/mcp/operation.ts";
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
  extractIdempotencyKey,
  maskOperationResult,
  operationActionSpec,
  operationAuthorization,
  runOperation,
  toOperationError,
} from "../../src/operations/operation.ts";
import { operationAction } from "../../src/server/operation.ts";
import { listOperations } from "../../src/sql/listings.ts";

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
    expect(
      await groupTool.execute({
        action: "items.update",
        input: { id: "g2" },
        idempotencyKey: "k-ai",
      }),
    ).toMatchObject({ ok: true });
    expect(await groupTool.execute("not-an-object")).toMatchObject({
      ok: false,
    });
    expect(await groupTool.execute({ action: 42 })).toMatchObject({
      ok: false,
    });
    expect(await groupTool.execute({ action: "unknown" })).toMatchObject({
      ok: false,
    });

    const richOp = defineOperation({
      name: "items.rich",
      title: "Rich",
      description: "Rich op.",
      meta: { risk: "high", effects: ["write"] },
      idempotent: false,
      handler: (raw) => ok(raw),
    });

    const richGrouped = aiOperationTools([richOp], { group: { name: "rich" } });

    expect(
      await Object.values(richGrouped.tools)[0]!.execute({
        action: "items.rich",
        input: { ok: true },
      }),
    ).toMatchObject({ ok: true });

    const richSingle = aiOperationTools([richOp]);

    expect(
      await Object.values(richSingle.tools)[0]!.execute("primitive-arg"),
    ).toMatchObject({ ok: true, data: "primitive-arg" });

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

  it("covers defineOperation validation, maskOperationResult, toOperationError, describeOperation, and all block operation sets", async () => {
    expect(() =>
      defineOperation({
        name: "Invalid Name!",
        title: "Bad",
        description: "Bad",
        handler: () => ok(true),
      }),
    ).toThrow(TypeError);

    const openOp = defineOperation({
      name: "items.list",
      title: "List items",
      description: "Lists items.",
      method: "GET",
      handler: () => ok([{ id: "1", secret: "x" }, "plain"]),
    });

    expect(operationAuthorization(openOp)).toBeUndefined();

    const approvedOp = defineOperation({
      name: "items.approve",
      title: "Approve",
      description: "Approves.",
      permission: "items.approve",
      approval: { steps: [{ role: "manager" }] },
      subject: { type: "item", id: (input: { id: string }) => input.id },
      handler: (input: { id: string }) => ok(input),
    });

    expect(operationAuthorization(approvedOp)).toMatchObject({
      permission: "items.approve",
      approval: { steps: [{ role: "manager" }] },
    });

    expect(describeOperation(approvedOp)).toMatchObject({
      name: "items.approve",
      idempotent: false,
      expectedVersion: false,
    });

    expect(toOperationError(dbError("conflict", "dup"))).toMatchObject({
      kind: "conflict",
    });

    expect(maskOperationResult(null, hideSecret)).toEqual({
      data: null,
      hidden: [],
    });
    expect(maskOperationResult("str", hideSecret)).toEqual({
      data: "str",
      hidden: [],
    });
    expect(
      maskOperationResult([{ id: "1", secret: "s" }, "raw"], hideSecret),
    ).toEqual({ data: [{ id: "1" }, "raw"], hidden: ["secret"] });

    const getRes = await runOperation(openOp, undefined, {
      rowFields: hideSecret,
    });

    expect(getRes).toMatchObject({
      ok: true,
      data: { data: [{ id: "1" }, "plain"], hidden: ["secret"] },
    });

    const authGet = await runOperation(
      approvedOp,
      { id: "i1" },
      {
        actor: { kind: "agent", id: "a1" },
        authorizer: {
          apiVersion: 1,
          name: "test",
          key: (r: string) => r,
          evaluate: () => ({ outcome: "granted" }),
        },
      },
    );

    expect(authGet.ok).toBe(true);

    // Exercise idempotentCall branch (first run + replay)
    const store = new Map<string, { fingerprint: string; body: unknown }>();

    const claims = {
      begin: ({ key, fingerprint }: { key: string; fingerprint: string }) => {
        const hit = store.get(key);

        if (hit !== undefined) {
          return new AsyncResult(
            Promise.resolve(
              ok({
                state: "replay" as const,
                status: 200,
                body: hit.body,
                holder: undefined,
              }),
            ),
          );
        }

        store.set(key, { fingerprint, body: null });

        return new AsyncResult(
          Promise.resolve(
            ok({
              state: "started" as const,
              status: null,
              body: null,
              holder: "h1",
            }),
          ),
        );
      },
      complete: ({ key, body }: { key: string; body: unknown }) => {
        const hit = store.get(key);

        if (hit !== undefined) {
          hit.body = body;
        }

        return new AsyncResult(Promise.resolve(ok(true)));
      },
      release: () => new AsyncResult(Promise.resolve(ok(true))),
    };

    const first = await runOperation(
      sampleOp,
      { id: "id-1" },
      { idempotencyKey: "k-idem", claims, callerId: "c1" },
    );

    expect(first).toMatchObject({ ok: true, data: { data: { id: "id-1" } } });

    const second = await runOperation(
      sampleOp,
      { id: "id-1" },
      { idempotencyKey: "k-idem", claims, callerId: "c1" },
    );

    expect(second).toMatchObject({ ok: true, data: { replayed: true } });

    // Exercise every block operation helper + blockOperations + listOperations
    expect(assetsOperations().length).toBeGreaterThan(0);
    expect(rentalsOperations().length).toBeGreaterThan(0);
    expect(leasesOperations().length).toBeGreaterThan(0);
    expect(bookingsOperations().length).toBeGreaterThan(0);
    expect(contractsOperations().length).toBeGreaterThan(0);
    expect(subscriptionsOperations().length).toBeGreaterThan(0);

    const allOps = blockOperations({
      blocks: {
        inventory: {},
        assets: {},
        rentals: {},
        leases: {},
        bookings: {},
        contracts: {},
        subscriptions: {},
        unknownBlock: {},
      },
    });

    expect(allOps.length).toBeGreaterThan(10);

    const cfg = resolveConfig(
      { blocks: { inventory: {}, assets: {}, leases: {} } },
      ".",
    );

    expect(listOperations(cfg).length).toBeGreaterThan(0);
  });
});
