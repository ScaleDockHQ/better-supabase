import { describe, expect, it, vi } from "vitest";

import type { IdempotencyClaims } from "../../src/core/idempotent-write.ts";

import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../src/core/result.ts";
import {
  IDEMPOTENCY_FIELD,
  actionClaim,
  settleOnce,
  splitIdempotencyKey,
} from "../../src/next/action-idempotency.ts";
import { createNext } from "../../src/next/index.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

const mocks = vi.hoisted(() => ({ headers: new Headers() }));

vi.mock(import("next/headers.js"), () => ({
  headers: () => Promise.resolve(mocks.headers),
  cookies: () => Promise.resolve({ set: vi.fn(), getAll: () => [] } as never),
}));

vi.mock(import("next/cache.js"), () => ({
  updateTag: vi.fn(),
  revalidateTag: vi.fn(),
  refresh: vi.fn(),
  cacheTag: vi.fn(),
  cacheLife: () => undefined,
  io: () => Promise.resolve(),
}));

/** The idempotency block's protocol over a Map. */
function memoryClaims(): IdempotencyClaims {
  const keys = new Map<
    string,
    { fingerprint: string; done: boolean; body: unknown }
  >();

  return {
    begin: ({ key, fingerprint, scope }) =>
      AsyncResult.from<{
        state: "started" | "replay" | "running" | "mismatch";
        status: number | null;
        body: unknown;
        holder: string | undefined;
      }>(async () => {
        const id = `${scope ?? ""}/${key}`;
        const found = keys.get(id);

        if (!found) {
          keys.set(id, { fingerprint, done: false, body: null });

          return ok({
            state: "started" as const,
            status: null,
            body: null,
            holder: "h",
          });
        }

        return ok({
          state:
            found.fingerprint === fingerprint
              ? found.done
                ? ("replay" as const)
                : ("running" as const)
              : ("mismatch" as const),
          status: found.done ? 200 : null,
          body: found.body,
          holder: undefined,
        });
      }),
    complete: ({ key, body, scope }) =>
      AsyncResult.from(async () => {
        const found = keys.get(`${scope ?? ""}/${key}`);

        if (found) {
          found.done = true;
          found.body = body;
        }

        return ok(true);
      }),
    release: ({ key, scope }) =>
      AsyncResult.from(async () => ok(keys.delete(`${scope ?? ""}/${key}`))),
  };
}

describe("splitIdempotencyKey", () => {
  it("takes the key out of FormData and plain objects", () => {
    const form = new FormData();
    form.append("title", "Hi");
    form.append(IDEMPOTENCY_FIELD, "k1");

    const [rest, key] = splitIdempotencyKey(form);

    expect(key).toBe("k1");
    expect(rest instanceof FormData && [...rest.keys()]).toEqual(["title"]);

    expect(
      splitIdempotencyKey({ title: "Hi", [IDEMPOTENCY_FIELD]: "k2" }),
    ).toEqual([{ title: "Hi" }, "k2"]);
    expect(splitIdempotencyKey("plain")).toEqual(["plain", undefined]);
  });
});

describe("settleOnce", () => {
  const claimFor = (key: string, args: unknown) =>
    actionClaim({
      claims: memoryClaims(),
      name: "notes.create",
      key,
      auth: { kind: "none", reason: "none" },
      tenant: undefined,
      args,
    });

  it("runs without a claim when the action has no name or the call no key", async () => {
    expect(
      await actionClaim({
        claims: memoryClaims(),
        name: undefined,
        key: "k",
        auth: { kind: "none", reason: "none" },
        tenant: undefined,
        args: [],
      }),
    ).toBeUndefined();

    const settle = vi.fn(() => Promise.resolve({ ok: true as const, data: 1 }));

    expect(await settleOnce(undefined, settle)).toEqual({ ok: true, data: 1 });
  });

  it("answers conflict while the first call runs and frees the key on failure", async () => {
    const claims = memoryClaims();

    const claimOf = () =>
      actionClaim({
        claims,
        name: "notes.create",
        key: "k",
        auth: { kind: "none", reason: "none" },
        tenant: "t1",
        args: [],
      });

    let overlap: unknown;

    const failed = await settleOnce(await claimOf(), async () => {
      overlap = await settleOnce(await claimOf(), () =>
        Promise.resolve({ ok: true, data: 0 }),
      );

      return {
        ok: false,
        error: { kind: "network", message: "down" } as never,
      };
    });

    expect(overlap).toMatchObject({
      ok: false,
      error: { kind: "conflict", hint: "IDEMPOTENCY_KEY_IN_USE" },
    });
    expect(failed.ok).toBe(false);
    expect(
      await settleOnce(await claimOf(), () =>
        Promise.resolve({ ok: true, data: 2 }),
      ),
    ).toEqual({ ok: true, data: 2 });
  });

  it("reports a claim store that fails", async () => {
    const claim = await actionClaim({
      claims: {
        ...memoryClaims(),
        begin: () =>
          AsyncResult.from(async () =>
            err(dbError("network", "store down")),
          ) as never,
      },
      name: "n",
      key: "k",
      auth: { kind: "none", reason: "none" },
      tenant: undefined,
      args: [],
    });

    expect(
      await settleOnce(claim, () => Promise.resolve({ ok: true, data: 1 })),
    ).toMatchObject({ ok: false, error: { kind: "network" } });
  });

  it("keeps an input without a key, or with a key that is not text", () => {
    const form = new FormData();
    form.append("title", "Hi");

    expect(splitIdempotencyKey(form)).toEqual([form, undefined]);
    expect(splitIdempotencyKey({ [IDEMPOTENCY_FIELD]: 3, a: 1 })).toEqual([
      { a: 1 },
      undefined,
    ]);
    expect(splitIdempotencyKey(null)).toEqual([null, undefined]);

    const file = new FormData();
    file.append(IDEMPOTENCY_FIELD, new Blob(["k"]));

    expect(splitIdempotencyKey(file)[1]).toBeUndefined();
  });

  it("rejects an empty key", async () => {
    const claim = await claimFor("", []);

    const settled = await settleOnce(claim, () =>
      Promise.resolve({ ok: true, data: 1 }),
    );

    expect(settled).toMatchObject({
      ok: false,
      error: { hint: "IDEMPOTENCY_KEY_INVALID" },
    });
  });
});

describe("bsb.action with idempotent", () => {
  it("runs the body once per submit key and replays its data", async () => {
    const signer = await createTestSigner();
    const url = "https://abcdefghijklmnopqrst.supabase.co";

    const bsb = createNext(createSupabase(schema), {
      env: {
        url,
        publishableKey: "sb_publishable_test",
        jwksUrl: new URL(`${url}/auth/v1/.well-known/jwks.json`),
      },
      auth: { jwks: signer.jwks },
      actions: { idempotency: memoryClaims() },
    });

    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({
        sub: "11111111-1111-4111-8111-111111111111",
      })}`,
    });

    let created = 0;

    const act = bsb.action({ idempotent: "notes.create" }, (input) => {
      created += 1;

      return { id: created, input };
    });

    const submit = (title: string, key: string) => {
      const form = new FormData();
      form.append("title", title);
      form.append(IDEMPOTENCY_FIELD, key);

      return act(form);
    };

    const first = await submit("Hi", "k1");
    const replayed = await submit("Hi", "k1");

    expect(first).toEqual({
      ok: true,
      data: { id: 1, input: { title: "Hi" } },
      error: null,
    });
    expect(replayed).toEqual(first);
    expect(created).toBe(1);

    expect(await submit("Other", "k1")).toMatchObject({
      ok: false,
      error: { kind: "validation", hint: "IDEMPOTENCY_KEY_REUSED" },
    });

    await submit("Hi", "k2");

    expect(created).toBe(2);
  });
});
