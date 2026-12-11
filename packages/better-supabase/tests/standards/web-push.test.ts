import { describe, expect, it } from "vitest";

import {
  base64Url,
  vapidAuthorization,
  webPushSubscriptionOf,
} from "../../src/blocks/push/web-push.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

describe(`Web Push (${SPEC_PINS.webPush})`, () => {
  it("accepts only an https subscription with a P-256 key and a 16-byte secret (RFC 8291)", () => {
    const keys = {
      p256dh: base64Url(new Uint8Array(65).fill(4)),
      auth: base64Url(new Uint8Array(16)),
    };

    expect(
      webPushSubscriptionOf(
        JSON.stringify({ endpoint: "https://push.test/a", keys }),
      ),
    ).toBeDefined();
    expect(
      webPushSubscriptionOf(
        JSON.stringify({ endpoint: "http://push.test/a", keys }),
      ),
    ).toBeUndefined();
    expect(
      webPushSubscriptionOf(
        JSON.stringify({
          endpoint: "https://push.test/a",
          keys: { ...keys, auth: base64Url(new Uint8Array(8)) },
        }),
      ),
    ).toBeUndefined();
  });

  it("signs VAPID as an ES256 JWT for the push origin (RFC 8292)", async () => {
    const pair = await crypto.subtle.generateKey(
      { name: "ECDSA", namedCurve: "P-256" },
      true,
      ["sign", "verify"],
    );

    const publicKey = base64Url(
      new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey)),
    );

    const { d = "" } = await crypto.subtle.exportKey("jwk", pair.privateKey);

    const header = await vapidAuthorization(
      { publicKey, privateKey: d, subject: "mailto:ops@example.test" },
      "https://push.test",
    );

    const [, token = ""] = /^vapid t=([^,]+), k=/.exec(header) ?? [];
    const [head = "", claims = ""] = token.split(".");

    const decode = (part: string): Record<string, unknown> =>
      JSON.parse(atob(part.replaceAll("-", "+").replaceAll("_", "/")));

    expect(decode(head)).toMatchObject({ alg: "ES256" });
    expect(decode(claims)).toMatchObject({
      aud: "https://push.test",
      sub: "mailto:ops@example.test",
    });
  });
});
