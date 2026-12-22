import { beforeEach, describe, expect, it, vi } from "vitest";

import type { DurableCacheSkip } from "../../src/core/durable-cache.ts";

import { createSupabase } from "../../src/core/define.ts";
import { memoryDurableCacheStore } from "../../src/core/durable-cache.ts";
import { ok } from "../../src/core/result.ts";
import { createNext } from "../../src/next/index.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

const mocks = vi.hoisted(() => ({
  headers: new Headers(),
  workUnitType: "private-cache" as string | undefined,
  cacheLife: vi.fn<(profile: unknown) => void>(),
  cacheTag: vi.fn<(...tags: string[]) => void>(),
}));

vi.mock(
  import("next/dist/server/app-render/work-unit-async-storage.external.js"),
  () =>
    ({
      workUnitAsyncStorage: {
        getStore: () =>
          mocks.workUnitType === undefined
            ? undefined
            : { type: mocks.workUnitType },
      },
    }) as never,
);

vi.mock("next/headers.js", () => ({
  cookies: () => Promise.resolve({ getAll: () => [] }),
  headers: () => Promise.resolve(mocks.headers),
}));

vi.mock("next/cache.js", () => ({
  cacheLife: mocks.cacheLife,
  cacheTag: mocks.cacheTag,
  updateTag: vi.fn(),
  revalidateTag: vi.fn(),
  io: () => Promise.resolve(),
}));

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const ALICE = "11111111-1111-4111-8111-111111111111";
const BOB = "22222222-2222-4222-8222-222222222222";
const signer = await createTestSigner();

async function signIn(userId: string): Promise<void> {
  const token = await signer.sign({ sub: userId });
  mocks.headers = new Headers({ authorization: `Bearer ${token}` });
}

describe("bsb.durableCached()", () => {
  const store = memoryDurableCacheStore();
  const set = vi.spyOn(store, "set");
  const skips: DurableCacheSkip[] = [];

  const bsb = createNext(createSupabase(schema), {
    env,
    cacheTags: false,
    auth: { jwks: signer.jwks },
    durableCache: { store, onSkip: (skip) => skips.push(skip) },
  });

  const fill = vi.fn((userId: string | null, id: string) =>
    Promise.resolve({ userId, id }),
  );

  const read = bsb.durableCached(
    (ctx, id: string) =>
      fill(ctx.auth.kind === "user" ? ctx.auth.user.id : null, id),
    { name: "customer", tables: ["customers"] },
  );

  beforeEach(() => {
    mocks.headers = new Headers();
    mocks.workUnitType = "private-cache";
    mocks.cacheLife.mockReset();
    mocks.cacheTag.mockReset();
    fill.mockClear();
    set.mockClear();
    skips.length = 0;
  });

  it("runs as the caller once and serves the entry after", async () => {
    await signIn(ALICE);

    expect(await read("c1")).toEqual({ userId: ALICE, id: "c1" });
    expect(await read("c1")).toEqual({ userId: ALICE, id: "c1" });
    expect(fill).toHaveBeenCalledOnce();
    expect(set.mock.calls[0]?.[2].tags).toEqual(
      expect.arrayContaining(["bsb:customers"]),
    );
  });

  it("keeps one entry per user and per argument", async () => {
    await signIn(ALICE);
    await read("c2");
    await read("c3");
    await signIn(BOB);

    expect(await read("c2")).toEqual({ userId: BOB, id: "c2" });
    expect(fill).toHaveBeenCalledTimes(3);
  });

  it("keeps one entry per organization of the same user", async () => {
    await signIn(ALICE);

    const shell = bsb.durableCached(
      (ctx, org: string) =>
        fill(ctx.auth.kind === "user" ? ctx.auth.user.id : null, org),
      { name: "shell-by-org", tenant: (org) => org },
    );

    await shell("org-a");
    await shell("org-b");
    await shell("org-a");

    // An organization switch reads another entry; going back finds the first.
    expect(fill).toHaveBeenCalledTimes(2);
  });

  it("fills again for the member whose role changed, not for others", async () => {
    const role = bsb.durableCached(
      (ctx, id: string) =>
        fill(ctx.auth.kind === "user" ? ctx.auth.user.id : null, id),
      { name: "role-shell" },
    );

    await signIn(ALICE);
    await role("r1");
    await signIn(BOB);
    await role("r1");
    await new Promise((resolve) => {
      setTimeout(resolve, 2);
    });

    // `memberChanged` evicts the member whose role changed.
    await bsb.evictSession(BOB);
    await new Promise((resolve) => {
      setTimeout(resolve, 2);
    });

    await role("r1");
    await signIn(ALICE);
    await role("r1");

    expect(fill).toHaveBeenCalledTimes(3);
  });

  it("fills again once a table tag expires", async () => {
    await signIn(ALICE);
    await read("c4");
    await new Promise((resolve) => {
      setTimeout(resolve, 2);
    });
    await store.expireTags(["bsb:customers"]);
    await new Promise((resolve) => {
      setTimeout(resolve, 2);
    });
    await read("c4");

    expect(fill).toHaveBeenCalledTimes(2);
  });

  it("fills again after the user's session is evicted", async () => {
    await signIn(ALICE);
    await read("c8");
    await new Promise((resolve) => {
      setTimeout(resolve, 2);
    });
    await bsb.evictSession(ALICE);
    await new Promise((resolve) => {
      setTimeout(resolve, 2);
    });
    await read("c8");

    expect(fill).toHaveBeenCalledTimes(2);
  });

  it("applies its tags and life to an enclosing cache entry", async () => {
    await signIn(ALICE);

    for (const type of ["cache", "private-cache", "unstable-cache"]) {
      mocks.workUnitType = type;
      mocks.cacheLife.mockClear();
      mocks.cacheTag.mockClear();

      await read(`c5-${type}`);

      expect(mocks.cacheLife).toHaveBeenLastCalledWith({
        stale: 300,
        revalidate: 300,
        expire: 86_400,
      });
      expect(mocks.cacheTag.mock.lastCall).toEqual(
        expect.arrayContaining(["bsb:customers"]),
      );
    }
  });

  it("skips cacheLife outside a cache work unit without throwing", async () => {
    await signIn(ALICE);
    mocks.workUnitType = "request";
    mocks.cacheLife.mockImplementation(() => {
      throw new Error("cacheLife() can only be used inside a use cache scope");
    });

    expect(await read("c5-request")).toEqual({
      userId: ALICE,
      id: "c5-request",
    });
    expect(mocks.cacheLife).not.toHaveBeenCalled();
    expect(mocks.cacheTag).not.toHaveBeenCalled();
  });

  it("reads through for a token that fails to verify", async () => {
    mocks.headers = new Headers({ authorization: "Bearer not-a-token" });

    await read("c6");
    await read("c6");

    expect(fill).toHaveBeenCalledTimes(2);
    expect(set).not.toHaveBeenCalled();
  });

  it("starts new entries when the version changes", async () => {
    await signIn(ALICE);

    const v2 = bsb.durableCached(
      (ctx, id: string) =>
        fill(ctx.auth.kind === "user" ? ctx.auth.user.id : null, id),
      { name: "customer", tables: ["customers"], version: "2" },
    );

    await read("c7");
    await v2("c7");

    expect(fill).toHaveBeenCalledTimes(2);
  });

  it("says through served() when it answered from a stale entry", async () => {
    await signIn(ALICE);

    const versions = bsb.durableCached(
      (ctx, id: string) =>
        fill(ctx.auth.kind === "user" ? ctx.auth.user.id : null, id),
      { name: "authz-version", tables: ["customers"], life: { revalidate: 0 } },
    );

    expect(await versions.served("c9")).toEqual({
      value: { userId: ALICE, id: "c9" },
      stale: false,
    });

    await new Promise((resolve) => {
      setTimeout(resolve, 2);
    });

    expect(await versions.served("c9")).toEqual({
      value: { userId: ALICE, id: "c9" },
      stale: true,
    });
    expect(await versions("c9")).toEqual({ userId: ALICE, id: "c9" });
  });

  it("reports an entry it could not store", async () => {
    await signIn(ALICE);

    const big = bsb.durableCached(
      () => Promise.resolve("x".repeat(3 * 1024 * 1024)),
      { name: "big" },
    );

    await big();

    expect(skips).toEqual([
      expect.objectContaining({ name: "big", reason: "size" }),
    ]);
  });
});

const waitTick = (): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, 2);
  });

describe("bsb.expireTags()", () => {
  const store = memoryDurableCacheStore();

  const make = () =>
    createNext(createSupabase(schema), {
      env,
      cacheTags: false,
      auth: { jwks: signer.jwks },
      durableCache: { store },
    });

  const reader = make();
  const writer = make();
  const fill = vi.fn((id: string) => Promise.resolve({ id }));

  const read = reader.durableCached((_ctx, id: string) => fill(id), {
    name: "customer",
    tables: ["customers"],
  });

  beforeEach(() => {
    mocks.headers = new Headers();
    fill.mockClear();
  });

  it("makes another instance's next read fill again", async () => {
    await signIn(ALICE);
    await read("c1");
    await read("c1");

    expect(fill).toHaveBeenCalledOnce();

    await waitTick();
    await writer.expireTags(["bsb:customers"]);
    await waitTick();
    await read("c1");

    expect(fill).toHaveBeenCalledTimes(2);
  });

  it("resolves with no tags", async () => {
    await expect(writer.expireTags([])).resolves.toBeUndefined();
  });

  it("expires the durable store on a repository write before any durable read", async () => {
    const sharedStore = memoryDurableCacheStore();
    const expire = vi.spyOn(sharedStore, "expireTags");
    const writerDefinition = createSupabase(schema);

    createNext(writerDefinition, {
      env,
      cacheTags: false,
      auth: { jwks: signer.jwks },
      durableCache: { store: sharedStore },
    });

    const db = writerDefinition.connect(
      {
        name: "fake",
        execute: () => Promise.resolve(ok({ rows: [{ id: "c1" }], count: 1 })),
      },
      { tenant: "org-1" },
    );

    await db.customers.update("c1", { name: "Acme" }).orThrow();

    expect(expire).toHaveBeenCalledExactlyOnceWith([
      "bsb:customers",
      "bsb:customers@org-1",
      "bsb:customers:c1",
      "bsb:customers@org-1:c1",
    ]);
  });
});
