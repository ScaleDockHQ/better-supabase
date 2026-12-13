import { escapeXml } from "../core/xml-escape.ts";

/** Text helpers shared by the SEPA XML writers (pain.001 and pain.008). */

const IBAN = /^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$/;
const BIC = /^[A-Z]{6}[A-Z0-9]{2}(?:[A-Z0-9]{3})?$/;
const DISALLOWED = /[^a-zA-Z0-9/\-?:().,'+ ]/g;
const COMBINING = /\p{M}/gu;
const SPACES = / {2,}/g;

/** The text in the SEPA character set (the Latin subset), cut to `max`. */
export function sepaText(value: string, max: number): string {
  return value
    .normalize("NFKD")
    .replaceAll(COMBINING, "")
    .replaceAll(DISALLOWED, " ")
    .replaceAll(SPACES, " ")
    .trim()
    .slice(0, max);
}

export const tag = (name: string, value: string): string =>
  `<${name}>${escapeXml(value)}</${name}>`;

export function required(value: string, max: number, field: string): string {
  const text = sepaText(value, max);

  if (text === "") {
    throw new RangeError(`${field} needs at least one SEPA character`);
  }

  return text;
}

export function iban(value: string, field: string): string {
  const text = value.replaceAll(/\s/g, "").toUpperCase();

  if (!IBAN.test(text)) {
    throw new RangeError(`${field} is not an IBAN: "${value}"`);
  }

  return text;
}

export function bicTag(value: string | undefined, field: string): string {
  if (value === undefined || value === "") {
    return "<FinInstnId><Othr><Id>NOTPROVIDED</Id></Othr></FinInstnId>";
  }

  const text = value.replaceAll(/\s/g, "").toUpperCase();

  if (!BIC.test(text)) {
    throw new RangeError(`${field} is not a BIC: "${value}"`);
  }

  return `<FinInstnId>${tag("BICFI", text)}</FinInstnId>`;
}

/** The SEPA restricted character set, without the space. */
const IDENTIFIER = /^[a-zA-Z0-9/\-?:().,'+]+$/;

/**
 * An id the bank matches as given (MsgId, EndToEndId, MndtId): 1 to 35
 * characters of the SEPA set, no space, and no `/` at either end or `//` (EPC).
 * It is never transliterated, since a changed mandate or end-to-end id no
 * longer matches the one stored and signed.
 */
export function identifier(value: string, field: string): string {
  const text = value.trim();

  if (text.length < 1 || text.length > 35 || !IDENTIFIER.test(text)) {
    throw new RangeError(
      `${field} is 1 to 35 characters of a-z, A-Z, 0-9 and / - ? : ( ) . , ' +, without spaces: "${value}"`,
    );
  }

  if (text.startsWith("/") || text.endsWith("/") || text.includes("//")) {
    throw new RangeError(
      `${field} can't start or end with "/" or hold "//": "${value}"`,
    );
  }

  return text;
}
