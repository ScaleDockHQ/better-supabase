import { AuthApiError, AuthRetryableFetchError } from "@supabase/supabase-js";
import { describe, expect, it } from "vitest";

import {
  authFailure,
  isStandInUser,
  needsMfa,
} from "../../src/auth/sign-in.ts";

describe("authFailure", () => {
  it("keeps Auth's code and drops its message", () => {
    expect(
      authFailure(
        new AuthApiError(
          "Invalid login credentials",
          400,
          "invalid_credentials",
        ),
        "Sign-in",
        false,
      ),
    ).toMatchObject({
      kind: "unauthorized",
      message: "Sign-in failed",
      code: "invalid_credentials",
    });
  });

  it("maps 429 to rate_limited, 5xx and fetch failures to network, and a timeout to timeout", () => {
    expect(
      authFailure(new AuthApiError("slow", 429, undefined), "Sign-in", false),
    ).toMatchObject({ kind: "rate_limited" });
    expect(
      authFailure(new AuthApiError("down", 500, undefined), "Sign-in", false),
    ).toMatchObject({ kind: "network" });
    expect(
      authFailure(new AuthRetryableFetchError("offline", 0), "Sign-in", false),
    ).toMatchObject({ kind: "network", message: "offline" });
    expect(
      authFailure(new AuthRetryableFetchError("aborted", 0), "Sign-in", true),
    ).toMatchObject({ kind: "timeout" });
  });
});

describe("authFailure for an email Auth could not send", () => {
  it("returns email_delivery_failed for Auth's message and for a hook error of an email call", () => {
    const failed = {
      kind: "network",
      code: "email_delivery_failed",
      message: "Sign-up could not send the email",
    };

    expect(
      authFailure(
        new AuthApiError(
          "Error sending confirmation email",
          500,
          "unexpected_failure",
        ),
        "Sign-up",
        false,
      ),
    ).toMatchObject(failed);
    expect(
      authFailure(
        new AuthApiError("Send Email hook failed", 500, "hook_timeout"),
        "Sign-up",
        false,
        true,
      ),
    ).toMatchObject(failed);
    expect(
      authFailure(
        new AuthApiError("hook failed", 500, "hook_timeout"),
        "Sign-in",
        false,
      ),
    ).toMatchObject({ kind: "network", message: "Sign-in failed with 500" });
  });

  it("keeps another hook's error on an email call apart from email delivery", () => {
    expect(
      authFailure(
        new AuthApiError(
          "Failed to reach hook within maximum time of 5 seconds",
          500,
          "hook_timeout",
        ),
        "Sign-up",
        false,
        true,
      ),
    ).toMatchObject({ kind: "network", message: "Sign-up failed with 500" });
    expect(
      authFailure(
        new AuthApiError(
          "custom_access_token hook rejected the claims",
          422,
          "hook_payload_invalid_content_type",
        ),
        "Sign-up",
        false,
        true,
      ),
    ).toMatchObject({
      kind: "unauthorized",
      code: "hook_payload_invalid_content_type",
    });
  });
});

describe("isStandInUser", () => {
  it("is true for a user without identities", () => {
    expect(isStandInUser({ id: "u", identities: [] })).toBe(true);
    expect(isStandInUser({ id: "u", identities: [{ id: "i" }] })).toBe(false);
    expect(isStandInUser(null)).toBe(false);
  });
});

describe("needsMfa", () => {
  it("is true only with a verified factor", () => {
    const user = (factors: unknown) => ({ id: "u", factors });

    expect(needsMfa(user([{ status: "verified" }]))).toBe(true);
    expect(needsMfa(user([{ status: "unverified" }]))).toBe(false);
    expect(needsMfa(user(undefined))).toBe(false);
    expect(needsMfa(undefined)).toBe(false);
  });
});
