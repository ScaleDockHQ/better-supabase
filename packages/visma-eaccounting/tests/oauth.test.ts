import { SyncProviderError } from "better-supabase/blocks/sync";
import { describe, expect, it } from "vitest";

import {
  requestVismaToken,
  VISMA_SANDBOX_IDENTITY_URL,
  vismaAuthorizeUrl,
} from "../src/index.ts";
import * as fx from "./fixtures/responses.ts";

const capture = (status: number, body: unknown) => {
  const calls: { url: string; init: RequestInit | undefined }[] = [];

  const fetch: typeof globalThis.fetch = (input, init) => {
    calls.push({ url: String(input), init });

    return Promise.resolve(Response.json(body, { status }));
  };

  return { fetch, calls };
};

describe("vismaAuthorizeUrl", () => {
  it("asks for a code with the sync scopes", () => {
    const url = new URL(
      vismaAuthorizeUrl({
        clientId: "app",
        redirectUri: "https://example.test/callback",
        state: "s1",
      }),
    );

    expect(`${url.origin}${url.pathname}`).toBe(
      "https://identity.vismaonline.com/connect/authorize",
    );
    expect(url.searchParams.get("response_type")).toBe("code");
    expect(url.searchParams.get("scope")).toBe(
      "ea:api ea:sales ea:accounting offline_access",
    );
    expect(url.searchParams.get("state")).toBe("s1");
  });
});

describe("requestVismaToken", () => {
  it("refreshes with Basic client auth and returns the new tokens", async () => {
    const { fetch, calls } = capture(200, fx.tokens);

    const tokens = await requestVismaToken({
      clientId: "app",
      clientSecret: "secret",
      grant: { refreshToken: "rt-1" },
      identityUrl: VISMA_SANDBOX_IDENTITY_URL,
      fetch,
    });

    expect(tokens).toEqual({
      accessToken: "at-2",
      refreshToken: "rt-2",
      expiresIn: 3600,
      scope: "ea:api ea:sales offline_access",
    });
    expect(calls[0]?.url).toBe(
      "https://identity-sandbox.test.vismaonline.com/connect/token",
    );

    const headers = new Headers(calls[0]?.init?.headers);

    expect(headers.get("authorization")).toBe(`Basic ${btoa("app:secret")}`);
    expect(String(calls[0]?.init?.body)).toBe(
      "grant_type=refresh_token&refresh_token=rt-1",
    );
  });

  it("exchanges an authorization code", async () => {
    const { fetch, calls } = capture(200, fx.tokens);

    await requestVismaToken({
      clientId: "app",
      clientSecret: "secret",
      grant: { code: "c1", redirectUri: "https://example.test/cb" },
      fetch,
    });

    expect(calls[0]?.url).toBe(
      "https://identity.vismaonline.com/connect/token",
    );
    expect(String(calls[0]?.init?.body)).toBe(
      "grant_type=authorization_code&code=c1&redirect_uri=https%3A%2F%2Fexample.test%2Fcb",
    );
  });

  it("fails a spent refresh token as unauthorized", async () => {
    const { fetch } = capture(400, { error: "invalid_grant" });

    const error = await requestVismaToken({
      clientId: "app",
      clientSecret: "secret",
      grant: { refreshToken: "old" },
      fetch,
    }).then(
      () => undefined,
      (cause: unknown) => cause,
    );

    expect(error).toBeInstanceOf(SyncProviderError);
    expect(error).toMatchObject({
      kind: "unauthorized",
      code: "VISMA_INVALID_GRANT",
    });
  });
});
