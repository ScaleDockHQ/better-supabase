/* oxlint-disable eslint/no-bitwise -- FNV-1a works on 32-bit integers. */

import type { Result } from "./result.ts";

import { base64ToText, toBase64Url } from "./base64.ts";
import { dbError } from "./errors.ts";
import { isList } from "./guards.ts";
import { err, ok } from "./result.ts";

interface BoundCursor {
  /** The hash of the sort the cursor was made for (`sortKey`). */
  readonly s: string;
  readonly v: unknown[];
}

function isBound(value: unknown): value is BoundCursor {
  return (
    typeof value === "object" &&
    value !== null &&
    "s" in value &&
    typeof value.s === "string" &&
    "v" in value &&
    Array.isArray(value.v)
  );
}

function parse(cursor: string): unknown {
  try {
    return JSON.parse(base64ToText(cursor));
  } catch {
    return undefined;
  }
}

/** Opaque, URL-safe keyset cursor. */
export function encodeCursor(values: readonly unknown[]): string {
  return toBase64Url(JSON.stringify(values));
}

/** The values of a cursor from `encodeCursor` or from `page()`. */
export function decodeCursor(cursor: string): unknown[] | undefined {
  const parsed = parse(cursor);

  if (isList(parsed)) {
    return [...parsed];
  }

  return isBound(parsed) ? parsed.v : undefined;
}

/**
 * The opaque `nextCursor` of a block list page: base64url, without padding, of
 * the JSON array of the page's last sort keys. Callers pass it back as `after`
 * and never read or build it.
 */
export function encodePageCursor(keys: readonly string[]): string {
  return encodeCursor(keys);
}

/**
 * The sort keys of a block list cursor from `encodePageCursor`, or an
 * `invalid_input` error (hint `CURSOR_INVALID`) for a cursor that is not one.
 * Blocks decode right before the SQL call, which takes the keys as `text[]`.
 */
export function decodePageCursor(cursor: string): Result<readonly string[]> {
  const parsed = parse(cursor);

  if (
    isList(parsed) &&
    parsed.every((key): key is string => typeof key === "string")
  ) {
    return ok(parsed);
  }

  return err(
    dbError(
      "invalid_input",
      "The cursor is not one a page returned; pass the previous page's nextCursor as after",
      { hint: "CURSOR_INVALID" },
    ),
  );
}

/**
 * `decodePageCursor` for an optional `after`: `undefined` stays `undefined`, so
 * the first page sends no keys.
 */
export function pageCursorKeys(
  after: string | undefined,
): Result<readonly string[] | undefined> {
  return after === undefined ? ok(undefined) : decodePageCursor(after);
}

/** A short FNV-1a hash of `text`, enough to tell two sorts apart. */
export function sortKey(text: string): string {
  let hash = 0x81_1c_9d_c5;

  for (let index = 0; index < text.length; index += 1) {
    hash ^= text.codePointAt(index) ?? 0;
    hash = Math.imul(hash, 0x01_00_01_93);
  }

  return (hash >>> 0).toString(36);
}

/** A `page()` cursor that only continues the sort `key` names. */
export function encodeBoundCursor(
  values: readonly unknown[],
  key: string,
): string {
  return toBase64Url(JSON.stringify({ s: key, v: values }));
}

/**
 * The values of a `page()` cursor made for the sort `key`. `sort` means the
 * cursor is valid but continues another sort or table.
 */
export function decodeBoundCursor(
  cursor: string,
  key: string,
): { readonly values: unknown[] } | { readonly invalid: "cursor" | "sort" } {
  const parsed = parse(cursor);

  if (!isBound(parsed)) {
    return { invalid: "cursor" };
  }

  return parsed.s === key ? { values: parsed.v } : { invalid: "sort" };
}
