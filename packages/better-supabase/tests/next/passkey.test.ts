import { AuthApiError } from "@supabase/supabase-js";
import { describe, expect, it } from "vitest";

import { passkeyApi, passkeyFailure } from "../../src/next/passkey.ts";

describe("passkeyFailure", () => {
  it("reads a WebAuthnError as an invalid request with its code", () => {
    const error = Object.assign(new Error("bad credential"), {
      name: "WebAuthnError",
      code: "ERROR_INVALID_DOMAIN",
    });

    expect(passkeyFailure(error, "Passkey sign-in", false)).toMatchObject({
      kind: "invalid_request",
      message: "Passkey sign-in failed",
      code: "ERROR_INVALID_DOMAIN",
    });
  });

  it("reads Auth's errors like the other flows", () => {
    expect(
      passkeyFailure(
        new AuthApiError("no", 400, "webauthn_verification_failed"),
        "Passkey sign-in",
        false,
      ),
    ).toMatchObject({
      kind: "unauthorized",
      code: "webauthn_verification_failed",
    });
  });
});

describe("passkeyApi", () => {
  it("is undefined on an auth client without passkeys (supabase-js before 2.120)", () => {
    // SAFETY: the check only reads whether the property exists.
    expect(passkeyApi({} as never)).toBeUndefined();
  });
});
