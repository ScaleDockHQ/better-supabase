import { isRecord } from "./guards.ts";

/**
 * `value` in the JSON Canonicalization Scheme (RFC 8785): no whitespace,
 * numbers and strings as ECMAScript's `JSON.stringify` prints them, and object
 * keys sorted by their UTF-16 code units at every level. Unlike
 * `JSON.stringify` over a sorted object, keys that look like integers sort with
 * the others. Keys whose value is `undefined` are left out, as in JSON. A value
 * with a `toJSON` method (a `Date`, a Temporal value) is written as what it
 * returns, as `JSON.stringify` does. Throws a `TypeError` for a number that is
 * not finite and for an object that is neither plain nor has `toJSON` (a `Map`,
 * a `Set`), which JSON would write as `{}`.
 */
export function jcs(value: unknown): string {
  if (value === null || typeof value === "boolean") {
    return JSON.stringify(value);
  }

  if (typeof value === "number") {
    if (!Number.isFinite(value)) {
      throw new TypeError(`RFC 8785 has no form for ${String(value)}`);
    }

    return JSON.stringify(value);
  }

  if (typeof value === "string") {
    return JSON.stringify(value);
  }

  if (Array.isArray(value)) {
    return `[${value.map((item: unknown) => (item === undefined ? "null" : jcs(item))).join(",")}]`;
  }

  const toJSON = isRecord(value) ? value["toJSON"] : undefined;

  if (typeof toJSON === "function") {
    const json: unknown = toJSON.call(value);

    return jcs(json);
  }

  if (isRecord(value) && isPlain(value)) {
    const keys = Object.keys(value)
      .filter((key) => value[key] !== undefined)
      .toSorted((a, b) => (a < b ? -1 : a > b ? 1 : 0));

    return `{${keys.map((key) => `${JSON.stringify(key)}:${jcs(value[key])}`).join(",")}}`;
  }

  throw new TypeError(
    `RFC 8785 has no form for a ${isRecord(value) ? "non-plain object" : typeof value}`,
  );
}

/** An object literal or a null-prototype object, not a class instance. */
function isPlain(value: object): boolean {
  const proto: unknown = Object.getPrototypeOf(value);

  return proto === null || proto === Object.prototype;
}
