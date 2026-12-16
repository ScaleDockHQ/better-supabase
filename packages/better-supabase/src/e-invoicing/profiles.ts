import { SPEC_PINS } from "../core/spec-pins.ts";

/** The EN 16931 specification identifier of Peppol BIS Billing 3.0 (BT-24). */
export const PEPPOL_BIS_CUSTOMIZATION: `urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:${typeof SPEC_PINS.peppolBisBilling}` = `urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:${SPEC_PINS.peppolBisBilling}`;

/** The Peppol business process of a billing document (BT-23). */
export const PEPPOL_BIS_PROFILE = "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0";

/** The NLCIUS (SI-UBL 2.0) specification identifier. */
export const NLCIUS_CUSTOMIZATION: `urn:cen.eu:en16931:2017#compliant#urn:fdc:nen.nl:nlcius:v${typeof SPEC_PINS.nlcius}` = `urn:cen.eu:en16931:2017#compliant#urn:fdc:nen.nl:nlcius:v${SPEC_PINS.nlcius}`;

/** The XRechnung 3.0 (CIUS) specification identifier. */
export const XRECHNUNG_CUSTOMIZATION: `urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_${typeof SPEC_PINS.xrechnung}` = `urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_${SPEC_PINS.xrechnung}`;

/** The identifier of the XRechnung extension, which `xrechnungValidator` reads. */
export const XRECHNUNG_EXTENSION: string = `${XRECHNUNG_CUSTOMIZATION}#conformant#urn:xeinkauf.de:kosit:extension:xrechnung_${SPEC_PINS.xrechnung}`;

/** The specification identifier of Peppol BIS Invoice Response 3. */
export const INVOICE_RESPONSE_CUSTOMIZATION: string = `urn:fdc:peppol.eu:poacc:trns:invoice_response:${SPEC_PINS.peppolInvoiceResponse}`;

/** The process identifier of Peppol BIS Invoice Response 3. */
export const INVOICE_RESPONSE_PROFILE: string = `urn:fdc:peppol.eu:poacc:bis:invoice_response:${SPEC_PINS.peppolInvoiceResponse}`;

/** The specification and process identifiers of Peppol BIS Order only 3 (T01). */
export const PEPPOL_ORDER_CUSTOMIZATION =
  "urn:fdc:peppol.eu:poacc:trns:order:3";

export const PEPPOL_ORDER_ONLY_PROFILE =
  "urn:fdc:peppol.eu:poacc:bis:order_only:3";

/** The process of an order the seller answers, Peppol BIS Ordering 3. */
export const PEPPOL_ORDERING_PROFILE = "urn:fdc:peppol.eu:poacc:bis:ordering:3";

/** The specification identifier of a Peppol order response (T76). */
export const PEPPOL_ORDER_RESPONSE_CUSTOMIZATION =
  "urn:fdc:peppol.eu:poacc:trns:order_response:3";

/** The identifiers of Peppol BIS Despatch Advice 3 (T16). */
export const PEPPOL_DESPATCH_ADVICE_CUSTOMIZATION =
  "urn:fdc:peppol.eu:poacc:trns:despatch_advice:3";

export const PEPPOL_DESPATCH_ADVICE_PROFILE =
  "urn:fdc:peppol.eu:poacc:bis:despatch_advice:3";

/** The identifiers of Peppol BIS Catalogue without response 3 (T19). */
export const PEPPOL_CATALOGUE_CUSTOMIZATION =
  "urn:fdc:peppol.eu:poacc:trns:catalogue:3";

export const PEPPOL_CATALOGUE_PROFILE =
  "urn:fdc:peppol.eu:poacc:bis:catalogue_wo_response:3";

/** The specification identifier of EN 16931 itself, without a national CIUS. */
export const EN16931_CUSTOMIZATION = "urn:cen.eu:en16931:2017";

/**
 * The specification a UBL document follows: Peppol BIS Billing 3.0, the German
 * XRechnung 3.0, or EN 16931 alone for a receiver outside both networks.
 */
export type UblProfile = "peppol-bis-3" | "xrechnung-3.0" | "en-16931";

/** The specification identifier (BT-24) of each profile. */
export const UBL_CUSTOMIZATIONS: Readonly<Record<UblProfile, string>> = {
  "peppol-bis-3": PEPPOL_BIS_CUSTOMIZATION,
  "xrechnung-3.0": XRECHNUNG_CUSTOMIZATION,
  "en-16931": EN16931_CUSTOMIZATION,
};
