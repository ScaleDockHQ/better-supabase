import { describe, expect, it, vi } from "vitest";

import type { VerifiedUser } from "../../src/auth/resolve.ts";

import { clearProcessSessionMemo } from "../../src/auth/snapshot.ts";
import { createSupabase } from "../../src/core/define.ts";
import { sessionsRuntime } from "../../src/server/sessions-runtime.ts";
import { schema } from "../fixtures/generated-camel.ts";

const env = {
  SUPABASE_URL: "http://127.0.0.1:54321",
  SUPABASE_PUBLISHABLE_KEY: "pub",
  SUPABASE_SECRET_KEY: "sec",
};

describe("sessionsRuntime", () => {
  it("holds a verified-token memo unless sessions is false", () => {
    const definition = createSupabase(schema);

    expect(
      sessionsRuntime(definition, { env, prefetchJwks: false }).verifiedTokens,
    ).toBeDefined();
    expect(
      sessionsRuntime(definition, { env, sessions: false, prefetchJwks: false })
        .verifiedTokens,
    ).toBeUndefined();
  });
});

describe("sessionsRuntime verified-token memo", () => {
  const validEnv = {
    SUPABASE_URL: "http://127.0.0.1:54321",
    SUPABASE_PUBLISHABLE_KEY: "sb_publishable_test",
    SUPABASE_SECRET_KEY: "sb_secret_test",
  };

  const user = { kind: "user", source: "bearer", expiresAt: null } as const;

  it("shares a verification only between servers that verify alike", async () => {
    clearProcessSessionMemo();

    const definition = createSupabase(schema);

    const strict = (audience: string) =>
      sessionsRuntime(definition, {
        env: validEnv,
        prefetchJwks: false,
        auth: { audience },
      });

    // SAFETY: the memo stores what it is given; the test reads it back unchanged.
    const verified = user as unknown as VerifiedUser;
    const load = vi.fn(async () => null);

    await strict("app").verifiedTokens?.seed("token", verified);

    expect(await strict("app").verifiedTokens?.get("token", load)).toBe(
      verified,
    );
    expect(load).not.toHaveBeenCalled();

    expect(await strict("admin").verifiedTokens?.get("token", load)).toBeNull();
    expect(load).toHaveBeenCalledOnce();

    clearProcessSessionMemo();
  });

  it("keeps servers with different signing secrets apart", async () => {
    clearProcessSessionMemo();

    const definition = createSupabase(schema);

    const withSecret = (jwtSecret: string) =>
      sessionsRuntime(definition, {
        env: validEnv,
        prefetchJwks: false,
        auth: { jwtSecret },
      });

    // SAFETY: the memo stores what it is given; the test reads it back unchanged.
    const verified = user as unknown as VerifiedUser;
    const load = vi.fn(async () => null);

    await withSecret("one").verifiedTokens?.seed("token", verified);

    expect(
      await withSecret("two").verifiedTokens?.get("token", load),
    ).toBeNull();
    expect(load).toHaveBeenCalledOnce();

    clearProcessSessionMemo();
  });
});
