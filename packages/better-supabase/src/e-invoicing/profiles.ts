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

/**
 * The specification a UBL document follows: Peppol BIS Billing 3.0, or the
 * German XRechnung 3.0.
 */
export type UblProfile = "peppol-bis-3" | "xrechnung-3.0";

/** The specification identifier (BT-24) of each profile. */
export const UBL_CUSTOMIZATIONS: Readonly<Record<UblProfile, string>> = {
  "peppol-bis-3": PEPPOL_BIS_CUSTOMIZATION,
  "xrechnung-3.0": XRECHNUNG_CUSTOMIZATION,
};
