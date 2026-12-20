import { beforeEach, describe, expect, it, vi } from "vitest";

import { createSupabase } from "../../src/core/define.ts";
import { createNext } from "../../src/next/index.ts";
import { requestCache } from "../../src/next/request-memo.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

const mocks = vi.hoisted(() => ({
  headers: new Headers(),
  headerReads: 0,
  // The work unit an action body runs in: one object for the whole request.
  store: undefined as { type: string } | undefined,
}));

vi.mock(
  import("next/headers.js"),
  () =>
    ({
      headers: () => {
        mocks.headerReads += 1;

        return Promise.resolve(mocks.headers);
      },
      cookies: () => Promise.resolve({ getAll: () => [], set: vi.fn() }),
    }) as never,
);

vi.mock(
  import("next/cache.js"),
  () =>
    ({
      cacheLife: vi.fn(),
      cacheTag: vi.fn(),
      updateTag: vi.fn(),
      revalidateTag: vi.fn(),
      io: () => Promise.resolve(),
    }) as never,
);

vi.mock(
  import("next/dist/server/app-render/work-unit-async-storage.external.js"),
  () => ({ workUnitAsyncStorage: { getStore: () => mocks.store } }) as never,
);

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const ALICE = "11111111-1111-4111-8111-111111111111";
const signer = await createTestSigner();

beforeEach(async () => {
  mocks.headerReads = 0;
  mocks.store = undefined;
  mocks.headers = new Headers({
    authorization: `Bearer ${await signer.sign({ sub: ALICE })}`,
  });
});

describe("requestCache()", () => {
  it("runs once per request store and argument outside a render", () => {
    const fn = vi.fn((id: string, n: number | null) => ({ id, n }));
    const memo = requestCache(fn);

    mocks.store = { type: "request" };
    const first = memo("a", 1);

    expect(memo("a", 1)).toBe(first);
    expect(memo("a", null)).not.toBe(first);
    expect(fn).toHaveBeenCalledTimes(2);

    mocks.store = { type: "request" };

    expect(memo("a", 1)).not.toBe(first);
    expect(fn).toHaveBeenCalledTimes(3);
  });

  it("leaves a cache scope to React's cache()", () => {
    const fn = vi.fn(() => ({}));
    const memo = requestCache(fn);

    mocks.store = { type: "cache" };
    memo();
    memo();

    // Outside a Flight render React's cache() memoizes nothing.
    expect(fn).toHaveBeenCalledTimes(2);
  });
});

describe("createNext() in a Server Action body", () => {
  const bsb = createNext(createSupabase(schema), {
    env,
    cacheTags: false,
    auth: { jwks: signer.jwks },
  });

  it("resolves the request once for every accessor call", async () => {
    mocks.store = { type: "request" };

    const [first, second] = await Promise.all([bsb.context(), bsb.context()]);
    const third = await bsb.context();
    await bsb.claims();
    await bsb.getClaims();

    expect(second).toBe(first);
    expect(third).toBe(first);
    expect(first.auth.kind).toBe("user");
    expect(mocks.headerReads).toBe(1);
  });

  it("resolves again for the next request", async () => {
    mocks.store = { type: "request" };
    const first = await bsb.context();

    mocks.store = { type: "request" };
    const next = await bsb.context();

    expect(next).not.toBe(first);
    expect(mocks.headerReads).toBe(2);
  });
});
