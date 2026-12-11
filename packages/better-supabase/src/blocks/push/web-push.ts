import type {
  NotificationChannel,
  NotificationMessage,
  NotificationSendResult,
} from "../notifications/channel.ts";
import type { PushDevices } from "./push.ts";

/**
 * The application server's VAPID key pair (RFC 8292), as `web-push
 * generate-vapid-keys` prints it: base64url, the public key as the 65-octet
 * uncompressed P-256 point and the private key as its 32-octet scalar.
 */
export interface VapidKeys {
  readonly publicKey: string;
  readonly privateKey: string;
  /** A `mailto:` or `https:` contact for the push service. */
  readonly subject: string;
}

/** A browser's push subscription: the JSON `PushSubscription.toJSON()` gives. */
export interface WebPushSubscription {
  readonly endpoint: string;
  readonly keys: { readonly p256dh: string; readonly auth: string };
}

export type WebPushUrgency = "very-low" | "low" | "normal" | "high";

export interface WebPushSendOptions {
  /**
   * Seconds the push service keeps the message for an offline browser (RFC 8030
   * `TTL`). Default 86,400 (a day).
   */
  readonly ttl?: number;
  readonly urgency?: WebPushUrgency;
  /** Replaces a message with the same topic still waiting (RFC 8030 5.4). */
  readonly topic?: string;
}

/** What the push service answered for one subscription. */
export interface WebPushResult {
  /** The subscription JSON the device was registered with. */
  readonly token: string;
  /** The HTTP status, or 0 when the request failed. */
  readonly status: number;
  /** The push service accepted the message (201). */
  readonly ok: boolean;
  /** 404 or 410: the subscription is gone, and was pruned with `devices`. */
  readonly gone: boolean;
  readonly error?: string;
}

export interface WebPushOptions {
  readonly vapid: VapidKeys;
  /** Deletes the subscriptions the push service answers 404 or 410 for. */
  readonly devices?: Pick<PushDevices, "prune">;
  readonly fetch?: typeof fetch;
  /** Seconds a VAPID token lives, at most a day. Default 12 hours. */
  readonly tokenLifetime?: number;
}

export interface WebPush {
  /**
   * Encrypts `payload` for each subscription (RFC 8291 `aes128gcm`) and posts
   * it with a VAPID authorization (RFC 8292). A string goes as it is, anything
   * else as JSON. Results come back in token order and never throw for a push
   * service's answer.
   */
  readonly send: (
    tokens: readonly string[],
    payload: unknown,
    options?: WebPushSendOptions,
  ) => Promise<readonly WebPushResult[]>;
}

const encoder = new TextEncoder();

/** RFC 8291 section 4: the largest plaintext one 4096-octet record carries. */
const MAX_PLAINTEXT = 3993;

const RECORD_SIZE = 4096;

const DEFAULT_TTL = 86_400;

const DAY = 86_400;

/** Base64url without padding (RFC 4648 section 5). */
export function base64Url(bytes: Uint8Array): string {
  let binary = "";

  for (const byte of bytes) {
    binary += String.fromCodePoint(byte);
  }

  return btoa(binary)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/[=]+$/, "");
}

/** Decodes base64url or base64; throws a `TypeError` for anything else. */
export function fromBase64Url(value: string): Uint8Array<ArrayBuffer> {
  if (!/^[A-Za-z0-9_+/-]*=*$/.test(value)) {
    throw new TypeError("not base64url");
  }

  const binary = atob(value.replaceAll("-", "+").replaceAll("_", "/"));

  return Uint8Array.from(binary, (char) => char.codePointAt(0) ?? 0);
}

const concat = (...parts: readonly Uint8Array[]): Uint8Array<ArrayBuffer> => {
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
  let at = 0;

  for (const part of parts) {
    out.set(part, at);
    at += part.length;
  }

  return out;
};

/** The subscription a `webpush` device token holds, or `undefined`. */
export function webPushSubscriptionOf(
  token: string,
): WebPushSubscription | undefined {
  let value: unknown;

  try {
    value = JSON.parse(token);
  } catch {
    return undefined;
  }

  if (typeof value !== "object" || value === null) {
    return undefined;
  }

  // SAFETY: value is a non-null object; every field read below is checked.
  const { endpoint, keys } = value as {
    readonly endpoint?: unknown;
    readonly keys?: { readonly p256dh?: unknown; readonly auth?: unknown };
  };

  if (
    typeof endpoint !== "string" ||
    !URL.canParse(endpoint) ||
    new URL(endpoint).protocol !== "https:" ||
    typeof keys?.p256dh !== "string" ||
    typeof keys.auth !== "string"
  ) {
    return undefined;
  }

  try {
    if (
      fromBase64Url(keys.p256dh).length !== 65 ||
      fromBase64Url(keys.auth).length !== 16
    ) {
      return undefined;
    }
  } catch {
    return undefined;
  }

  return { endpoint, keys: { p256dh: keys.p256dh, auth: keys.auth } };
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

/**
 * The RFC 8291 message body for one subscription: the `aes128gcm` header (salt,
 * record size, the sender's public key) and one record holding `plaintext` with
 * its `0x02` delimiter.
 */
export async function encryptWebPush(
  subscription: WebPushSubscription,
  plaintext: Uint8Array,
): Promise<Uint8Array<ArrayBuffer>> {
  if (plaintext.length > MAX_PLAINTEXT) {
    throw new RangeError(
      `A Web Push payload holds at most ${String(MAX_PLAINTEXT)} octets`,
    );
  }

  const receiver = fromBase64Url(subscription.keys.p256dh);
  const auth = fromBase64Url(subscription.keys.auth);

  const receiverKey = await crypto.subtle.importKey(
    "raw",
    receiver,
    { name: "ECDH", namedCurve: "P-256" },
    false,
    [],
  );

  const sender = await crypto.subtle.generateKey(
    { name: "ECDH", namedCurve: "P-256" },
    true,
    ["deriveBits"],
  );

  const senderPublic = new Uint8Array(
    await crypto.subtle.exportKey("raw", sender.publicKey),
  );

  const shared = new Uint8Array(
    await crypto.subtle.deriveBits(
      { name: "ECDH", public: receiverKey },
      sender.privateKey,
      256,
    ),
  );

  const keyInfo = concat(
    encoder.encode("WebPush: info\0"),
    receiver,
    senderPublic,
  );

  const ikm = await hkdf(auth, shared, keyInfo, 32);
  const salt = crypto.getRandomValues(new Uint8Array(16));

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
    "encrypt",
  ]);

  const record = new Uint8Array(
    await crypto.subtle.encrypt(
      { name: "AES-GCM", iv: nonce },
      key,
      concat(plaintext, Uint8Array.of(2)),
    ),
  );

  const header = new Uint8Array(16 + 4 + 1 + senderPublic.length);
  header.set(salt, 0);
  new DataView(header.buffer).setUint32(16, RECORD_SIZE);
  header[20] = senderPublic.length;
  header.set(senderPublic, 21);

  return concat(header, record);
}

/** The ES256 signing key from the VAPID pair. */
async function vapidKey(vapid: VapidKeys): Promise<CryptoKey> {
  const point = fromBase64Url(vapid.publicKey);
  const scalar = fromBase64Url(vapid.privateKey);

  if (point.length !== 65 || point[0] !== 4 || scalar.length !== 32) {
    throw new TypeError(
      "VAPID keys are a 65-octet public point and a 32-octet private key, base64url",
    );
  }

  return crypto.subtle.importKey(
    "jwk",
    {
      kty: "EC",
      crv: "P-256",
      x: base64Url(point.slice(1, 33)),
      y: base64Url(point.slice(33)),
      d: base64Url(scalar),
    },
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
}

/**
 * The RFC 8292 `Authorization` value for a push service origin: a JWT signed
 * with ES256 whose `aud` is the origin, `exp` at most a day ahead and `sub` the
 * contact, and the public key as `k`.
 */
export async function vapidAuthorization(
  vapid: VapidKeys,
  audience: string,
  options: { readonly now?: number; readonly lifetime?: number } = {},
): Promise<string> {
  if (!/^(mailto:|https:)/.test(vapid.subject)) {
    throw new TypeError("The VAPID subject is a mailto: or https: URI");
  }

  const now = Math.floor((options.now ?? Date.now()) / 1000);
  const lifetime = Math.min(options.lifetime ?? DAY / 2, DAY);

  const part = (value: object): string =>
    base64Url(encoder.encode(JSON.stringify(value)));

  const input = `${part({ typ: "JWT", alg: "ES256" })}.${part({
    aud: audience,
    exp: now + lifetime,
    sub: vapid.subject,
  })}`;

  const signature = new Uint8Array(
    await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" },
      await vapidKey(vapid),
      encoder.encode(input),
    ),
  );

  return `vapid t=${input}.${base64Url(signature)}, k=${vapid.publicKey}`;
}

const TOPIC = /^[A-Za-z0-9_-]{1,32}$/;

/**
 * A Web Push sender on Web Crypto and `fetch`, with no other dependency: RFC
 * 8030 delivery with `TTL`, `Urgency` and `Topic`, RFC 8291 `aes128gcm`
 * encryption and RFC 8292 VAPID. A subscription the push service answers 404 or
 * 410 for is gone, and is deleted through `devices.prune`.
 *
 * ```ts
 * const push = webPush({
 *   vapid: { publicKey, privateKey, subject: "mailto:ops@acme.com" },
 *   devices,
 * });
 * ```
 */
export function webPush(options: WebPushOptions): WebPush {
  const run = options.fetch ?? globalThis.fetch;

  const one = async (
    token: string,
    body: Uint8Array,
    send: WebPushSendOptions,
  ): Promise<WebPushResult> => {
    const subscription = webPushSubscriptionOf(token);

    if (subscription === undefined) {
      return {
        token,
        status: 0,
        ok: false,
        gone: false,
        error: "not a push subscription",
      };
    }

    try {
      const endpoint = new URL(subscription.endpoint);

      const response = await run(subscription.endpoint, {
        method: "POST",
        headers: {
          authorization: await vapidAuthorization(
            options.vapid,
            endpoint.origin,
            options.tokenLifetime === undefined
              ? {}
              : { lifetime: options.tokenLifetime },
          ),
          "content-encoding": "aes128gcm",
          "content-type": "application/octet-stream",
          ttl: String(Math.max(0, Math.floor(send.ttl ?? DEFAULT_TTL))),
          ...(send.urgency === undefined ? {} : { urgency: send.urgency }),
          ...(send.topic === undefined ? {} : { topic: send.topic }),
        },
        body: await encryptWebPush(subscription, body),
      });

      const gone = response.status === 404 || response.status === 410;

      return {
        token,
        status: response.status,
        ok: response.status === 201 || response.ok,
        gone,
        ...(response.ok
          ? {}
          : { error: (await response.text()).slice(0, 300) }),
      };
    } catch (error) {
      return {
        token,
        status: 0,
        ok: false,
        gone: false,
        error: error instanceof Error ? error.message : String(error),
      };
    }
  };

  return {
    async send(tokens, payload, send = {}) {
      if (send.topic !== undefined && !TOPIC.test(send.topic)) {
        throw new TypeError(
          "A Web Push topic is 1 to 32 base64url characters (RFC 8030)",
        );
      }

      const body = encoder.encode(
        typeof payload === "string" ? payload : JSON.stringify(payload),
      );

      const results = await Promise.all(
        tokens.map((token) => one(token, body, send)),
      );

      const gone = results.filter((result) => result.gone);

      if (gone.length > 0 && options.devices !== undefined) {
        await options.devices
          .prune(gone.map((result) => result.token))
          .orThrow();
      }

      return results;
    },
  };
}

export interface WebPushChannelOptions {
  /** Over the service role, so `tokensFor` can read every user's devices. */
  readonly devices: Pick<PushDevices, "tokensFor">;
  readonly push: WebPush;
  /** The delivery channel name. Defaults to `push`. */
  readonly name?: string;
  /** The payload the service worker gets. Defaults to title, body and data. */
  readonly message?: (message: NotificationMessage) => unknown;
  readonly options?: WebPushSendOptions;
}

function defaultPayload(message: NotificationMessage): unknown {
  const { notification, text } = message;

  return {
    title: text?.title ?? notification.summary ?? notification.type,
    ...(text?.body === undefined ? {} : { body: text.body }),
    data: {
      notificationId: notification.id,
      type: notification.type,
      ...(notification.actionPath === null
        ? {}
        : { actionPath: notification.actionPath }),
    },
  };
}

/**
 * A notifications channel that pushes each delivery to the recipient's browsers
 * (`webpush` devices). A recipient without one is `skipped`. It throws, so the
 * delivery is retried, when no subscription took the message and at least one
 * failed for a reason other than being gone.
 */
export function webPushChannel(
  options: WebPushChannelOptions,
): NotificationChannel {
  const build = options.message ?? defaultPayload;

  return {
    apiVersion: 1,
    name: options.name ?? "push",
    async send(message): Promise<NotificationSendResult> {
      const targets = await options.devices
        .tokensFor([message.userId])
        .orThrow();

      const tokens = targets
        .filter((target) => target.provider === "webpush")
        .map((target) => target.token);

      if (tokens.length === 0) {
        return { status: "skipped", provider: "webpush" };
      }

      const results = await options.push.send(
        tokens,
        build(message),
        options.options,
      );

      if (results.some((result) => result.ok)) {
        return { provider: "webpush" };
      }

      const failed = results.find((result) => !result.gone);

      if (failed !== undefined) {
        throw new Error(
          `Web Push failed with ${String(failed.status)}: ${failed.error ?? "unknown"}`,
        );
      }

      return { status: "skipped", provider: "webpush" };
    },
  };
}
