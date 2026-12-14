import type { EInvoiceEndpoint } from "./party.ts";

/** The Peppol scheme for a Dutch government OIN. */
export const OIN_SCHEME = "0190";

/** The Peppol scheme for a GS1 Global Location Number. */
export const GLN_SCHEME = "0088";

const strip = (value: string): string => value.replaceAll(/[\s-]/g, "");

/**
 * Whether `value` is a GLN: thirteen digits whose last is the GS1 mod-10 check
 * digit (weights 3 and 1 from the right, starting with 3 on the digit before
 * the check digit).
 */
export function isValidGln(value: string): boolean {
  if (!/^\d{13}$/.test(value)) {
    return false;
  }

  let total = 0;

  for (let index = 0; index < 12; index += 1) {
    const digit = Number(value[11 - index]);

    total += digit * (index % 2 === 0 ? 3 : 1);
  }

  return (10 - (total % 10)) % 10 === Number(value[12]);
}

/**
 * Whether `value` is an OIN (Organisatie-identificatienummer, the Dutch
 * government's organisation number): twenty digits. The OIN has no check digit;
 * its first eight digits identify the issuing register.
 */
export function isValidOin(value: string): boolean {
  return /^\d{20}$/.test(value);
}

/** The Peppol participant id of an OIN, on scheme `0190`. Throws a `RangeError`. */
export function endpointOfOin(oin: string): EInvoiceEndpoint {
  const id = strip(oin);

  if (!isValidOin(id)) {
    throw new RangeError("An OIN is 20 digits");
  }

  return { scheme: OIN_SCHEME, id };
}

/** The Peppol participant id of a GLN, on scheme `0088`. Throws a `RangeError`. */
export function endpointOfGln(gln: string): EInvoiceEndpoint {
  const id = strip(gln);

  if (!isValidGln(id)) {
    throw new RangeError("A GLN is 13 digits with a valid mod-10 check digit");
  }

  return { scheme: GLN_SCHEME, id };
}

/**
 * Why a participant id is wrong, or `undefined`. Only the schemes with a check
 * rule here are checked: `0088` (GLN) and `0190` (OIN).
 */
export function participantIdProblem(
  endpoint: EInvoiceEndpoint,
): string | undefined {
  if (endpoint.scheme === GLN_SCHEME && !isValidGln(endpoint.id)) {
    return "a GLN is 13 digits with a valid mod-10 check digit";
  }

  if (endpoint.scheme === OIN_SCHEME && !isValidOin(endpoint.id)) {
    return "an OIN is exactly 20 digits";
  }

  return undefined;
}

/** What a customer stores for routing. */
export interface RoutingIdentifiers {
  readonly oin?: string | undefined;
  readonly gln?: string | undefined;
  /** The participant id already stored, such as a KVK number on `0106`. */
  readonly endpoint?: EInvoiceEndpoint | undefined;
}

/**
 * The participant id to route a document to: the OIN (government) first, then
 * the GLN, then the stored endpoint. Throws a `RangeError` for an invalid OIN
 * or GLN, so a wrong number never reaches the network.
 */
export function routingEndpoint(
  identifiers: RoutingIdentifiers,
): EInvoiceEndpoint | undefined {
  if (identifiers.oin !== undefined && identifiers.oin !== "") {
    return endpointOfOin(identifiers.oin);
  }

  if (identifiers.gln !== undefined && identifiers.gln !== "") {
    return endpointOfGln(identifiers.gln);
  }

  return identifiers.endpoint;
}
