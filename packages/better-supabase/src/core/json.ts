/**
 * A `JSON.stringify` replacer: `bigint` values become decimal strings, as the
 * wire codec writes them.
 */
export function jsonReplacer(_key: string, value: unknown): unknown {
  return typeof value === "bigint" ? value.toString() : value;
}

/** A whole `timestamptz` in UTC as Postgres writes it into JSON. */
const POSTGRES_UTC =
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?\+00:00$/;

/**
 * `jsonReplacer` that also writes a UTC timestamp from Postgres
 * (`2026-01-05T09:00:00+00:00`) with `Z`, the form RFC 3339 clients and
 * `Temporal.Instant` use. Every fraction digit stays.
 */
export function wireReplacer(key: string, value: unknown): unknown {
  return typeof value === "string" &&
    value.endsWith("+00:00") &&
    POSTGRES_UTC.test(value)
    ? `${value.slice(0, -6)}Z`
    : jsonReplacer(key, value);
}

/**
 * `Response.json` that writes `bigint` values as decimal strings instead of
 * throwing.
 */
export function jsonResponse(
  data: unknown,
  init: ResponseInit = {},
  replacer: typeof jsonReplacer = jsonReplacer,
): Response {
  const headers = new Headers(init.headers);

  if (!headers.has("content-type")) {
    headers.set("content-type", "application/json");
  }

  return new Response(JSON.stringify(data, replacer), { ...init, headers });
}
