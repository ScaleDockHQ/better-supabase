/**
 * GS1 identification keys (GS1 General Specifications 26.0) and the GS1 Digital
 * Link URI syntax (1.4). Each check counts the mod-10 check digit of section
 * 7.9.1, so a key with a typo is refused.
 */

/** The GS1 resolver Digital Link URIs default to. */
export const GS1_RESOLVER = "https://id.gs1.org";

/** The mod-10 check digit of the digits before it, as GS1 counts it. */
export function gs1CheckDigit(digits: string): number {
  if (!/^\d+$/.test(digits)) {
    throw new TypeError(`gs1CheckDigit: "${digits}" is not a string of digits`);
  }

  let sum = 0;

  // The digit next to the check digit weighs 3, the one before it 1, and so on.
  for (let index = 0; index < digits.length; index += 1) {
    const digit = Number(digits[digits.length - 1 - index]);

    sum += index % 2 === 0 ? digit * 3 : digit;
  }

  return (10 - (sum % 10)) % 10;
}

/** Whether `value` is `length` digits ending in a valid check digit. */
function validKey(value: string, length: number): boolean {
  return (
    value.length === length &&
    /^\d+$/.test(value) &&
    gs1CheckDigit(value.slice(0, -1)) === Number(value.slice(-1))
  );
}

/**
 * A GTIN-8, -12, -13 or -14 as GTIN-14 (padded with zeros on the left), or
 * `undefined` when it has another length, a character that is not a digit, or a
 * wrong check digit. Spaces and hyphens between digits are ignored.
 */
export function parseGtin(value: string): string | undefined {
  const digits = value.trim().replaceAll(/[\s-]/g, "");

  if (![8, 12, 13, 14].includes(digits.length)) {
    return undefined;
  }

  const gtin14 = digits.padStart(14, "0");

  return validKey(gtin14, 14) ? gtin14 : undefined;
}

/** Whether `value` is a 13-digit Global Location Number (GLN). */
export function isGln(value: string): boolean {
  return validKey(value, 13);
}

/** Whether `value` is an 18-digit Serial Shipping Container Code (SSCC). */
export function isSscc(value: string): boolean {
  return validKey(value, 18);
}

/** What `gs1DigitalLink` puts in a URI. */
export interface Gs1DigitalLinkInput {
  /** Any GTIN length; written as GTIN-14 (AI 01). */
  readonly gtin: string;
  /** The batch or lot number (AI 10). */
  readonly lot?: string;
  /** The serial number (AI 21). */
  readonly serial?: string;
  /** The expiry date (AI 17), written as `YYMMDD`. */
  readonly expiry?: Temporal.PlainDate;
  /** The resolver's origin. Defaults to `GS1_RESOLVER`. */
  readonly domain?: string;
}

/** GS1 AI encodable character set 82, the characters lot and serial take. */
const CSET_82 = /^[!"%&'()*+,\-./0-9:;<=>?A-Z_a-z]{1,20}$/;

function attribute(name: string, value: string): string {
  if (!CSET_82.test(value)) {
    throw new TypeError(
      `gs1DigitalLink: the ${name} must be 1 to 20 characters of GS1 character set 82`,
    );
  }

  return encodeURIComponent(value);
}

/**
 * A GS1 Digital Link URI for a trade item, such as
 * `https://id.gs1.org/01/09506000134352/10/ABC1/21/12345?17=271231`: the GTIN
 * as the primary key, then the lot and the serial number as path qualifiers,
 * and the expiry date as a query attribute. Throws a `TypeError` for an invalid
 * GTIN or a lot or serial number outside GS1 character set 82.
 */
export function gs1DigitalLink(input: Gs1DigitalLinkInput): string {
  const gtin = parseGtin(input.gtin);

  if (gtin === undefined) {
    throw new TypeError(`gs1DigitalLink: "${input.gtin}" is not a valid GTIN`);
  }

  const domain = (input.domain ?? GS1_RESOLVER).replace(/\/+$/, "");

  const lot =
    input.lot === undefined ? "" : `/10/${attribute("lot", input.lot)}`;

  const serial =
    input.serial === undefined
      ? ""
      : `/21/${attribute("serial", input.serial)}`;

  const expiry =
    input.expiry === undefined
      ? ""
      : `?17=${String(input.expiry.year % 100).padStart(2, "0")}${String(input.expiry.month).padStart(2, "0")}${String(input.expiry.day).padStart(2, "0")}`;

  return `${domain}/01/${gtin}${lot}${serial}${expiry}`;
}
