import { createHmac } from "node:crypto";
import { describe, expect, it } from "vitest";

import {
  signStripeWebhook,
  signWebhook,
  standardWebhooks,
  timingSafeEqual,
  verifyStripeWebhook,
  verifyWebhook,
} from "../../src/blocks/webhooks/index.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

// Reference vector from the Standard Webhooks specification test suite.
const SECRET = "whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw";
const ID = "msg_p5jXN8AQM9LWM0D4loKWxJek";
const TIMESTAMP = 1_614_265_330;
const BODY = '{"test": 2432232314}';
const SIGNATURE = "v1,g0hM9SsE+OTPJTGt/tmIKtSyZlE3uFJELVlNIOLJ1OE=";
const now = () => Temporal.Instant.fromEpochMilliseconds(TIMESTAMP * 1000);

const headers = (signature = SIGNATURE, timestamp = String(TIMESTAMP)) => ({
  "webhook-id": ID,
  "webhook-timestamp": timestamp,
  "webhook-signature": signature,
});

const verify = (
  input: Parameters<typeof verifyWebhook>[0],
  secret: string | string[] = SECRET,
) => verifyWebhook(input, secret, { now });

describe(`Standard Webhooks ${SPEC_PINS.standardWebhooks}`, () => {
  it("signs the reference vector exactly: v1, base64 HMAC-SHA256 over id.timestamp.body", async () => {
    const signed = await signWebhook(SECRET, {
      id: ID,
      body: BODY,
      timestamp: Temporal.Instant.fromEpochMilliseconds(TIMESTAMP * 1000),
    });

    expect(signed).toMatchObject(headers());

    const independent = createHmac(
      "sha256",
      Buffer.from(SECRET.slice("whsec_".length), "base64"),
    )
      .update(`${ID}.${TIMESTAMP}.${BODY}`)
      .digest("base64");

    expect(signed["webhook-signature"]).toBe(`v1,${independent}`);
  });

  it("webhook-timestamp is integer seconds since the epoch", async () => {
    const signed = await signWebhook(SECRET, { id: "msg_1", body: "{}" });

    expect(signed["webhook-timestamp"]).toMatch(/^\d{10}$/);
  });

  it("verifies the reference vector and returns the parsed payload", async () => {
    const result = await verify({ headers: headers(), body: BODY });

    expect(result).toMatchObject({
      ok: true,
      data: { id: ID, payload: { test: 2_432_232_314 } },
    });
  });

  it("accepts any matching signature in a space-delimited list and ignores unknown versions", async () => {
    expect(
      (
        await verify({
          headers: headers(`v1a,AAAA v1,bm9wZQ== ${SIGNATURE}`),
          body: BODY,
        })
      ).ok,
    ).toBe(true);
    expect((await verify({ headers: headers("v2,abc"), body: BODY })).ok).toBe(
      false,
    );
  });

  it("supports key rotation with several secrets", async () => {
    const other = `whsec_${btoa("a-different-secret-value")}`;

    expect(
      (await verify({ headers: headers(), body: BODY }, [other, SECRET])).ok,
    ).toBe(true);
    expect((await verify({ headers: headers(), body: BODY }, [other])).ok).toBe(
      false,
    );
  });

  it("rejects a timestamp outside the tolerance window (replay protection)", async () => {
    const at = async (offset: number) =>
      (
        await verify({
          headers: headers(SIGNATURE, String(TIMESTAMP + offset)),
          body: BODY,
        })
      ).error?.code;

    expect(await at(-301)).toBe("WEBHOOK_TIMESTAMP_TOO_OLD");
    expect(await at(301)).toBe("WEBHOOK_TIMESTAMP_TOO_NEW");
    expect(await at(Number.NaN)).toBeDefined();
  });

  it("rejects a tampered body, id or missing headers with 401", async () => {
    const tampered = await verify({ headers: headers(), body: '{"test": 1}' });

    expect(tampered.error).toMatchObject({
      kind: "unauthorized",
      status: 401,
      code: "WEBHOOK_INVALID_SIGNATURE",
    });
    expect(
      (
        await verify({
          headers: { ...headers(), "webhook-id": "msg_other" },
          body: BODY,
        })
      ).ok,
    ).toBe(false);
    expect(
      (await verify({ headers: { "webhook-id": ID }, body: BODY })).error?.code,
    ).toBe("WEBHOOK_MISSING_HEADERS");
  });

  it("reads headers from a Headers object case-insensitively", async () => {
    const result = await verify({
      headers: new Headers({
        "Webhook-Id": ID,
        "Webhook-Timestamp": String(TIMESTAMP),
        "Webhook-Signature": SIGNATURE,
      }),
      body: BODY,
    });

    expect(result.ok).toBe(true);
  });

  it("compares signatures in constant time with respect to content", () => {
    expect(timingSafeEqual(SIGNATURE, SIGNATURE)).toBe(true);
    expect(timingSafeEqual(SIGNATURE, SIGNATURE.replace("g0h", "g0i"))).toBe(
      false,
    );
    expect(timingSafeEqual(SIGNATURE, `${SIGNATURE}x`)).toBe(false);
  });

  it("accepts a timestamp at either edge of the 5-minute tolerance", async () => {
    for (const offset of [-300, 300]) {
      const at = Temporal.Instant.fromEpochMilliseconds(
        (TIMESTAMP + offset) * 1000,
      );

      const signed = await signWebhook(SECRET, {
        id: ID,
        body: BODY,
        timestamp: at,
      });

      expect((await verify({ headers: signed, body: BODY })).ok).toBe(true);
    }
  });

  it("reads the secret as base64 after the whsec_ prefix", async () => {
    const bare = SECRET.slice("whsec_".length);

    expect((await verify({ headers: headers(), body: BODY }, bare)).ok).toBe(
      true,
    );
    expect(
      (await verify({ headers: headers(), body: BODY }, "whsec_not base64!"))
        .error,
    ).toMatchObject({ code: "WEBHOOK_INVALID_SECRET" });
    expect(
      (
        await verify({ headers: headers(), body: BODY }, [
          "whsec_not base64!",
          SECRET,
        ])
      ).ok,
    ).toBe(true);
  });

  it("signs with every live secret in one header while rotating", async () => {
    const next = `whsec_${btoa("the-next-secret-of-32-bytes-long")}`;

    const signed = await standardWebhooks().sign({
      id: ID,
      body: BODY,
      timestamp: now(),
      secrets: [next, SECRET],
    });

    expect(signed["webhook-signature"]!.split(" ")).toHaveLength(2);
    expect(signed["webhook-signature"]).toContain(SIGNATURE);

    for (const secret of [next, SECRET]) {
      expect((await verify({ headers: signed, body: BODY }, secret)).ok).toBe(
        true,
      );
    }
  });

  it("refuses a replayed webhook-id once seen recorded it", async () => {
    const ids = new Map<string, Temporal.Instant>();

    const seen = (id: string, until: Temporal.Instant) => {
      if (ids.has(id)) {
        return true;
      }

      ids.set(id, until);

      return false;
    };

    const input = { headers: headers(), body: BODY };

    expect((await verifyWebhook(input, SECRET, { now, seen })).ok).toBe(true);
    expect(ids.get(ID)?.epochMilliseconds).toBe((TIMESTAMP + 300) * 1000);

    const replay = await verifyWebhook(input, SECRET, { now, seen });

    expect(replay.error).toMatchObject({
      kind: "conflict",
      status: 409,
      code: "WEBHOOK_REPLAYED",
    });
  });

  it("asks seen only after the signature checks out, and refuses when it throws", async () => {
    let asked = 0;

    const counting = () => {
      asked += 1;

      return false;
    };

    await verifyWebhook({ headers: headers(), body: '{"x":1}' }, SECRET, {
      now,
      seen: counting,
    });
    await verifyWebhook({ headers: headers(), body: "not json" }, SECRET, {
      now,
      seen: counting,
    });

    expect(asked).toBe(0);

    const broken = await verifyWebhook(
      { headers: headers(), body: BODY },
      SECRET,
      {
        now,
        seen: () => {
          throw new Error("redis down");
        },
      },
    );

    expect(broken.error).toMatchObject({ code: "WEBHOOK_DEDUPE_FAILED" });
  });

  it("applies seen to Stripe events by event id", async () => {
    const body = '{"id":"evt_1"}';
    const at = now();

    const input = {
      headers: {
        "stripe-signature": await signStripeWebhook("whsec_stripe", body, at),
      },
      body,
    };

    const ids = new Set<string>();
    const seen = (id: string) => ids.has(id) || (ids.add(id), false);

    expect(
      (await verifyStripeWebhook(input, "whsec_stripe", { now, seen })).ok,
    ).toBe(true);
    expect(
      (await verifyStripeWebhook(input, "whsec_stripe", { now, seen })).error
        ?.code,
    ).toBe("WEBHOOK_REPLAYED");
  });
});
