import { beforeEach, describe, expect, expectTypeOf, it, vi } from "vitest";

import { createSupabase } from "../../src/core/define.ts";
import { memoryDurableCacheStore } from "../../src/core/durable-cache.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult, ok } from "../../src/core/result.ts";
import { createNext, createNextActions } from "../../src/next/index.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

const mocks = vi.hoisted(() => ({
  headers: new Headers(),
  after: vi.fn<(work: () => unknown) => void>(),
}));

vi.mock(import("next/headers.js"), () => ({
  headers: () => Promise.resolve(mocks.headers),
  cookies: () => Promise.resolve({ set: vi.fn(), getAll: () => [] } as never),
}));

vi.mock(import("next/server.js"), async (original) => ({
  ...(await original()),
  after: mocks.after as never,
}));

vi.mock(import("next/cache.js"), () => ({
  updateTag: vi.fn(),
  revalidateTag: vi.fn(),
  refresh: vi.fn(),
  cacheTag: vi.fn(),
  cacheLife: () => undefined,
  io: () => Promise.resolve(),
}));

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";
const signer = await createTestSigner();
const refuseAll = vi.fn<() => undefined | ReturnType<typeof dbError>>();

const serverOptions = {
  env: {
    url: PROJECT_URL,
    publishableKey: "sb_publishable_test",
    jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
  },
  auth: { jwks: signer.jwks },
};

const bsb = createNext(createSupabase(schema), {
  ...serverOptions,
  actions: {
    envelope: (outcome) => ({
      message: outcome.ok ? "Saved" : outcome.error.message,
    }),
    guard: () => refuseAll(),
    from: (value) =>
      typeof value === "object" && value !== null && "boxed" in value
        ? { ok: true, data: value.boxed }
        : undefined,
  },
});

beforeEach(async () => {
  refuseAll.mockReset();
  mocks.after.mockReset();
  mocks.headers = new Headers({
    authorization: `Bearer ${await signer.sign({
      sub: "11111111-1111-4111-8111-111111111111",
    })}`,
  });
});

describe("NextOptions.actions", () => {
  it("adds the envelope to a success and types it", async () => {
    const act = bsb.action({}, () => "done" as const);
    const outcome = await act(undefined);

    expect(outcome).toEqual({
      ok: true,
      data: "done",
      error: null,
      message: "Saved",
    });

    expectTypeOf(outcome.message).toBeString();
  });

  it("adds the envelope to a refusal by the app guard and skips the body", async () => {
    refuseAll.mockReturnValue(dbError("forbidden", "Read only."));

    const body = vi.fn(() => "never");
    const outcome = await bsb.action({}, body)(undefined);

    expect(body).not.toHaveBeenCalled();
    expect(outcome).toMatchObject({ ok: false, message: "Read only." });
  });

  it("settles a value from() recognizes", async () => {
    const outcome = await bsb.action({}, () => ({ boxed: 7 }))(undefined);

    expect(outcome).toMatchObject({ ok: true, data: 7 });
  });
});

describe("createNextActions", () => {
  it("checks the caller, resolves the tenant and preserves the app envelope", async () => {
    const actions = createNextActions(createSupabase(schema), {
      ...serverOptions,
      tenant: () => "org",
      actions: { envelope: (outcome) => ({ saved: outcome.ok }) },
    });

    const body = vi.fn((tenant: string) => tenant);

    const run = actions.action({ requireTenant: true }, (_, ctx) =>
      body(ctx.tenant),
    );

    const result = await run(undefined);

    expectTypeOf(result.saved).toBeBoolean();

    expect(result).toEqual({ ok: true, data: "org", error: null, saved: true });

    mocks.headers = new Headers();

    expect(await run(undefined)).toMatchObject({ ok: false, saved: false });
    expect(body).toHaveBeenCalledOnce();
  });

  it("attaches one durable invalidator per definition and expires block tags without a prior read", async () => {
    const definition = createSupabase(schema);
    const store = memoryDurableCacheStore();
    const expire = vi.spyOn(store, "expireTags");

    const options = { ...serverOptions, durableCache: { store } };

    createNextActions(createSupabase(schema), options);
    const actions = createNextActions(definition, options);
    createNextActions(definition, options);

    const db = definition.connect({
      name: "fake",
      execute: () => Promise.resolve(ok({ rows: [{ id: "c1" }], count: 1 })),
    });

    await db.customers.update("c1", { name: "Acme" }).orThrow();

    expect(expire).toHaveBeenCalledExactlyOnceWith([
      "bsb:customers",
      "bsb:customers@*",
      "bsb:customers:c1",
      "bsb:customers@*:c1",
    ]);

    const add = actions.blockAction(
      () => ({
        add: () => AsyncResult.from(() => Promise.resolve(ok("added"))),
      }),
      "add",
      { args: () => [], invalidates: ["notes"] },
    );

    expect(await add(undefined)).toMatchObject({ ok: true, data: "added" });
    expect(expire).toHaveBeenLastCalledWith(["bsb:notes", "bsb:notes@*"]);
  });

  it("awaits durable tag expiry before bsb.action() resolves so an immediate read sees fresh data", async () => {
    let time = 1000;
    const baseStore = memoryDurableCacheStore({ now: () => time });
    const expireGate = Promise.withResolvers<void>();

    const store = {
      ...baseStore,
      expireTags: async (tags: readonly string[]) => {
        await expireGate.promise;
        time += 10;
        await baseStore.expireTags(tags);
      },
    };

    const app = createNext(createSupabase(schema), {
      ...serverOptions,
      cacheTags: false,
      durableCache: { store },
    });

    let version = 1;
    const fill = vi.fn(() => Promise.resolve({ version }));

    const read = app.durableCached(() => fill(), {
      name: "notes-list",
      tables: ["notes"],
    });

    expect(await read()).toEqual({ version: 1 });

    const save = app.action({ invalidates: ["notes"] }, () => {
      version = 2;

      return "saved";
    });

    let settled = false;

    const pending = save(undefined).then((result) => {
      settled = true;

      return result;
    });

    await new Promise((resolve) => {
      setTimeout(resolve, 10);
    });

    expect(settled).toBe(false);

    expireGate.resolve();

    expect(await pending).toMatchObject({ ok: true, data: "saved" });
    expect(await read()).toEqual({ version: 2 });
    expect(fill).toHaveBeenCalledTimes(2);
  });

  it("defers durable tag expiry through waitUntil when refresh is false", async () => {
    let time = 2000;
    const baseStore = memoryDurableCacheStore({ now: () => time });
    const expireGate = Promise.withResolvers<void>();

    const store = {
      ...baseStore,
      expireTags: async (tags: readonly string[]) => {
        await expireGate.promise;
        time += 10;
        await baseStore.expireTags(tags);
      },
    };

    const app = createNext(createSupabase(schema), {
      ...serverOptions,
      cacheTags: false,
      durableCache: { store },
    });

    const save = app.action(
      { invalidates: ["notes"], refresh: false },
      () => "saved",
    );

    expect(await save(undefined)).toMatchObject({ ok: true, data: "saved" });
    expect(mocks.after).toHaveBeenCalledOnce();

    expireGate.resolve();
    await (mocks.after.mock.calls[0]?.[0]() as Promise<unknown>);
  });
});
