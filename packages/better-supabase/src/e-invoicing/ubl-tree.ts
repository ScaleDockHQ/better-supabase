import { withoutTrailingZeros } from "../commerce/scaled.ts";
import { isRecord } from "../core/block-helpers.ts";

// Reads a UBL document as fast-xml-parser parses it, with the namespace
// prefixes removed and attributes under `@`.

export type Tree = Readonly<Record<string, unknown>>;

const first = (value: unknown): unknown =>
  Array.isArray(value) ? value[0] : value;

export function child(tree: unknown, key: string): Tree | undefined {
  const found = first(isRecord(tree) ? tree[key] : undefined);

  return isRecord(found) ? found : undefined;
}

export function children(tree: unknown, key: string): Tree[] {
  const found = isRecord(tree) ? tree[key] : undefined;
  const all = Array.isArray(found) ? found : [found];

  return all.filter(isRecord);
}

export function textOf(value: unknown): string | undefined {
  const found = first(value);

  if (typeof found === "string" || typeof found === "number") {
    const text = String(found).trim();

    return text === "" ? undefined : text;
  }

  return isRecord(found) ? textOf(found["#text"]) : undefined;
}

export const text = (tree: unknown, key: string): string | undefined =>
  textOf(isRecord(tree) ? tree[key] : undefined);

export const attribute = (
  tree: unknown,
  key: string,
  name: string,
): string | undefined => {
  const found = first(isRecord(tree) ? tree[key] : undefined);

  return isRecord(found) ? textOf(found[`@${name}`]) : undefined;
};

const DIGITS = 10;

/** Decimals as integers at this scale, so sums compare exactly. */
export const SCALE: bigint = 10n ** BigInt(DIGITS);

/**
 * A decimal as an integer at `SCALE`, or `undefined` when it is not one. EN
 * 16931 leaves the decimals of a unit price open, so digits past the scale are
 * cut off.
 */
export function decimalOf(value: string | undefined): bigint | undefined {
  if (value === undefined) {
    return undefined;
  }

  const match = /^([+-]?)(\d+)(?:\.(\d+))?$/.exec(value.trim());

  if (match === null) {
    return undefined;
  }

  const [, sign = "", whole = "0", fraction = ""] = match;

  const digits =
    BigInt(whole) * SCALE +
    BigInt(fraction.slice(0, DIGITS).padEnd(DIGITS, "0"));

  return sign === "-" ? -digits : digits;
}

/** Rounds a `SCALE` integer half away from zero to two decimals. */
export function roundCents(value: bigint): bigint {
  const step = SCALE / 100n;
  const half = step / 2n;
  const magnitude = value < 0n ? -value : value;
  const rounded = ((magnitude + half) / step) * step;

  return value < 0n ? -rounded : rounded;
}

export const abs = (value: bigint): bigint => (value < 0n ? -value : value);

export const show = (value: bigint): string => {
  const negative = value < 0n;
  const magnitude = abs(value);
  const whole = magnitude / SCALE;

  const fraction = withoutTrailingZeros(
    (magnitude % SCALE).toString().padStart(DIGITS, "0"),
  );

  return `${negative ? "-" : ""}${whole}${fraction === "" ? "" : `.${fraction}`}`;
};

export const sum = (values: readonly bigint[]): bigint =>
  values.reduce((total, value) => total + value, 0n);

/** Where a check reports a broken rule. */
export interface Checker {
  fatal(rule: string, detail?: string): void;
  /** Reports a rule that doesn't stop the document. */
  warning(rule: string, detail?: string): void;
}
