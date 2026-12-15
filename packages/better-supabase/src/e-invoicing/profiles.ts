import { SPEC_PINS } from "../core/spec-pins.ts";

/** The EN 16931 specification identifier of Peppol BIS Billing 3.0 (BT-24). */
export const PEPPOL_BIS_CUSTOMIZATION: `urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:${typeof SPEC_PINS.peppolBisBilling}` = `urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:${SPEC_PINS.peppolBisBilling}`;

/** The Peppol business process of a billing document (BT-23). */
export const PEPPOL_BIS_PROFILE = "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0";

/** The NLCIUS (SI-UBL 2.0) specification identifier. */
export const NLCIUS_CUSTOMIZATION: `urn:cen.eu:en16931:2017#compliant#urn:fdc:nen.nl:nlcius:v${typeof SPEC_PINS.nlcius}` = `urn:cen.eu:en16931:2017#compliant#urn:fdc:nen.nl:nlcius:v${SPEC_PINS.nlcius}`;
