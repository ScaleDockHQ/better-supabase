import { afterEach, describe, expect, it, vi } from "vitest";

import {
  bearerSessionEnded,
  clearSessionChecks,
  forgetActiveSessions,
} from "../../src/auth/session-checks.ts";

const USER = "11111111-1111-4111-8111-111111111111";

const check = {
  token: "tok",
  claims: { session_id: "sess-1", exp: Math.floor(Date.now() / 1000) + 3600 },
  user: { id: USER },
  expiresAt: Math.floor(Date.now() / 1000) + 3600,
};

afterEach(() => {
  clearSessionChecks();
});

describe("bearerSessionEnded", () => {
  it("asks Auth again when a sign-out overtook the in-flight check", async () => {
    const { promise, resolve } = Promise.withResolvers<"active">();
    const ask = vi.fn(() => promise);
    const pending = bearerSessionEnded(check, true, Date.now(), ask);

    forgetActiveSessions(USER);
    resolve("active");
    await pending;

    const again = vi.fn(async () => "ended" as const);

    expect(await bearerSessionEnded(check, true, Date.now(), again)).toBe(
      "ended",
    );
    expect(again).toHaveBeenCalledOnce();
  });
});
