import { describe, expect, it } from "vitest";

import { problemResponse } from "../../src/core/problem.ts";
import {
  hmacHex,
  signWebhook,
  timingSafeEqual,
  verifySharedSecret,
  verifyWebhook,
} from "../../src/core/signatures.ts";

describe("signatures", () => {
  it("hmacHex matches the known HMAC-SHA256 vector", async () => {
    expect(
      await hmacHex("key", "The quick brown fox jumps over the lazy dog"),
    ).toBe("f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8");
  });

  it("timingSafeEqual compares text of equal and different length", () => {
    expect(timingSafeEqual("abc", "abc")).toBe(true);
    expect(timingSafeEqual("abc", "abd")).toBe(false);
    expect(timingSafeEqual("abc", "ab")).toBe(false);
  });

  it("signs and verifies a webhook", async () => {
    const secret = `whsec_${btoa("super-secret-key")}`;
    const body = JSON.stringify({ ok: true });
    const headers = await signWebhook(secret, { id: "msg_1", body });
    const good = await verifyWebhook({ headers, body }, secret);

    expect(good.ok).toBe(true);

    const tampered = await verifyWebhook({ headers, body: `${body} ` }, secret);

    expect(tampered.ok).toBe(false);
  });

  it("verifySharedSecret rejects a wrong secret", () => {
    const request = new Request("https://x.test", {
      headers: { authorization: "Bearer right" },
    });

    expect(verifySharedSecret(request, "right")).toBe(true);
    expect(verifySharedSecret(request, "wrong")).toBe(false);
  });

  it("verifySharedSecret never accepts an empty secret", () => {
    expect(verifySharedSecret(new Request("https://x.test"), "")).toBe(false);

    expect(
      verifySharedSecret(
        new Request("https://x.test", {
          headers: { authorization: "Bearer " },
        }),
        "",
      ),
    ).toBe(false);
  });
});

describe("a failed signature check", () => {
  it("answers 401 without a Bearer challenge", async () => {
    const result = await verifyWebhook(
      { headers: {}, body: "{}" },
      "whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw",
    );

    expect(result.ok).toBe(false);

    const response = problemResponse(result.error!);

    expect(response.status).toBe(401);
    expect(response.headers.has("www-authenticate")).toBe(false);
    expect(await response.json()).toMatchObject({
      code: "WEBHOOK_MISSING_HEADERS",
    });
  });
});
