// Created on first use: React Native and some test runtimes have no global at import time.
let encoder: InstanceType<typeof TextEncoder> | undefined;
let decoder: InstanceType<typeof TextDecoder> | undefined;

/** Standard base64 (RFC 4648 section 4) of `input`, with padding. */
export function toBase64(input: Uint8Array | string): string {
  const bytes =
    typeof input === "string"
      ? (encoder ??= new TextEncoder()).encode(input)
      : input;

  let binary = "";

  for (const byte of bytes) {
    binary += String.fromCodePoint(byte);
  }

  return btoa(binary);
}

/**
 * `Uint8Array.fromBase64` (TC39 proposal-arraybuffer-base64), where the runtime
 * has it.
 */
type PlatformFromBase64 = (
  text: string,
  options: { readonly alphabet: "base64" | "base64url" },
) => Uint8Array<ArrayBuffer>;

/**
 * The platform decoder, about 40 times faster than a decode through `atob` and
 * a byte loop on a 7 KB session cookie. Read once: Node 26, Deno, Bun and
 * current browsers have it; older runtimes fall back to `atob`.
 */
const platformFromBase64: PlatformFromBase64 | null = (() => {
  // SAFETY: only read after a typeof check; the signature is the proposal's.
  const decode = (Uint8Array as { fromBase64?: unknown }).fromBase64;

  if (typeof decode !== "function") {
    return null;
  }

  // SAFETY: `fromBase64` is a function on Uint8Array, the proposal's decoder.
  return decode.bind(Uint8Array) as PlatformFromBase64;
})();

const WHITESPACE = /[\t\n\f\r ]/;
const URL_SAFE = /[-_]/;

/** Bytes of standard or URL-safe base64, padded or not. Throws on invalid input. */
export function fromBase64(text: string): Uint8Array<ArrayBuffer> {
  if (platformFromBase64 !== null) {
    // Postgres encode() wraps lines every 76 characters.
    const compact = WHITESPACE.test(text)
      ? text.replaceAll(/[\t\n\f\r ]/g, "")
      : text;

    try {
      return platformFromBase64(compact, {
        alphabet: URL_SAFE.test(compact) ? "base64url" : "base64",
      });
    } catch {
      // The error `atob` throws, so callers see one error on every runtime.
      throw new DOMException("Invalid character", "InvalidCharacterError");
    }
  }

  // Postgres encode() wraps lines every 76 characters; atob ignores the
  // whitespace, but the padding must be counted without it.
  const base64 = text
    .replaceAll(/[\t\n\f\r ]/g, "")
    .replaceAll("-", "+")
    .replaceAll("_", "/");

  const binary = atob(base64 + "=".repeat((4 - (base64.length % 4)) % 4));
  const bytes = new Uint8Array(binary.length);

  for (let index = 0; index < binary.length; index += 1) {
    bytes[index] = binary.codePointAt(index) ?? 0;
  }

  return bytes;
}

/** URL-safe base64 (RFC 4648 section 5) of `input`, without padding. */
export function toBase64Url(input: Uint8Array | string): string {
  return toBase64(input)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/[=]+$/, "");
}

/** UTF-8 text of base64 or base64url. Throws on invalid input. */
export function base64ToText(text: string): string {
  return (decoder ??= new TextDecoder()).decode(fromBase64(text));
}

/**
 * The payload of a JWT, decoded without verifying the signature. Only for
 * reading claims such as `exp` from a token that is verified elsewhere.
 */
export function decodeJwtPayload(
  token: string,
): Record<string, unknown> | undefined {
  return decodeJwtPart(token, 1);
}

/** The protected header of a JWT (`alg`, `kid`), decoded without verifying it. */
export function decodeJwtHeader(
  token: string,
): Record<string, unknown> | undefined {
  return decodeJwtPart(token, 0);
}

function decodeJwtPart(
  token: string,
  index: number,
): Record<string, unknown> | undefined {
  const part = token.split(".")[index];

  if (!part) {
    return undefined;
  }

  try {
    const parsed: unknown = JSON.parse(base64ToText(part));

    // SAFETY: parsed is a non-null object, and callers check each claim they read.
    return typeof parsed === "object" && parsed !== null
      ? (parsed as Record<string, unknown>)
      : undefined;
  } catch {
    return undefined;
  }
}
