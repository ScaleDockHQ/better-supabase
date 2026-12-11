import type { AsyncResult } from "../../core/result.ts";
import type { Notifications, NotificationTypes } from "./api-types.ts";
import type { UnsubscribeTarget } from "./delivery.ts";

import {
  methodNotAllowed,
  problemResponse,
  statusProblem,
} from "../../core/problem.ts";

/**
 * What one unsubscribe link ends. With `userId` and `type` it turns that
 * notification type off for the reader; otherwise it suppresses the address on
 * the channel.
 */
export interface UnsubscribeScope {
  /** The recipient's address, stored in lower case. */
  readonly address: string;
  /** Default `email`. */
  readonly channel?: string;
  /** The reader, for a notification type preference. */
  readonly userId?: string;
  /** The notification type the reader leaves, or `*` for all. Needs `userId`. */
  readonly type?: string;
  /** The organization of the preference; everywhere when left out. */
  readonly tenant?: string;
  /**
   * The list the mail came from, such as `sequence:<id>`, kept on the
   * suppression.
   */
  readonly list?: string;
}

export interface UnsubscribeTargetOptions {
  /**
   * The public `https:` route that runs `createUnsubscribeHandler`. The token
   * goes in its `token` query parameter.
   */
  readonly url: string;
  /** The secret the handler opens tokens with, at least 32 characters. */
  readonly secret: string;
  readonly scope: UnsubscribeScope;
  /** A `mailto:` address next to the one-click URL. */
  readonly mailto?: string;
}

const encoder = new TextEncoder();
const decoder = new TextDecoder();

/** The token format: a version octet, the 12-octet IV, then the ciphertext. */
const VERSION = 1;

const IV_LENGTH = 12;

const MIN_SECRET = 32;

const base64Url = (bytes: Uint8Array): string => {
  let binary = "";

  for (const byte of bytes) {
    binary += String.fromCodePoint(byte);
  }

  return btoa(binary)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/[=]+$/, "");
};

function fromBase64Url(value: string): Uint8Array | undefined {
  if (!/^[A-Za-z0-9_-]+$/.test(value)) {
    return undefined;
  }

  try {
    const binary = atob(value.replaceAll("-", "+").replaceAll("_", "/"));

    return Uint8Array.from(binary, (char) => char.codePointAt(0) ?? 0);
  } catch {
    return undefined;
  }
}

function checkSecret(secret: string): void {
  if (secret.length < MIN_SECRET) {
    throw new TypeError(
      `The unsubscribe secret needs at least ${String(MIN_SECRET)} characters`,
    );
  }
}

/**
 * The AES-GCM key HKDF derives from the secret, so a token can't be read or
 * forged.
 */
async function tokenKey(secret: string): Promise<CryptoKey> {
  const material = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    "HKDF",
    false,
    ["deriveKey"],
  );

  return crypto.subtle.deriveKey(
    {
      name: "HKDF",
      hash: "SHA-256",
      salt: new Uint8Array(0),
      info: encoder.encode("better-supabase unsubscribe v1"),
    },
    material,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"],
  );
}

/** The scope as short keys, without the ones left out. */
function packScope(scope: UnsubscribeScope): Record<string, string> {
  const packed: Record<string, string> = {
    a: scope.address.trim().toLowerCase(),
  };

  const optional = {
    c: scope.channel,
    u: scope.userId,
    y: scope.type,
    t: scope.tenant,
    l: scope.list,
  };

  for (const [key, value] of Object.entries(optional)) {
    if (value !== undefined) {
      packed[key] = value;
    }
  }

  return packed;
}

function unpackScope(value: unknown): UnsubscribeScope | undefined {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    return undefined;
  }

  const entries = Object.entries(value);

  if (entries.some(([, entry]) => typeof entry !== "string")) {
    return undefined;
  }

  // SAFETY: every value was checked to be a string above.
  const packed = Object.fromEntries(entries) as Readonly<
    Record<string, string>
  >;

  const address = packed["a"];

  if (address === undefined || !address.includes("@")) {
    return undefined;
  }

  const optional = {
    channel: packed["c"],
    userId: packed["u"],
    type: packed["y"],
    tenant: packed["t"],
    list: packed["l"],
  };

  return {
    address,
    ...Object.fromEntries(
      Object.entries(optional).filter(([, entry]) => entry !== undefined),
    ),
  };
}

/** Seals a scope into an opaque token: AES-256-GCM under a key from `secret`. */
export async function unsubscribeToken(
  secret: string,
  scope: UnsubscribeScope,
): Promise<string> {
  checkSecret(secret);

  const iv = crypto.getRandomValues(new Uint8Array(IV_LENGTH));

  const sealed = new Uint8Array(
    await crypto.subtle.encrypt(
      { name: "AES-GCM", iv },
      await tokenKey(secret),
      encoder.encode(JSON.stringify(packScope(scope))),
    ),
  );

  return base64Url(Uint8Array.of(VERSION, ...iv, ...sealed));
}

/** Opens a token from `unsubscribeToken`; `undefined` for one it didn't seal. */
export async function openUnsubscribeToken(
  secret: string,
  token: string,
): Promise<UnsubscribeScope | undefined> {
  checkSecret(secret);

  const bytes = fromBase64Url(token);

  if (
    bytes === undefined ||
    bytes[0] !== VERSION ||
    bytes.length <= 1 + IV_LENGTH
  ) {
    return undefined;
  }

  try {
    const plain = await crypto.subtle.decrypt(
      { name: "AES-GCM", iv: bytes.slice(1, 1 + IV_LENGTH) },
      await tokenKey(secret),
      bytes.slice(1 + IV_LENGTH),
    );

    return unpackScope(JSON.parse(decoder.decode(plain)));
  } catch {
    return undefined;
  }
}

/**
 * The unsubscribe target for one message (RFC 8058): the one-click `url` with
 * an opaque token that alone names the recipient and what they leave, sealed
 * with `secret`. Pass it to `mailHeaders`, or return it from the email
 * channel's `unsubscribe` option. Throws a `TypeError` for a URL that isn't
 * `https:` or a short secret.
 */
export async function unsubscribeTarget(
  options: UnsubscribeTargetOptions,
): Promise<UnsubscribeTarget> {
  if (!URL.canParse(options.url) || !options.url.startsWith("https://")) {
    throw new TypeError(
      `The unsubscribe URL "${options.url}" must be an https URL (RFC 8058)`,
    );
  }

  const url = new URL(options.url);
  url.searchParams.set(
    "token",
    await unsubscribeToken(options.secret, options.scope),
  );

  return {
    url: url.href,
    ...(options.mailto === undefined ? {} : { mailto: options.mailto }),
  };
}

export interface UnsubscribeHandlerOptions {
  /** The secret `unsubscribeTarget` sealed the tokens with. */
  readonly secret: string;
  /**
   * The notifications client over the service role. A scope with `userId` and
   * `type` turns the type off for the reader on the channel; any other scope
   * suppresses the address with reason `manual`.
   */
  readonly notifications?: Pick<
    Notifications<NotificationTypes>,
    "setPreference" | "suppress"
  >;
  /**
   * Runs after the default, or instead of it without `notifications`, such as
   * ending the recipient's sequence runs.
   */
  readonly apply?: (scope: UnsubscribeScope) => AsyncResult<unknown>;
}

// One multipart part named `List-Unsubscribe` whose value is `One-Click`.
const MULTIPART_ONE_CLICK =
  /content-disposition:\s*form-data;\s*name="List-Unsubscribe"[^\r\n]*\r?\n(?:[^\r\n]+\r?\n)*\r?\nOne-Click\r?\n/i;

/**
 * Whether the body is the RFC 8058 `List-Unsubscribe=One-Click` pair. It reads
 * the body as text, because some runtimes' `FormData` (React Native's) has no
 * `get`.
 */
async function oneClick(request: Request): Promise<boolean> {
  const type = request.headers.get("content-type") ?? "";

  try {
    const body = await request.text();

    if (/^application\/x-www-form-urlencoded\b/i.test(type)) {
      return new URLSearchParams(body).get("List-Unsubscribe") === "One-Click";
    }

    return (
      /^multipart\/form-data\b/i.test(type) && MULTIPART_ONE_CLICK.test(body)
    );
  } catch {
    return false;
  }
}

/**
 * The RFC 8058 one-click endpoint. It answers only a `POST` whose body is
 * `List-Unsubscribe=One-Click` (form-urlencoded or multipart) to the URL
 * `unsubscribeTarget` built, reads nothing but the token in that URL (no
 * cookies, no authorization) and never redirects. A valid token updates the
 * notification preferences or suppresses the address, and answers 200.
 *
 * ```ts
 * export const POST = createUnsubscribeHandler({
 *   secret: env.BETTER_SUPABASE_UNSUBSCRIBE_SECRET,
 *   notifications: createNotifications({
 *     transport: serviceTransport,
 *     types,
 *   }),
 * });
 * ```
 */
export function createUnsubscribeHandler(
  options: UnsubscribeHandlerOptions,
): (request: Request) => Promise<Response> {
  checkSecret(options.secret);

  if (options.notifications === undefined && options.apply === undefined) {
    throw new TypeError(
      "createUnsubscribeHandler needs notifications, apply or both",
    );
  }

  const run = async (
    scope: UnsubscribeScope,
  ): Promise<Response | undefined> => {
    const { notifications } = options;
    const channel = scope.channel ?? "email";

    if (notifications !== undefined) {
      const done =
        scope.userId !== undefined && scope.type !== undefined
          ? await notifications.setPreference({
              type: scope.type,
              channel,
              enabled: false,
              userId: scope.userId,
              ...(scope.tenant === undefined ? {} : { tenant: scope.tenant }),
            })
          : await notifications.suppress({
              address: scope.address,
              reason: "manual",
              channel,
              detail: {
                source: "one-click",
                ...(scope.list === undefined ? {} : { list: scope.list }),
              },
            });

      if (!done.ok) {
        return problemResponse(done.error);
      }
    }

    if (options.apply !== undefined) {
      const applied = await options.apply(scope);

      if (!applied.ok) {
        return problemResponse(applied.error);
      }
    }

    return undefined;
  };

  return async (request) => {
    if (request.method !== "POST") {
      return methodNotAllowed(["POST"]);
    }

    if (!(await oneClick(request))) {
      return statusProblem(400, {
        detail: "The body must be List-Unsubscribe=One-Click.",
      });
    }

    const token = new URL(request.url).searchParams.get("token");

    const scope =
      token === null
        ? undefined
        : await openUnsubscribeToken(options.secret, token);

    if (scope === undefined) {
      return statusProblem(404, {
        detail: "This unsubscribe link is unknown.",
      });
    }

    const failed = await run(scope);

    return (
      failed ??
      new Response(null, {
        status: 200,
        headers: { "cache-control": "no-store" },
      })
    );
  };
}
