// The number formats of a UBL document: quantities, percentages and prices.

/** A quantity as an exact decimal: digits over a power of ten. */
export function decimalOf(value: number): {
  readonly digits: bigint;
  readonly scale: bigint;
} {
  const text = Number.isInteger(value) ? String(value) : value.toFixed(10);
  const [whole = "0", fraction = ""] = text.split(".");
  const trimmed = fraction.replace(/0+$/, "");

  return {
    digits: BigInt(whole + trimmed),
    scale: 10n ** BigInt(trimmed.length),
  };
}

/** A quantity as UBL decimal text, with only the decimals it has. */
export const quantityText = (value: number): string => {
  const { digits, scale } = decimalOf(value);
  const units = scale.toString().length - 1;

  if (units === 0) {
    return digits.toString();
  }

  const negative = digits < 0n;

  const padded = (negative ? -digits : digits)
    .toString()
    .padStart(units + 1, "0");

  return `${negative ? "-" : ""}${padded.slice(0, -units)}.${padded.slice(-units)}`;
};

/** Basis points as a percentage: 2100 is `21`, 550 is `5.5`. */
export const percentText = (bps: number): string =>
  quantityText(Math.round(bps) / 100);

/**
 * A scaled integer as a decimal with `places` decimals, trailing zeros trimmed
 * down to `keep` decimals.
 */
export function decimalText(
  value: bigint,
  places: number,
  keep: number,
): string {
  const negative = value < 0n;

  const digits = (negative ? -value : value)
    .toString()
    .padStart(places + 1, "0");

  const whole = digits.slice(0, digits.length - places);
  let fraction = places === 0 ? "" : digits.slice(-places);

  while (fraction.length > keep && fraction.endsWith("0")) {
    fraction = fraction.slice(0, -1);
  }

  return `${negative ? "-" : ""}${whole}${fraction === "" ? "" : `.${fraction}`}`;
}
