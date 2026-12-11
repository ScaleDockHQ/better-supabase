import { isRecord } from "./guards.ts";

/**
 * `value` in the JSON Canonicalization Scheme (RFC 8785): no whitespace,
 * numbers and strings as ECMAScript's `JSON.stringify` prints them, and object
 * keys sorted by their UTF-16 code units at every level. Unlike
 * `JSON.stringify` over a sorted object, keys that look like integers sort with
 * the others. Keys whose value is `undefined` are left out, as in JSON. Throws
 * a `TypeError` for a number that is not finite, which JSON can't hold.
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

  if (isRecord(value)) {
    const keys = Object.keys(value)
      .filter((key) => value[key] !== undefined)
      .toSorted((a, b) => (a < b ? -1 : a > b ? 1 : 0));

    return `{${keys.map((key) => `${JSON.stringify(key)}:${jcs(value[key])}`).join(",")}}`;
  }

  throw new TypeError(`RFC 8785 has no form for a ${typeof value}`);
}
