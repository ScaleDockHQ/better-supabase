import * as v from "valibot";
import { describe, expect, it, vi } from "vitest";

import { defineAuthorizer } from "../../src/core/authorizer.ts";
import { DbException } from "../../src/core/db-exception.ts";
import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import { resolveActionPermission } from "../../src/next/action-permission.ts";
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

const scope = () => ({ tenant: "t1", bound: [], ctx: {} });

describe("resolveActionPermission", () => {
  it("keeps the fixed permission without a resolver", async () => {
    const build = vi.fn(scope);

    expect(
      await resolveActionPermission({ permission: "read" }, {}, build),
    ).toEqual({ ok: true, permission: "read" });
    expect(build).not.toHaveBeenCalled();
  });

  it("uses what the resolver returns over the fixed permission", async () => {
    expect(
      await resolveActionPermission(
        {
          permission: "read",
          permissionFor: (input: { sent: boolean }, { tenant }) =>
            input.sent && tenant === "t1" ? "approve" : "write",
        },
        { sent: true },
        scope,
      ),
    ).toEqual({ ok: true, permission: "approve" });
  });

  it("refuses when the resolver returns nothing or throws", async () => {
    const unresolved = {
      ok: false,
      error: { kind: "forbidden", code: "PERMISSION_UNRESOLVED" },
    };

    expect(
      await resolveActionPermission(
        // SAFETY: a resolver typed to return a permission that returns none.
        { permissionFor: () => undefined as unknown as string },
        {},
        scope,
      ),
    ).toMatchObject(unresolved);
    expect(
      await resolveActionPermission(
        {
          permissionFor: () => {
            throw new Error("lookup failed");
          },
        },
        {},
        scope,
      ),
    ).toMatchObject(unresolved);
    expect(
      await resolveActionPermission(
        {
          permissionFor: () => {
            throw new DbException(dbError("not_found", "No such invoice"));
          },
        },
        {},
        scope,
      ),
    ).toMatchObject({ ok: false, error: { kind: "not_found" } });
  });
});

describe("bsb.action with permissionFor", () => {
  it("checks the permission resolved from the input", async () => {
    const signer = await createTestSigner();
    const url = "https://abcdefghijklmnopqrst.supabase.co";
    const checked: string[] = [];

    const bsb = createNext(createSupabase(schema), {
      env: {
        url,
        publishableKey: "sb_publishable_test",
        jwksUrl: new URL(`${url}/auth/v1/.well-known/jwks.json`),
      },
      auth: { jwks: signer.jwks },
      authorizer: defineAuthorizer<"write" | "approve">({
        name: "test",
        key: (ref) => ref,
        evaluate: (request) => {
          checked.push(`${request.action}@${request.context.tenant ?? ""}`);

          return request.action === "write"
            ? { outcome: "granted" }
            : { outcome: "denied", reason: "missing-permission" };
        },
      }),
    });

    mocks.headers = new Headers({
      authorization: `Bearer ${await signer.sign({
        sub: "11111111-1111-4111-8111-111111111111",
      })}`,
    });

    const resolver = vi.fn((input: { sent: boolean; organizationId: string }) =>
      input.sent ? ("approve" as const) : ("write" as const),
    );

    const update = bsb.action(
      {
        input: v.object({ sent: v.boolean(), organizationId: v.string() }),
        tenant: (input) => input.organizationId,
        permission: "write",
        permissionFor: resolver,
      },
      (input) => ({ sent: input.sent }),
    );

    expect(await update({ sent: false, organizationId: "t1" })).toEqual({
      ok: true,
      data: { sent: false },
      error: null,
    });
    expect(await update({ sent: true, organizationId: "t1" })).toMatchObject({
      ok: false,
      error: { kind: "forbidden" },
    });
    expect(checked.map((entry) => entry.split("@")[0])).toEqual([
      "write",
      "approve",
    ]);
    expect(resolver).toHaveBeenCalledWith(
      { sent: true, organizationId: "t1" },
      expect.objectContaining({ bound: [] }),
    );
  });
});
