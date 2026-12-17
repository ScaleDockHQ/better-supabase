const DECIMAL = /^([+-])?(\d+)(?:\.(\d+))?$/;

/** The longest decimal `parseScaled` reads; no amount comes near it. */
const MAX_LENGTH = 64;

/**
 * `digits` without its trailing zeros. A loop, because `/0+$/` takes quadratic
 * time on a long run of zeros that ends in another digit.
 */
export function withoutTrailingZeros(digits: string): string {
  let end = digits.length;

  while (end > 0 && digits[end - 1] === "0") {
    end -= 1;
  }

  return digits.slice(0, end);
}

/** Why `parseScaled` refused a text: not a decimal, or digits would be lost. */
export type ParseScaledError = "syntax" | "scale";

/**
 * Reads a decimal such as `"-1234.50"` as an integer count of 10^-`scale`
 * units. Digits that would be lost fail with `"scale"`; with `trimZeros`,
 * trailing zeros past the scale don't count as lost. A decimal of more than 64
 * characters fails with `"syntax"`, so a long one from outside costs no time.
 * `parseMoney` and the audit file readers share it and add their own errors.
 */
export function parseScaled(
  text: string,
  scale: number,
  trimZeros = false,
): bigint | ParseScaledError {
  const decimal = text.trim();

  if (decimal.length > MAX_LENGTH) {
    return "syntax";
  }

  const match = DECIMAL.exec(decimal);

  if (!match) {
    return "syntax";
  }

  const [, sign, whole = "0", rawFraction = ""] = match;
  const fraction = trimZeros ? withoutTrailingZeros(rawFraction) : rawFraction;

  if (fraction.length > scale) {
    return "scale";
  }

  const amount = BigInt(whole + fraction.padEnd(scale, "0"));

  return sign === "-" ? -amount : amount;
}
