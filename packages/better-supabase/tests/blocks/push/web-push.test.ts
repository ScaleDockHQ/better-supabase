import { describe, expect, it, vi } from "vitest";

import type { NotificationMessage } from "../../../src/blocks/notifications/channel.ts";

import {
  createPush,
  vapidAuthorization,
  webPush,
  webPushChannel,
} from "../../../src/blocks/push/index.ts";
import {
  base64Url,
  encryptWebPush,
  fromBase64Url,
  webPushSubscriptionOf,
} from "../../../src/blocks/push/web-push.ts";
import { AsyncResult } from "../../../src/core/result.ts";
import { fakeTransport } from "../inbox/fixtures.ts";

const encoder = new TextEncoder();

/** A browser's side: its ECDH key pair and auth secret, and the subscription. */
async function browser(endpoint = "https://push.example.test/send/abc") {
  const pair = await crypto.subtle.generateKey(
    { name: "ECDH", namedCurve: "P-256" },
    true,
    ["deriveBits"],
  );

  const publicKey = new Uint8Array(
    await crypto.subtle.exportKey("raw", pair.publicKey),
  );

  const auth = crypto.getRandomValues(new Uint8Array(16));

  const subscription = {
    endpoint,
    keys: { p256dh: base64Url(publicKey), auth: base64Url(auth) },
  };

  return {
    pair,
    publicKey,
    auth,
    subscription,
    token: JSON.stringify(subscription),
  };
}

async function hkdf(
  salt: Uint8Array<ArrayBuffer>,
  secret: Uint8Array<ArrayBuffer>,
  info: Uint8Array<ArrayBuffer>,
  octets: number,
): Promise<Uint8Array<ArrayBuffer>> {
  const key = await crypto.subtle.importKey("raw", secret, "HKDF", false, [
    "deriveBits",
  ]);

  return new Uint8Array(
    await crypto.subtle.deriveBits(
      { name: "HKDF", hash: "SHA-256", salt, info },
      key,
      octets * 8,
    ),
  );
}

/** Decrypts an RFC 8291 body as the browser does. */
async function decrypt(
  body: Uint8Array<ArrayBuffer>,
  client: Awaited<ReturnType<typeof browser>>,
): Promise<string> {
  const salt = body.slice(0, 16);
  const recordSize = new DataView(body.buffer).getUint32(16);
  const idLength = body[20] ?? 0;
  const senderPublic = body.slice(21, 21 + idLength);

  expect(recordSize).toBe(4096);
  expect(idLength).toBe(65);

  const senderKey = await crypto.subtle.importKey(
    "raw",
    senderPublic,
    { name: "ECDH", namedCurve: "P-256" },
    false,
    [],
  );

  const shared = new Uint8Array(
    await crypto.subtle.deriveBits(
      { name: "ECDH", public: senderKey },
      client.pair.privateKey,
      256,
    ),
  );

  const info = new Uint8Array([
    ...encoder.encode("WebPush: info\0"),
    ...client.publicKey,
    ...senderPublic,
  ]);

  const ikm = await hkdf(client.auth, shared, info, 32);

  const cek = await hkdf(
    salt,
    ikm,
    encoder.encode("Content-Encoding: aes128gcm\0"),
    16,
  );

  const nonce = await hkdf(
    salt,
    ikm,
    encoder.encode("Content-Encoding: nonce\0"),
    12,
  );

  const key = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, [
    "decrypt",
  ]);

  const plain = new Uint8Array(
    await crypto.subtle.decrypt(
      { name: "AES-GCM", iv: nonce },
      key,
      body.slice(21 + idLength),
    ),
  );

  expect(plain.at(-1)).toBe(2);

  return new TextDecoder().decode(plain.slice(0, -1));
}

async function vapidPair() {
  const pair = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );

  const raw = new Uint8Array(
    await crypto.subtle.exportKey("raw", pair.publicKey),
  );

  const jwk = await crypto.subtle.exportKey("jwk", pair.privateKey);

  return {
    verify: pair.publicKey,
    keys: {
      publicKey: base64Url(raw),
      privateKey: jwk.d ?? "",
      subject: "mailto:ops@acme.test",
    },
  };
}

describe("encryptWebPush", () => {
  it("encrypts a payload the browser decrypts (RFC 8291)", async () => {
    const client = await browser();

    const body = await encryptWebPush(
      client.subscription,
      encoder.encode("héllo"),
    );

    expect(await decrypt(body, client)).toBe("héllo");
  });

  it("refuses a payload over one record", async () => {
    const client = await browser();

    await expect(
      encryptWebPush(client.subscription, new Uint8Array(3994)),
    ).rejects.toThrow(RangeError);
  });
});

describe("vapidAuthorization", () => {
  it("signs an ES256 JWT for the push service origin (RFC 8292)", async () => {
    const vapid = await vapidPair();

    const header = await vapidAuthorization(
      vapid.keys,
      "https://push.example.test",
      { now: 1_700_000_000_000 },
    );

    const [, token = "", key = ""] =
      /^vapid t=([^,]+), k=(.+)$/.exec(header) ?? [];

    expect(key).toBe(vapid.keys.publicKey);

    const [head = "", claims = "", signature = ""] = token.split(".");

    expect(JSON.parse(new TextDecoder().decode(fromBase64Url(head)))).toEqual({
      typ: "JWT",
      alg: "ES256",
    });
    expect(JSON.parse(new TextDecoder().decode(fromBase64Url(claims)))).toEqual(
      {
        aud: "https://push.example.test",
        exp: 1_700_000_000 + 43_200,
        sub: "mailto:ops@acme.test",
      },
    );
    expect(
      await crypto.subtle.verify(
        { name: "ECDSA", hash: "SHA-256" },
        vapid.verify,
        fromBase64Url(signature),
        encoder.encode(`${head}.${claims}`),
      ),
    ).toBe(true);
  });

  it("caps the lifetime at a day and checks the subject and keys", async () => {
    const vapid = await vapidPair();

    const header = await vapidAuthorization(vapid.keys, "https://p.test", {
      now: 0,
      lifetime: 999_999,
    });

    const claims = header.split(".")[1] ?? "";

    expect(
      JSON.parse(new TextDecoder().decode(fromBase64Url(claims))),
    ).toMatchObject({ exp: 86_400 });

    await expect(
      vapidAuthorization({ ...vapid.keys, subject: "ops" }, "https://p.test"),
    ).rejects.toThrow(/subject/);
    await expect(
      vapidAuthorization({ ...vapid.keys, privateKey: "AA" }, "https://p.test"),
    ).rejects.toThrow(/VAPID keys/);
  });
});

describe("webPush", () => {
  it("posts the encrypted message with TTL, urgency and topic, and prunes gone subscriptions", async () => {
    const vapid = await vapidPair();
    const live = await browser("https://push.example.test/live");
    const gone = await browser("https://push.example.test/gone");
    const prune = vi.fn(() => AsyncResult.ok(1));

    const fetch = vi.fn(
      async (input: string | URL | Request, _init?: RequestInit) =>
        String(input).endsWith("/gone")
          ? new Response("expired", { status: 410 })
          : new Response(null, { status: 201 }),
    );

    const push = webPush({ vapid: vapid.keys, devices: { prune }, fetch });

    const results = await push.send(
      [live.token, gone.token, "not json"],
      { title: "Hi" },
      { ttl: 60, urgency: "high", topic: "inbox" },
    );

    expect(
      results.map((result) => [result.status, result.ok, result.gone]),
    ).toEqual([
      [201, true, false],
      [410, false, true],
      [0, false, false],
    ]);
    expect(prune).toHaveBeenCalledWith([gone.token]);

    // The sends run at once, so the live subscription's post is found by URL.
    const init = fetch.mock.calls.find(([input]) =>
      String(input).endsWith("/live"),
    )?.[1];

    const headers = init?.headers as Record<string, string>;

    expect(headers).toMatchObject({
      ttl: "60",
      urgency: "high",
      topic: "inbox",
      "content-encoding": "aes128gcm",
      "content-type": "application/octet-stream",
    });
    expect(headers["authorization"]).toMatch(/^vapid t=.+, k=/);
    expect(await decrypt(init?.body as Uint8Array<ArrayBuffer>, live)).toBe(
      '{"title":"Hi"}',
    );
  });

  it("defaults the TTL to a day and refuses a bad topic", async () => {
    const vapid = await vapidPair();
    const client = await browser();
    const fetch = vi.fn(async () => new Response(null, { status: 201 }));

    await webPush({ vapid: vapid.keys, fetch }).send([client.token], "plain");

    expect(
      (fetch.mock.calls[0] as unknown as [string, RequestInit])[1].headers,
    ).toMatchObject({ ttl: "86400" });
    await expect(
      webPush({ vapid: vapid.keys, fetch }).send([client.token], "x", {
        topic: "has space",
      }),
    ).rejects.toThrow(/topic/);
  });

  it("reads only https subscriptions with whole keys", async () => {
    const client = await browser();

    expect(webPushSubscriptionOf(client.token)).toEqual(client.subscription);
    expect(
      webPushSubscriptionOf(
        JSON.stringify({ ...client.subscription, endpoint: "http://x.test" }),
      ),
    ).toBeUndefined();
    expect(
      webPushSubscriptionOf(
        JSON.stringify({
          ...client.subscription,
          keys: { p256dh: "AA", auth: "AA" },
        }),
      ),
    ).toBeUndefined();
    expect(webPushSubscriptionOf("null")).toBeUndefined();
  });
});

describe("webPushChannel", () => {
  const message = {
    userId: "u1",
    deliveryId: "d1",
    notification: {
      id: "n1",
      type: "task.assigned",
      summary: "Task",
      actionPath: null,
    },
    text: { title: "Assigned" },
  } as unknown as NotificationMessage;

  it("sends to the user's webpush devices and retries a failure", async () => {
    const send = vi.fn(async (tokens: readonly string[]) =>
      tokens.map((token) => ({ token, status: 201, ok: true, gone: false })),
    );

    const devices = {
      tokensFor: () =>
        AsyncResult.ok([
          {
            userId: "u1",
            token: "w1",
            platform: "web",
            provider: "webpush",
            fields: {},
          },
          {
            userId: "u1",
            token: "e1",
            platform: "ios",
            provider: "expo",
            fields: {},
          },
        ] as const),
    };

    const channel = webPushChannel({ devices, push: { send } });

    expect(await channel.send(message)).toEqual({ provider: "webpush" });
    expect(send).toHaveBeenCalledWith(
      ["w1"],
      {
        title: "Assigned",
        data: { notificationId: "n1", type: "task.assigned" },
      },
      undefined,
    );

    const failing = webPushChannel({
      devices,
      push: {
        send: async (tokens) =>
          tokens.map((token) => ({
            token,
            status: 500,
            ok: false,
            gone: false,
            error: "x",
          })),
      },
    });

    await expect(failing.send(message)).rejects.toThrow(/500/);

    const goneOnly = webPushChannel({
      devices,
      push: {
        send: async (tokens) =>
          tokens.map((token) => ({
            token,
            status: 410,
            ok: false,
            gone: true,
          })),
      },
    });

    expect(await goneOnly.send(message)).toEqual({
      status: "skipped",
      provider: "webpush",
    });

    const none = webPushChannel({
      devices: { tokensFor: () => AsyncResult.ok([]) },
      push: { send },
    });

    expect(await none.send(message)).toEqual({
      status: "skipped",
      provider: "webpush",
    });
  });
});

describe("createPush providers", () => {
  it("refuses a provider without a sender, and a webpush token that isn't a subscription", async () => {
    const { transport, call } = fakeTransport({ register_push_device: "dev1" });
    const push = createPush({ transport });

    const fcm = await push.register({
      token: "t",
      platform: "android",
      provider: "fcm",
    });

    expect(fcm.ok ? undefined : fcm.error.hint).toBe(
      "PUSH_PROVIDER_UNSUPPORTED",
    );

    const bad = await push.register({
      token: "{}",
      platform: "web",
      provider: "webpush",
    });

    expect(bad.ok ? undefined : bad.error.hint).toBe("PUSH_TOKEN_INVALID");
    expect(call).not.toHaveBeenCalled();

    const client = await browser();

    expect(
      (
        await push.register({
          token: client.token,
          platform: "web",
          provider: "webpush",
        })
      ).ok,
    ).toBe(true);
    expect(
      (
        await createPush({ transport, providers: ["fcm"] }).register({
          token: "t",
          platform: "android",
          provider: "fcm",
        })
      ).ok,
    ).toBe(true);
  });
});
