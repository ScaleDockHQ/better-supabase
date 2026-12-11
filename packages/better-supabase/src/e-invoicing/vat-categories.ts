import type { TaxCodeType } from "../blocks/tax/tax.ts";

/**
 * The UNCL 5305 duty or tax category codes EN 16931 allows for VAT (BT-95,
 * BT-102, BT-118, BT-151), with their names.
 */
export const UNCL5305_VAT_CATEGORIES = {
  S: "Standard rate",
  Z: "Zero rated goods",
  E: "Exempt from tax",
  AE: "VAT Reverse Charge",
  K: "VAT exempt for EEA intra-community supply of goods and services",
  G: "Free export item, tax not charged",
  O: "Services outside scope of tax",
  L: "Canary Islands general indirect tax",
  M: "Tax for production, services and importation in Ceuta and Melilla",
} as const;

/** A UNCL 5305 VAT category code that EN 16931 allows. */
export type TaxCategoryCode = keyof typeof UNCL5305_VAT_CATEGORIES;

/** Whether `value` is a code of `UNCL5305_VAT_CATEGORIES`. */
export function isTaxCategoryCode(value: string): value is TaxCategoryCode {
  return Object.hasOwn(UNCL5305_VAT_CATEGORIES, value);
}

/**
 * VAT exemption reason codes of the CEF VATEX code list (BT-121), with the
 * reason text an invoice states (BT-120) and the category each one goes with.
 * The article codes of Directive 2006/112/EC are listed by article; the list
 * also has a code per point of each article.
 */
export const VATEX_CODES = {
  "VATEX-EU-79-C": {
    category: "E",
    reason:
      "Exempt based on article 79, point c of Council Directive 2006/112/EC",
  },
  "VATEX-EU-132": {
    category: "E",
    reason: "Exempt based on article 132 of Council Directive 2006/112/EC",
  },
  "VATEX-EU-143": {
    category: "E",
    reason: "Exempt based on article 143 of Council Directive 2006/112/EC",
  },
  "VATEX-EU-148": {
    category: "E",
    reason: "Exempt based on article 148 of Council Directive 2006/112/EC",
  },
  "VATEX-EU-151": {
    category: "E",
    reason: "Exempt based on article 151 of Council Directive 2006/112/EC",
  },
  "VATEX-EU-309": {
    category: "E",
    reason: "Exempt based on article 309 of Council Directive 2006/112/EC",
  },
  "VATEX-EU-D": { category: "E", reason: "Margin scheme - Travel agents" },
  "VATEX-EU-F": { category: "E", reason: "Margin scheme - Second-hand goods" },
  "VATEX-EU-I": { category: "E", reason: "Margin scheme - Works of art" },
  "VATEX-EU-J": {
    category: "E",
    reason: "Margin scheme - Collector's items and antiques",
  },
  "VATEX-EU-AE": { category: "AE", reason: "Reverse charge" },
  "VATEX-EU-IC": { category: "K", reason: "Intra-Community supply" },
  "VATEX-EU-G": { category: "G", reason: "Export outside the EU" },
  "VATEX-EU-O": { category: "O", reason: "Not subject to VAT" },
  "VATEX-FR-FRANCHISE": {
    category: "E",
    reason: "France domestic VAT franchise in base",
  },
  "VATEX-FR-CNWVAT": {
    category: "E",
    reason:
      "France domestic Credit Notes without VAT, due to supplier forfeit of VAT for discount",
  },
} as const;

/** A code of `VATEX_CODES`. */
export type VatexCode = keyof typeof VATEX_CODES;

/** Why a category charges no VAT: a VATEX code, the reason text or both. */
export interface VatExemption {
  readonly code?: string;
  readonly reason: string;
}

/** The VAT category of a tax code, with the exemption reason it needs. */
export interface VatCategory {
  readonly code: TaxCategoryCode;
  /** Set for the categories EN 16931 needs a reason for (BR-E-10 and on). */
  readonly exemption?: VatExemption;
}

const exemption = (code: VatexCode): VatExemption => ({
  code,
  reason: VATEX_CODES[code].reason,
});

/**
 * The UNCL 5305 VAT category of a tax block tax code type: `sales` and
 * `purchase` are `S`, `zero` is `Z`, `exempt` is `E`, `reverse_charge` is `AE`,
 * `intra_eu_goods` and `intra_eu_services` are `K`, `export` is `G`, and
 * `margin` is `E` with the second-hand goods margin scheme reason
 * (`VATEX-EU-F`). An `exempt` code carries a reason text only: set the
 * article's VATEX code with `toUbl`'s `exemptions`.
 */
export function vatCategoryOf(type: TaxCodeType): VatCategory {
  switch (type) {
    case "sales":
    case "purchase": {
      return { code: "S" };
    }

    case "zero": {
      return { code: "Z" };
    }

    case "exempt": {
      return { code: "E", exemption: { reason: "Exempt from VAT" } };
    }

    case "reverse_charge": {
      return { code: "AE", exemption: exemption("VATEX-EU-AE") };
    }

    case "intra_eu_goods":
    case "intra_eu_services": {
      return { code: "K", exemption: exemption("VATEX-EU-IC") };
    }

    case "export": {
      return { code: "G", exemption: exemption("VATEX-EU-G") };
    }

    case "margin": {
      return { code: "E", exemption: exemption("VATEX-EU-F") };
    }

    default: {
      const unknown: never = type;

      return unknown;
    }
  }
}
