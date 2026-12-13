import type { Codec } from "../schema/types.ts";

import { isPlainObject } from "../core/clone.ts";
import { DbException, dbError } from "../core/errors.ts";
import { temporal } from "../core/temporal-required.ts";
import { temporalText } from "../core/temporal.ts";

/** ISO text of a `Date`; an invalid date has none. */
export function dateText(value: Date): string {
  if (Number.isNaN(value.getTime())) {
    throw new DbException(dbError("invalid_value", "The Date is invalid"));
  }

  return value.toISOString();
}

/**
 * Wire form of an app value: Temporal values and `Date` to ISO text, `bigint`
 * to decimal text.
 */
export function encodeValue(value: unknown): unknown {
  if (typeof value !== "object" || value === null) {
    return typeof value === "bigint" ? value.toString() : value;
  }

  if (value instanceof Date) {
    return dateText(value);
  }

  const text = temporalText(value);

  if (text !== undefined) {
    return text;
  }

  if (Array.isArray(value)) {
    return value.map(encodeValue);
  }

  return value;
}

/**
 * Wire form of a function argument or query parameter: `encodeValue`, also
 * inside plain objects, so a json or jsonb argument carries ISO text and
 * decimal `bigint` text at any depth. Other objects (`Uint8Array`, class
 * instances) pass through.
 */
export function encodeArgument(value: unknown): unknown {
  if (Array.isArray(value)) {
    return value.map(encodeArgument);
  }

  if (isPlainObject(value)) {
    const out: Record<string, unknown> = {};

    for (const [key, item] of Object.entries(value)) {
      out[key] = encodeArgument(item);
    }

    return out;
  }

  return encodeValue(value);
}

/**
 * The arguments of a function call in wire form, without the ones left
 * `undefined` so the function's defaults apply.
 */
export function encodeArguments(
  args: Readonly<Record<string, unknown>>,
): Record<string, unknown> {
  const out: Record<string, unknown> = {};

  for (const [key, value] of Object.entries(args)) {
    if (value !== undefined) {
      out[key] = encodeArgument(value);
    }
  }

  return out;
}

/** Postgres timestamps can be `infinity`; Temporal has no such value. */
function finite(value: unknown, type: string): string {
  const text = String(value);

  if (text === "infinity" || text === "-infinity") {
    throw new DbException(
      dbError("invalid_value", `${text} can't be held by a Temporal.${type}`),
    );
  }

  return text;
}

const TIMESTAMPTZ =
  /^(\d{4,})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?(?:(Z)|([+-])(\d{2})(?::?(\d{2}))?(?::?(\d{2}))?)$/;

/**
 * `timestamptz` text in UTC as ISO 8601 with a `Z`, from either PostgREST's
 * form (`2026-10-21T07:10:00.123456+00:00`) or Postgres text (`2026-10-21
 * 07:10:00.123456+02`). The fraction keeps every digit it had, so no
 * microsecond is lost; `infinity` and `-infinity` pass through.
 */
export function utcText(value: unknown): string {
  const text = String(value);

  if (text === "infinity" || text === "-infinity") {
    return text;
  }

  const match = TIMESTAMPTZ.exec(text);

  if (!match) {
    throw new DbException(
      dbError("invalid_value", `${text} is not a timestamptz`),
    );
  }

  const [, year, month, day, hour, minute, second, fraction, zulu, sign] =
    match;

  const offset = zulu
    ? 0
    : (sign === "-" ? -1 : 1) *
      (Number(match[10]) * 3600 +
        Number(match[11] ?? 0) * 60 +
        Number(match[12] ?? 0));

  const utc = new Date(0);
  utc.setUTCFullYear(Number(year), Number(month) - 1, Number(day));
  utc.setUTCHours(Number(hour), Number(minute), Number(second) - offset, 0);

  if (Number.isNaN(utc.getTime())) {
    throw new DbException(
      dbError("invalid_value", `${text} is not a timestamptz`),
    );
  }

  const seconds = utc.toISOString().slice(0, -5);

  return `${seconds}${fraction ? `.${fraction}` : ""}Z`;
}

/**
 * `parse()`, with a parse failure as an `invalid_value` error, so a read
 * returns it in its `Result` instead of rejecting.
 */
function parsed<T>(text: string, type: string, parse: () => T): T {
  try {
    return parse();
  } catch (cause) {
    const reason = cause instanceof Error ? `: ${cause.message}` : "";

    throw new DbException(
      dbError("invalid_value", `${text} can't be read as a ${type}${reason}`),
    );
  }
}

/** App form of one wire scalar for a column with `codec`. */
export function decodeScalar(codec: Codec, value: unknown): unknown {
  if (value === null || value === undefined) {
    return value;
  }

  switch (codec) {
    case "instant": {
      const text = finite(value, "Instant");
      const { Instant } = temporal();

      return parsed(text, "Temporal.Instant", () => Instant.from(text));
    }

    case "plainDateTime": {
      const text = finite(value, "PlainDateTime");
      const { PlainDateTime } = temporal();

      return parsed(text, "Temporal.PlainDateTime", () =>
        PlainDateTime.from(text),
      );
    }

    case "bigint": {
      // SAFETY: codec columns are selected with a text cast, so they arrive as strings.
      const text = value as string;

      return parsed(text, "bigint", () => BigInt(text));
    }

    case "string": {
      return String(value);
    }

    case "utcString": {
      return utcText(value);
    }

    default: {
      const exhaustive: never = codec;

      return exhaustive;
    }
  }
}

/** App form of a wire value for a column with `codec`. */
export function decodeValue(codec: Codec, value: unknown): unknown {
  return Array.isArray(value)
    ? value.map((item) => decodeScalar(codec, item))
    : decodeScalar(codec, value);
}
