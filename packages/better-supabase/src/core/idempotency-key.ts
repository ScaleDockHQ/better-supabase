/**
 * The form field (or input property) that carries a submit's idempotency key.
 * The `$` keeps it apart from the action's own fields; it is removed before the
 * input schema runs.
 */
export const IDEMPOTENCY_FIELD = "$idempotencyKey";

/**
 * The part of Web Crypto a key needs. `getRandomValues` is generic so that the
 * DOM and the Node typings of `crypto` both fit it.
 */
interface KeySource {
  readonly randomUUID?: () => string;
  readonly getRandomValues: <T extends Uint8Array<ArrayBuffer>>(bytes: T) => T;
}

/**
 * A new key for one submit: a UUID, or 32 hex characters where
 * `crypto.randomUUID` is missing (a page on an insecure origin).
 */
export function newIdempotencyKey(source: KeySource = crypto): string {
  if (typeof source.randomUUID === "function") {
    return source.randomUUID();
  }

  return Array.from(source.getRandomValues(new Uint8Array(16)), (byte) =>
    byte.toString(16).padStart(2, "0"),
  ).join("");
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  if (value === null || typeof value !== "object") {
    return false;
  }

  // SAFETY: getPrototypeOf answers an object or null for any object.
  const prototype = Object.getPrototypeOf(value) as object | null;

  return prototype === Object.prototype || prototype === null;
}

/**
 * `input` with `key` in `IDEMPOTENCY_FIELD`, as a copy: a `FormData` or a plain
 * object. An input that already carries a key keeps it, and an input that can
 * carry no field (a string, an array, `undefined`) is returned as it is.
 */
export function withIdempotencyKey<I>(
  input: I,
  key: string = newIdempotencyKey(),
): I {
  if (input instanceof FormData) {
    if (input.has(IDEMPOTENCY_FIELD)) {
      return input;
    }

    const copy = new FormData();

    for (const [name, value] of input) {
      copy.append(name, value);
    }

    copy.set(IDEMPOTENCY_FIELD, key);

    // SAFETY: `I` is `FormData` here, and the copy is one.
    return copy as I;
  }

  if (!isPlainObject(input) || Object.hasOwn(input, IDEMPOTENCY_FIELD)) {
    return input;
  }

  return { ...input, [IDEMPOTENCY_FIELD]: key };
}
