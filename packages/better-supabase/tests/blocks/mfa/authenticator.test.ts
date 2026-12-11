import { describe, expect, it } from "vitest";

import { requireAuthenticator } from "../../../src/blocks/mfa/index.ts";

const NOW = 1_800_000_000;

const user = (amr: unknown) => ({
  kind: "user" as const,
  claims: { aal: "aal2", amr },
});

describe("requireAuthenticator", () => {
  it("counts only WebAuthn as phishing resistant", () => {
    const check = requireAuthenticator({
      phishingResistant: true,
      now: () => NOW,
    });

    expect(
      check(user([{ method: "mfa/webauthn", timestamp: NOW }])),
    ).toBeUndefined();
    expect(check(user([{ method: "totp", timestamp: NOW }]))).toMatchObject({
      kind: "forbidden",
      code: "AUTHENTICATOR_REQUIRED",
      message: "Verify with a passkey or security key to continue",
    });
    expect(check({ kind: "service" })).toBeUndefined();
  });

  it("refuses a verification older than maxAgeSeconds", () => {
    const check = requireAuthenticator({ maxAgeSeconds: 3600, now: () => NOW });

    expect(
      check(user([{ method: "totp", timestamp: NOW - 60 }])),
    ).toBeUndefined();
    expect(
      check(user([{ method: "totp", timestamp: NOW - 7200 }])),
    ).toMatchObject({ code: "AUTHENTICATOR_REQUIRED", required: "aal2" });
    expect(check(user([{ method: "password", timestamp: NOW }]))).toMatchObject(
      { code: "AUTHENTICATOR_REQUIRED" },
    );
    expect(() => requireAuthenticator({ maxAgeSeconds: 0 })).toThrow(TypeError);
  });
});
