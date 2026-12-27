import type { Invoice, Line } from "../blocks/invoices/invoices.ts";
import type { TaxCodeType } from "../blocks/tax/tax.ts";
import type { Money } from "../commerce/money.ts";
import type { Child } from "../core/xml.ts";
import type { EInvoiceDocument } from "./channel.ts";
import type { EInvoiceAddress, EInvoiceParty } from "./party.ts";
import type { UblProfile } from "./profiles.ts";
import type { UblRounding } from "./ubl-rounding.ts";
import type {
  TaxCategoryCode,
  VatCategory,
  VatExemption,
} from "./vat-categories.ts";

import { minorUnits, money, toDecimal } from "../commerce/money.ts";
import { unitCodeOf } from "../commerce/units.ts";
import { toBase64 } from "../core/base64.ts";
import { roundDiv } from "../core/round-div.ts";
import { temporal } from "../core/temporal-required.ts";
import { el } from "../core/xml.ts";
import { PEPPOL_BIS_PROFILE, UBL_CUSTOMIZATIONS } from "./profiles.ts";
import { decimalOf, percentText, quantityText } from "./ubl-numbers.ts";
import {
  EXACT,
  exactAllowances,
  groupKey,
  priceOf,
  roundPerGroup,
  taxOn,
} from "./ubl-rounding.ts";
import { isTaxCategoryCode, vatCategoryOf } from "./vat-categories.ts";
import { requireXrechnungTerms } from "./xrechnung-terms.ts";

export type { TaxCategoryCode } from "./vat-categories.ts";

const NAMESPACE = {
  Invoice: "urn:oasis:names:specification:ubl:schema:xsd:Invoice-2",
  CreditNote: "urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2",
  cac: "urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2",
  cbc: "urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2",
} as const;

/** The categories that charge a rate; the others count 0%. */
const RATED: ReadonlySet<TaxCategoryCode> = new Set(["S", "L", "M"]);

/** The categories EN 16931 requires an exemption reason for (BR-E-10 and on). */
const EXEMPTIONS: Readonly<Partial<Record<TaxCategoryCode, VatExemption>>> = {
  E: { reason: "Exempt from VAT" },
  AE: { code: "VATEX-EU-AE", reason: "Reverse charge" },
  K: { code: "VATEX-EU-IC", reason: "Intra-Community supply" },
  G: { code: "VATEX-EU-G", reason: "Export outside the EU" },
  O: { code: "VATEX-EU-O", reason: "Not subject to VAT" },
};

/** The invoice fields `toUbl` reads; an `Invoice` from the invoices block fits. */
export type UblSource = Pick<
  Invoice,
  | "kind"
  | "identifier"
  | "issuedOn"
  | "dueOn"
  | "currency"
  | "lines"
  | "totals"
  | "termsDays"
  | "pricesIncludeTax"
> &
  Partial<
    Pick<
      Invoice,
      | "note"
      | "charges"
      | "chargedTotal"
      | "buyerReference"
      | "orderReference"
      | "suppliedOn"
    >
  >;

/** A tax code and its type, as the tax block's `TaxCode` carries them. */
export interface UblTaxCode {
  readonly code: string;
  readonly type: TaxCodeType;
}

/** The MIME types Peppol BIS Billing 3.0 accepts for an attachment. */
export type UblAttachmentMimeCode =
  | "application/pdf"
  | "image/png"
  | "image/jpeg"
  | "text/csv"
  | "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
  | "application/vnd.oasis.opendocument.spreadsheet";

/**
 * A supporting document (BG-24), such as the invoice as a PDF: embedded with
 * its bytes, or as a link.
 */
export type UblAttachment = {
  /** The document's own reference (BT-122). */
  readonly id: string;
  /** What it is, such as `Invoice as PDF` (BT-123). */
  readonly description?: string;
} & (
  | {
      readonly content: Uint8Array;
      readonly mimeCode: UblAttachmentMimeCode;
      readonly filename: string;
    }
  | { readonly uri: string }
);

/** Who receives the payment when it is not the seller (BG-10). */
export interface UblPayee {
  /** The payee's name (BT-59). */
  readonly name: string;
  /** The payee's identifier (BT-60), with its ISO 6523 scheme. */
  readonly id?: { readonly id: string; readonly scheme?: string };
  /** The payee's legal registration (BT-61). */
  readonly legalId?: { readonly id: string; readonly scheme?: string };
}

export interface UblOptions {
  /**
   * The specification the document follows and names. Defaults to
   * `peppol-bis-3`. `xrechnung-3.0` is for a German buyer: it also needs a
   * buyer reference (the Leitweg-ID of a public buyer), payment instructions, a
   * seller contact with name, phone and email, and the city and postal code of
   * both parties. `en-16931` writes the European core alone, without the Peppol
   * process and without the reference Peppol asks for.
   */
  readonly profile?: UblProfile;
  readonly seller: EInvoiceParty;
  readonly buyer: EInvoiceParty;
  /**
   * The buyer's reference (BT-10); defaults to the invoice's `buyerReference`.
   * Peppol needs it or an order reference (PEPPOL-EN16931-R003).
   */
  readonly buyerReference?: string;
  /**
   * The buyer's purchase order number (BT-13); defaults to the invoice's
   * `orderReference`.
   */
  readonly orderReference?: string;
  /** For a credit note: the identifier of the invoice it credits (BT-25). */
  readonly billingReference?: string;
  /** How the buyer pays (BG-16). `58` (SEPA credit transfer) with an IBAN. */
  readonly payment?: {
    readonly code?: string;
    readonly iban?: string;
    readonly bic?: string;
    readonly accountName?: string;
    /** The remittance reference (BT-83); defaults to the invoice identifier. */
    readonly paymentId?: string;
  };
  /** Payment terms text (BT-20); defaults to the invoice's terms in days. */
  readonly paymentTerms?: string;
  /**
   * The UN/ECE Recommendation 20 unit of a line without its own `unit`. Default
   * `C62` (one).
   */
  readonly unitCode?: string;
  /**
   * The tax codes the lines name, such as the tax block's `TaxCode` rows: a
   * line's VAT category follows from its code's type (`vatCategoryOf`).
   */
  readonly taxCodes?: readonly UblTaxCode[];
  /**
   * The VAT category of a line, before `taxCodes`. Return `undefined` to fall
   * through to them.
   */
  readonly taxCategory?: (line: Line) => TaxCategoryCode | undefined;
  /** Exemption reasons per category, over the ones the tax codes give. */
  readonly exemptions?: Partial<Record<TaxCategoryCode, VatExemption>>;
  /**
   * Where and when the goods or services were supplied (BG-13). The date
   * (BT-72) defaults to the invoice's `suppliedOn`; an intra-community supply
   * needs it or a `period`, and the country of `location` (BT-80).
   */
  readonly delivery?: {
    readonly date?: Temporal.PlainDate;
    readonly location?: EInvoiceAddress;
    /** The name of the party delivered to (BT-70). */
    readonly name?: string;
  };
  /** The period the invoice bills (BG-14). */
  readonly period?: {
    readonly start?: Temporal.PlainDate;
    readonly end?: Temporal.PlainDate;
  };
  /** Who receives the payment when it is not the seller (BG-10). */
  readonly payee?: UblPayee;
  /** Supporting documents (BG-24), such as the invoice as a PDF. */
  readonly attachments?: readonly UblAttachment[];
  /**
   * The reason the line and document discounts state (BT-139, BT-140, BT-97,
   * BT-98): a UNCL 5189 code with its text. Default `95`, `Discount`.
   */
  readonly discountReason?: UblReason;
  /**
   * Lines to state as document level charges (BG-21) instead of invoice lines,
   * such as freight or packaging the invoice bills as a line: return the
   * charge's UNCL 7161 reason, such as `{ code: "FC" }` for freight, or
   * `undefined` to keep the line. The charge keeps the line's VAT category and
   * rate, and the reason text defaults to the line's description.
   */
  readonly documentCharge?: (line: Line) => UblReason | undefined;
  /**
   * How the app rounded the invoice's totals. Leave it out for the invoices
   * block, and for an app that rounds each line's amount before it sums them.
   */
  readonly rounding?: UblRounding;
}

/**
 * The reason of an allowance or charge: a code of UNCL 5189 (allowances, such
 * as `95` for a discount) or UNCL 7161 (charges, such as `FC` for freight),
 * with its text.
 */
export interface UblReason {
  readonly code: string;
  readonly reason?: string;
}

interface Counted {
  readonly line: Line;
  readonly category: TaxCategoryCode;
  readonly exemption: VatExemption | undefined;
  readonly unitCode: string;
  /**
   * The line's list amount, quantity times unit amount, and its discount, as
   * the invoices block counts them: gross when the prices include VAT.
   */
  readonly list: bigint;
  readonly discount: bigint;
  /** `list` less `discount`: what the block groups and spreads discounts over. */
  readonly base: bigint;
  /** The amount `base` rounds, times `EXACT`. */
  readonly exact: bigint;
  /** Set when `base` carries cents of its group's rounding. */
  readonly moved: boolean;
  /** The line net amount (BT-131): `base`, less its VAT when prices include it. */
  readonly net: bigint;
  /** The line's tax rounded on its own, for an invoice whose stored tax sums it. */
  readonly tax: bigint;
  /** Set when the line is stated as a document level charge (BG-21). */
  readonly charge: UblReason | undefined;
}

/** Lines of one tax code, category and rate, as the invoices block groups them. */
interface Share {
  readonly code: string | undefined;
  readonly category: TaxCategoryCode;
  readonly exemption: VatExemption | undefined;
  readonly rateBps: number;
  readonly base: bigint;
  readonly net: bigint;
  readonly tax: bigint;
}

interface Group {
  readonly category: TaxCategoryCode;
  readonly exemption: VatExemption | undefined;
  readonly rateBps: number;
  /** The net amounts of the group's lines and document charges. */
  readonly net: bigint;
  /** The group's share of the document discount, net of VAT (BT-92). */
  readonly allowance: bigint;
  readonly tax: bigint;
}

/** The tax codes by code; a code given twice with two types is refused. */
function taxCodeTypes(
  codes: readonly UblTaxCode[],
): ReadonlyMap<string, TaxCodeType> {
  const types = new Map<string, TaxCodeType>();

  for (const { code, type } of codes) {
    const known = types.get(code);

    if (known !== undefined && known !== type) {
      throw new TypeError(
        `toUbl: tax code ${code} is given as both ${known} and ${type}`,
      );
    }

    types.set(code, type);
  }

  return types;
}

/**
 * The VAT category of a line: `taxCategory`, then the type of its tax code in
 * `taxCodes`, then a tax code that is itself a UNCL 5305 code, then `S` for a
 * line without a tax code and a rate above 0. Anything else is refused, since a
 * 0% line can be zero rated, exempt, reverse charged or exported, and a wrong
 * guess states the wrong VAT treatment.
 */
function categoryOf(
  line: Line,
  options: UblOptions,
  types: ReadonlyMap<string, TaxCodeType>,
): VatCategory {
  const given = options.taxCategory?.(line);

  if (given !== undefined) {
    return { code: given };
  }

  const code = line.taxCode;
  const type = code === undefined ? undefined : types.get(code);

  if (type !== undefined) {
    return vatCategoryOf(type);
  }

  const upper = code?.toUpperCase();

  if (upper !== undefined && isTaxCategoryCode(upper)) {
    return { code: upper };
  }

  if (code === undefined && line.taxRateBps > 0) {
    return { code: "S" };
  }

  throw new TypeError(
    code === undefined
      ? `toUbl: line "${line.description}" has no tax code and a 0 rate, so its VAT category (Z, E, AE, K, G or O) is unknown; give it a tax code and pass taxCodes, or pass taxCategory`
      : `toUbl: line "${line.description}" has tax code ${code}, which taxCodes doesn't list and which is no UNCL 5305 category; pass the tax codes or taxCategory`,
  );
}

/** A line's Recommendation 20 unit code, refusing a unit it can't read. */
function unitOf(line: Line, options: UblOptions): string {
  const unit = line.unit ?? options.unitCode ?? "C62";
  const code = unitCodeOf(unit);

  if (code === undefined) {
    throw new TypeError(
      `toUbl: line "${line.description}" has the unit "${unit}", which is no UN/ECE Recommendation 20 code (such as C62, HUR, DAY or KGM)`,
    );
  }

  return code;
}

function countLine(
  line: Line,
  options: UblOptions,
  types: ReadonlyMap<string, TaxCodeType>,
  inclusive: boolean,
): Counted {
  const { digits, scale } = decimalOf(line.quantity);
  const list = roundDiv(digits * line.unitAmount.amount, scale);
  const discount = roundDiv(list * BigInt(line.discountBps), 10_000n);
  const { code: category, exemption } = categoryOf(line, options, types);

  // BR-S-05, BR-Z-05, BR-E-05, BR-AE-05, BR-IC-05, BR-G-05 and BR-O-05.
  if (
    category === "S"
      ? line.taxRateBps <= 0
      : !RATED.has(category) && line.taxRateBps !== 0
  ) {
    throw new TypeError(
      category === "S"
        ? `toUbl: VAT category S needs a rate above 0, and line "${line.description}" has 0`
        : `toUbl: VAT category ${category} needs a 0 rate, and line "${line.description}" has ${line.taxRateBps} basis points`,
    );
  }

  const base = list - discount;
  const tax = taxOn(base, line.taxRateBps, inclusive);
  const charge = options.documentCharge?.(line);

  if (charge !== undefined && base < 0n) {
    throw new TypeError(
      `toUbl: line "${line.description}" is a document charge and has a negative amount; state it as a line`,
    );
  }

  return {
    line,
    category,
    exemption,
    unitCode: unitOf(line, options),
    list,
    discount,
    base,
    exact:
      (digits *
        line.unitAmount.amount *
        BigInt(10_000 - line.discountBps) *
        EXACT) /
      (scale * 10_000n),
    moved: false,
    net: inclusive ? base - tax : base,
    tax,
    charge,
  };
}

/**
 * One exemption reason for a VAT group: a breakdown states one (BT-120,
 * BT-121), so lines of one category and rate with two reasons are refused.
 */
function sameExemption(
  category: TaxCategoryCode,
  a: VatExemption | undefined,
  b: VatExemption | undefined,
): VatExemption | undefined {
  if (a === undefined || b === undefined) {
    return a ?? b;
  }

  if (a.code !== b.code || a.reason !== b.reason) {
    throw new TypeError(
      `toUbl: lines of VAT category ${category} give two exemption reasons (${a.code ?? a.reason} and ${b.code ?? b.reason}), and one breakdown states one; put them on separate invoices or set exemptions.${category}`,
    );
  }

  return a;
}

/** The lines summed per tax code, category and rate, in the block's order. */
function sharesOf(lines: readonly Counted[]): Share[] {
  const shares = new Map<string, Share>();

  for (const counted of lines) {
    const code = counted.line.taxCode;
    const key = `${counted.line.taxRateBps}:${code ?? ""}:${code === undefined}:${counted.category}`;
    const found = shares.get(key);

    shares.set(key, {
      code,
      category: counted.category,
      exemption: sameExemption(
        counted.category,
        found?.exemption,
        counted.exemption,
      ),
      rateBps: counted.line.taxRateBps,
      base: (found?.base ?? 0n) + counted.base,
      net: (found?.net ?? 0n) + counted.net,
      tax: (found?.tax ?? 0n) + counted.tax,
    });
  }

  const order = (a: Share, b: Share): number => {
    if (a.rateBps !== b.rateBps) {
      return a.rateBps - b.rateBps;
    }

    if (a.code !== b.code) {
      if (a.code === undefined || b.code === undefined) {
        return a.code === undefined ? -1 : 1;
      }

      return a.code < b.code ? -1 : 1;
    }

    if (a.category === b.category) {
      return 0;
    }

    return a.category < b.category ? -1 : 1;
  };

  return [...shares.values()].toSorted(order);
}

/**
 * The VAT groups, with the discount on the whole invoice spread over them as
 * the invoices block spreads it: in proportion to their amount, each share
 * rounded on the running sum so the shares add up to the discount, and each
 * group's tax less the tax on its share. With prices that include VAT the
 * amounts and the discount are gross, and a group's allowance is its share less
 * the VAT in it. `allowances` gives the shares per group instead.
 */
function groupsOf(
  lines: readonly Counted[],
  discount: bigint,
  inclusive: boolean,
  allowances?: ReadonlyMap<string, bigint>,
): Group[] {
  const total = lines.reduce((sum, line) => sum + line.base, 0n);

  const groups = new Map<string, Group>();
  const seen = new Set<string>();
  let before = 0n;

  // The groups keep the order in which the lines first name them.
  for (const { category, line } of lines) {
    const key = groupKey(category, line.taxRateBps);

    if (!groups.has(key)) {
      groups.set(key, {
        category,
        exemption: undefined,
        rateBps: line.taxRateBps,
        net: 0n,
        allowance: 0n,
        tax: 0n,
      });
    }
  }

  for (const share of sharesOf(lines)) {
    const key = groupKey(share.category, share.rateBps);
    const found = groups.get(key);
    let allowance = 0n;

    if (allowances !== undefined) {
      // Lines of one group with two tax codes give two shares.
      allowance = seen.has(key) ? 0n : (allowances.get(key) ?? 0n);
      seen.add(key);
    } else if (total > 0n && discount > 0n) {
      const through = before + share.base;
      allowance =
        roundDiv(discount * through, total) -
        roundDiv(discount * before, total);
      before = through;
    }

    const allowanceTax = taxOn(allowance, share.rateBps, inclusive);

    groups.set(key, {
      category: share.category,
      exemption: sameExemption(
        share.category,
        found?.exemption,
        share.exemption,
      ),
      rateBps: share.rateBps,
      net: (found?.net ?? 0n) + share.net,
      allowance:
        (found?.allowance ?? 0n) +
        (inclusive ? allowance - allowanceTax : allowance),
      tax: (found?.tax ?? 0n) + share.tax - allowanceTax,
    });
  }

  return [...groups.values()];
}

/** An address's elements, for `cac:PostalAddress` and `cac:Address`. */
export const addressOf = (a: EInvoiceAddress): Child[] => [
  el("cbc:StreetName", a.street),
  el("cbc:AdditionalStreetName", a.additionalStreet),
  el("cbc:CityName", a.city),
  el("cbc:PostalZone", a.postalCode),
  el("cbc:CountrySubentity", a.region),
  el("cac:Country", [el("cbc:IdentificationCode", a.country)]),
];

/**
 * The party element. `vat: false` leaves out its VAT id, which a document not
 * subject to VAT (O) must not state (BR-O-02).
 */
function party(value: EInvoiceParty, vat: boolean): string {
  return el("cac:Party", [
    el("cbc:EndpointID", value.endpoint.id, {
      schemeID: value.endpoint.scheme,
    }),
    el("cac:PartyName", [el("cbc:Name", value.name)]),
    el("cac:PostalAddress", addressOf(value.address)),
    value.vatId === undefined || !vat
      ? undefined
      : el("cac:PartyTaxScheme", [
          el("cbc:CompanyID", value.vatId),
          el("cac:TaxScheme", [el("cbc:ID", "VAT")]),
        ]),
    el("cac:PartyLegalEntity", [
      el("cbc:RegistrationName", value.legalName ?? value.name),
      el("cbc:CompanyID", value.legalId?.id, {
        schemeID: value.legalId?.scheme,
      }),
    ]),
    value.contact === undefined
      ? undefined
      : el("cac:Contact", [
          el("cbc:Name", value.contact.name),
          el("cbc:Telephone", value.contact.phone),
          el("cbc:ElectronicMail", value.contact.email),
        ]),
  ]);
}

function payeeParty(payee: UblPayee | undefined): Child {
  return payee === undefined
    ? undefined
    : el("cac:PayeeParty", [
        payee.id === undefined
          ? undefined
          : el("cac:PartyIdentification", [
              el("cbc:ID", payee.id.id, { schemeID: payee.id.scheme }),
            ]),
        el("cac:PartyName", [el("cbc:Name", payee.name)]),
        payee.legalId === undefined
          ? undefined
          : el("cac:PartyLegalEntity", [
              el("cbc:CompanyID", payee.legalId.id, {
                schemeID: payee.legalId.scheme,
              }),
            ]),
      ]);
}

function attachment(value: UblAttachment): string {
  return el("cac:AdditionalDocumentReference", [
    el("cbc:ID", value.id),
    el("cbc:DocumentDescription", value.description),
    el("cac:Attachment", [
      "content" in value
        ? el("cbc:EmbeddedDocumentBinaryObject", toBase64(value.content), {
            mimeCode: value.mimeCode,
            filename: value.filename,
          })
        : el("cac:ExternalReference", [el("cbc:URI", value.uri)]),
    ]),
  ]);
}

/** The UNCL 5189 reason a discount states unless `discountReason` is set. */
const DISCOUNT: UblReason = { code: "95", reason: "Discount" };

/** A VAT group with its taxable amount (BT-116). */
interface Taxed extends Group {
  readonly taxable: bigint;
}

/**
 * Moves each group's rounding residual onto one of its lines: the line or
 * document charge with the largest net amount, the first of equals. Only a
 * gross invoice whose tax was rounded once per group has one, since its taxable
 * amounts are the gross amounts less that tax, and the line net amounts must
 * add up to them (BR-CO-10, BR-S-08 and the other -08 rules).
 */
function allocate(
  lines: readonly Counted[],
  residuals: ReadonlyMap<string, bigint>,
): Counted[] {
  const chosen = new Map<string, number>();

  for (const [index, item] of lines.entries()) {
    const key = groupKey(item.category, item.line.taxRateBps);
    const best = chosen.get(key);
    const size = item.net < 0n ? -item.net : item.net;
    const known = best === undefined ? undefined : lines[best];

    if (
      known === undefined ||
      size > (known.net < 0n ? -known.net : known.net)
    ) {
      chosen.set(key, index);
    }
  }

  return lines.map((item, index) => {
    const key = groupKey(item.category, item.line.taxRateBps);
    const residual = residuals.get(key) ?? 0n;

    return residual !== 0n && chosen.get(key) === index
      ? { ...item, net: item.net + residual }
      : item;
  });
}

/** The parts of a document that are not the invoice's own. */
interface DocumentKind {
  /** `380` for an invoice, `383` for a debit note; a credit note is `381`. */
  readonly typeCode: "380" | "383";
  /** The preceding invoice (BG-3): its number (BT-25) and issue date (BT-26). */
  readonly reference?: {
    readonly id: string;
    readonly issuedOn?: Temporal.PlainDate;
  };
}

/**
 * Writes an issued invoice or credit note as a UBL 2.1 document that follows EN
 * 16931 and Peppol BIS Billing 3.0, or XRechnung 3.0 with `options.profile`.
 * Validate it with the official Schematron before you send it; better-supabase
 * checks only a subset of the rules.
 *
 * Totals follow from the lines the way the invoices block counts them: the tax
 * rounds once per category and rate on its taxable amount (BR-CO-17), so the
 * document states the invoice's own subtotal and tax to the cent. An invoice
 * whose stored tax is the sum of each line's rounded tax instead, as one
 * counted before the block rounded per rate, is stated that way, which EN 16931
 * allows within one unit of the rate times the taxable amount. A total that
 * differs from them by a few cents goes into the rounding amount (BT-114).
 *
 * When the prices include VAT, each line's net amount (BT-131) is its gross
 * amount less its VAT, and its net price is that amount over its quantity, with
 * a base quantity when it doesn't divide (BT-149). The document discount is
 * spread gross, as the block spreads it, and stated net of its VAT. The total
 * with VAT (BT-112) is then the invoice's gross total to the cent; when the
 * stored tax was rounded once per group, the cent the per-line conversion
 * leaves goes onto the group's largest line (ADR 1436).
 *
 * An app that sums unrounded line amounts and rounds once per VAT category and
 * rate passes `rounding: { per: "vat-group" }`; the cents its rounded lines
 * miss then go onto the group's largest line too (ADR 1467).
 *
 * It throws when the stored totals don't follow from the lines, when the
 * invoice has charges added after issue, such as reminder fees (write those
 * with `toUblDebitNote`), when the currency has more than two decimals, when it
 * has neither a buyer reference nor an order reference, when it mixes lines not
 * subject to VAT (O) with another category (BR-O-11), when a category's stated
 * tax is one currency unit or more from its taxable amount times its rate
 * (BR-CO-17), when every line is a document charge (BR-16), and when a line's
 * VAT category or unit is unknown. A document not subject to VAT states no
 * seller or buyer VAT id (BR-O-02). With `profile: "xrechnung-3.0"` it also
 * throws, naming every `BR-DE` rule, when a term XRechnung requires is
 * missing.
 */
export function toUbl(
  invoice: UblSource,
  options: UblOptions,
): EInvoiceDocument {
  const charged =
    (invoice.chargedTotal !== undefined &&
      invoice.chargedTotal.amount !== 0n) ||
    (invoice.charges ?? []).some((charge) => charge.amount.amount !== 0n);

  if (charged) {
    throw new TypeError(
      "toUbl: this invoice has charges added after issue, which its document can't state; write them as a debit note with toUblDebitNote, or leave out charges and chargedTotal to write the invoice as issued",
    );
  }

  return render(invoice, options, {
    typeCode: "380",
    ...(options.billingReference === undefined
      ? {}
      : { reference: { id: options.billingReference } }),
  });
}

/** A charge a debit note bills, such as a collection fee. */
export interface UblDebitCharge {
  /** What it is, the line's item name (BT-153). */
  readonly description: string;
  /** The amount without VAT, in the invoice's currency. */
  readonly amount: Money;
  /**
   * The VAT category (BT-151). Default `O`, not subject to VAT, as for the
   * Dutch WIK collection costs, which compensate damage and are no supply.
   */
  readonly category?: TaxCategoryCode;
  /** The VAT rate in basis points; 0 unless the category is rated. */
  readonly taxRateBps?: number;
  /** The UN/ECE Recommendation 20 unit; default `C62` (one). */
  readonly unit?: string;
}

/** What `toUblDebitNote` writes besides the parties. */
export interface UblDebitNoteOptions extends Omit<
  UblOptions,
  | "billingReference"
  | "taxCategory"
  | "taxCodes"
  | "documentCharge"
  | "rounding"
> {
  /** The debit note's own number (BT-1), from the seller's sequence. */
  readonly identifier: string;
  /** Its issue date (BT-2). */
  readonly issuedOn: Temporal.PlainDate;
  /** When it is due (BT-9); without it the invoice's terms in days apply. */
  readonly dueOn?: Temporal.PlainDate;
  /** A note (BT-22), such as the legal basis of the charge. */
  readonly note?: string;
  /**
   * The charges to bill. Defaults to the invoice's `charges`, each not subject
   * to VAT (`O`).
   */
  readonly charges?: readonly UblDebitCharge[];
  /**
   * The invoice type code (BT-3): `383`, a debit note, by default, or `380` for
   * a receiver that books only commercial invoices.
   */
  readonly typeCode?: "380" | "383";
}

/**
 * Writes charges added to an issued invoice after issue, such as Dutch WIK
 * collection costs or a reminder fee, as a debit note of their own: a UBL
 * Invoice with type code `383` whose preceding invoice reference (BG-3) names
 * the invoice and its issue date. The original stays as it was issued, and
 * `toUbl` keeps refusing it while it carries the charges. Each charge is a
 * line, its amount without VAT and the VAT on top. It throws when the invoice
 * isn't issued, when there is no charge, when a charge isn't positive or is in
 * another currency, and for anything `toUbl` refuses.
 */
export function toUblDebitNote(
  invoice: UblSource,
  options: UblDebitNoteOptions,
): EInvoiceDocument {
  const original = invoice.identifier;
  const originalIssuedOn = invoice.issuedOn;

  if (original === undefined || originalIssuedOn === undefined) {
    throw new TypeError(
      "toUblDebitNote: issue the invoice first; a debit note refers to its number",
    );
  }

  const currency = invoice.currency;

  const charges: readonly UblDebitCharge[] =
    options.charges ??
    (invoice.charges ?? []).map((charge) => ({
      description: charge.description ?? "Charge",
      amount: charge.amount,
    }));

  if (charges.length === 0) {
    throw new TypeError(
      "toUblDebitNote: there is no charge to bill; pass charges or an invoice with charges",
    );
  }

  const lines: Line[] = charges.map((charge) => {
    if (charge.amount.currency !== currency) {
      throw new TypeError(
        `toUblDebitNote: the charge "${charge.description}" is in ${charge.amount.currency}, and the invoice in ${currency}`,
      );
    }

    if (charge.amount.amount <= 0n) {
      throw new TypeError(
        `toUblDebitNote: the charge "${charge.description}" is not positive; credit an amount with a credit note instead`,
      );
    }

    return {
      description: charge.description,
      quantity: 1,
      unitAmount: charge.amount,
      discountBps: 0,
      taxRateBps: charge.taxRateBps ?? 0,
      taxCode: charge.category ?? "O",
      ...(charge.unit === undefined ? {} : { unit: charge.unit }),
    };
  });

  const subtotal = lines.reduce(
    (sum, line) => sum + line.unitAmount.amount,
    0n,
  );

  const tax = lines.reduce(
    (sum, line) => sum + taxOn(line.unitAmount.amount, line.taxRateBps, false),
    0n,
  );

  const {
    identifier,
    issuedOn,
    dueOn,
    note,
    charges: _charges,
    typeCode,
    ...rest
  } = options;

  return render(
    {
      kind: "invoice",
      identifier,
      issuedOn,
      ...(dueOn === undefined ? {} : { dueOn }),
      currency,
      lines,
      termsDays: dueOn === undefined ? invoice.termsDays : 0,
      pricesIncludeTax: false,
      totals: {
        listTotal: money(subtotal, currency),
        discountTotal: money(0n, currency),
        subtotal: money(subtotal, currency),
        taxTotal: money(tax, currency),
        total: money(subtotal + tax, currency),
      },
      ...(note === undefined ? {} : { note }),
      ...(invoice.buyerReference === undefined
        ? {}
        : { buyerReference: invoice.buyerReference }),
      ...(invoice.orderReference === undefined
        ? {}
        : { orderReference: invoice.orderReference }),
    },
    rest,
    {
      typeCode: typeCode ?? "383",
      reference: { id: original, issuedOn: originalIssuedOn },
    },
  );
}

function render(
  invoice: UblSource,
  options: UblOptions,
  kind: DocumentKind,
): EInvoiceDocument {
  const id = invoice.identifier;
  const issuedOn = invoice.issuedOn;

  if (id === undefined || issuedOn === undefined) {
    throw new TypeError(
      "toUbl: issue the invoice first; a draft has no number",
    );
  }

  const currency = invoice.currency;
  const minor = minorUnits(currency);

  if (minor > 2) {
    throw new TypeError(
      `toUbl: Peppol states amounts with at most two decimals, and ${currency} has ${minor}`,
    );
  }

  const buyerReference = options.buyerReference ?? invoice.buyerReference;
  const orderReference = options.orderReference ?? invoice.orderReference;

  if (
    options.profile !== "en-16931" &&
    buyerReference === undefined &&
    orderReference === undefined
  ) {
    throw new TypeError(
      "toUbl: Peppol needs a buyer reference (BT-10) or an order reference (BT-13), PEPPOL-EN16931-R003; set the invoice's buyerReference or orderReference",
    );
  }

  const profile = options.profile ?? "peppol-bis-3";
  const payment = options.payment;
  const paymentCode = payment?.code ?? (payment?.iban ? "58" : undefined);

  if (profile === "xrechnung-3.0") {
    requireXrechnungTerms(options, buyerReference, paymentCode);
  }

  const period = options.period;

  if (
    period?.start !== undefined &&
    period.end !== undefined &&
    temporal().PlainDate.compare(period.end, period.start) < 0
  ) {
    throw new TypeError(
      "toUbl: the invoice period ends before it starts (BR-29)",
    );
  }

  const inclusive = invoice.pricesIncludeTax;
  const credit = invoice.kind === "credit_note";
  const root = credit ? "CreditNote" : "Invoice";
  const amount = (value: bigint): string => toDecimal(money(value, currency));

  const amountEl = (name: string, value: bigint): string =>
    el(name, amount(value), { currencyID: currency });

  const types = taxCodeTypes(options.taxCodes ?? []);

  const own = invoice.lines.map((line) =>
    countLine(line, options, types, inclusive),
  );

  const rounding = options.rounding;
  const counted = rounding === undefined ? own : roundPerGroup(own, inclusive);

  if (counted.every((item) => item.charge !== undefined)) {
    throw new TypeError(
      "toUbl: a document needs at least one line (BR-16), and documentCharge makes every line a charge",
    );
  }

  const lineDiscounts = counted.reduce((sum, line) => sum + line.discount, 0n);
  const documentDiscount = invoice.totals.discountTotal.amount - lineDiscounts;

  const groups = groupsOf(
    counted,
    documentDiscount,
    inclusive,
    rounding?.documentDiscount === undefined
      ? undefined
      : exactAllowances(counted, rounding.documentDiscount, currency),
  );

  const notSubject = groups.some((group) => group.category === "O");

  if (notSubject && groups.some((group) => group.category !== "O")) {
    throw new TypeError(
      "toUbl: a document with lines not subject to VAT (O) can have no other VAT category, BR-O-11; bill the O lines on an invoice of their own",
    );
  }

  const perLine: Taxed[] = groups.map((group) => ({
    ...group,
    taxable: group.net - group.allowance,
  }));

  // The invoices block, like an app that counts its own totals, rounds the
  // tax once per VAT group, as BR-CO-17 counts it, and stores that sum; the
  // document then states each group's own rounding. An invoice whose stored
  // tax sums each line's rounded tax is stated per line. With gross prices the
  // group's gross amount stays, so its taxable amount is that less the group's
  // tax.
  const perGroup: Taxed[] = perLine.map((group) => {
    if (!inclusive) {
      return { ...group, tax: taxOn(group.taxable, group.rateBps, false) };
    }

    const gross = group.taxable + group.tax;
    const tax = taxOn(gross, group.rateBps, true);

    return { ...group, tax, taxable: gross - tax };
  });

  const sumOf = (list: readonly { readonly tax: bigint }[]): bigint =>
    list.reduce((sum, group) => sum + group.tax, 0n);

  const storedTax = invoice.totals.taxTotal.amount;

  const taxed = storedTax === sumOf(perGroup) ? perGroup : perLine;

  const residuals = new Map(
    taxed.map((group, index) => [
      groupKey(group.category, group.rateBps),
      group.taxable - (perLine[index]?.taxable ?? group.taxable),
    ]),
  );

  const entries = allocate(counted, residuals);

  // Each line's tax rounds on its own, so a category's tax can drift from its
  // taxable amount times its rate by up to half a cent a line. BR-CO-17
  // allows less than one currency unit; past that a validator rejects it,
  // and the invoice's own tax can't be restated, so refuse it here.
  const unit = 10n ** BigInt(minor);

  for (const group of taxed) {
    const expected = taxOn(group.taxable, group.rateBps, false);
    const drift = group.tax - expected;

    if ((drift < 0n ? -drift : drift) >= unit) {
      throw new TypeError(
        `toUbl: the ${group.category} tax at ${percentText(group.rateBps)}% is ${amount(group.tax)}, the sum of each line's rounded tax, and BR-CO-17 allows less than one unit from ${amount(expected)}, its taxable amount times its rate; round tax per VAT category on this invoice, or split its lines over several invoices`,
      );
    }
  }

  const items = entries.filter((item) => item.charge === undefined);
  const charges = entries.filter((item) => item.charge !== undefined);
  const lineTotal = items.reduce((sum, item) => sum + item.net, 0n);
  const chargeTotal = charges.reduce((sum, item) => sum + item.net, 0n);

  const allowanceTotal = taxed.reduce(
    (sum, group) => sum + group.allowance,
    0n,
  );

  const taxTotal = sumOf(taxed);
  const exclusive = lineTotal - allowanceTotal + chargeTotal;
  const inclusiveTotal = exclusive + taxTotal;
  const payable = invoice.totals.total.amount;
  const payableRounding = payable - inclusiveTotal;

  const differs = (name: string, stored: bigint, counted: bigint): void => {
    if (stored !== counted) {
      throw new TypeError(
        `toUbl: the invoice's ${name} ${amount(stored)} doesn't follow from its lines (${amount(counted)})`,
      );
    }
  };

  differs("subtotal", invoice.totals.subtotal.amount, exclusive);
  differs("tax", invoice.totals.taxTotal.amount, taxTotal);

  // A gross invoice states its gross total as the total with VAT, so it has no
  // rounding amount to absorb a difference.
  if (
    inclusive ||
    (payableRounding < 0n ? -payableRounding : payableRounding) >
      BigInt(groups.length + 1)
  ) {
    differs("total", payable, inclusiveTotal);
  }

  const exemption = (
    category: TaxCategoryCode,
    own: VatExemption | undefined,
  ): VatExemption | undefined =>
    options.exemptions?.[category] ?? own ?? EXEMPTIONS[category];

  const category = (
    name: string,
    code: TaxCategoryCode,
    rateBps: number,
    reason?: VatExemption,
    rateOfO = false,
  ): string =>
    el(name, [
      el("cbc:ID", code),
      code === "O" && !rateOfO
        ? undefined
        : el("cbc:Percent", percentText(rateBps)),
      el("cbc:TaxExemptionReasonCode", reason?.code),
      el("cbc:TaxExemptionReason", reason?.reason),
      el("cac:TaxScheme", [el("cbc:ID", "VAT")]),
    ]);

  const discountReason = options.discountReason ?? DISCOUNT;

  const delivery = options.delivery;
  const deliveredOn = delivery?.date ?? invoice.suppliedOn;

  const stated =
    options.paymentTerms ??
    (invoice.termsDays > 0
      ? `Payment within ${invoice.termsDays} days`
      : undefined);

  // BR-DE-18: a cash discount line (#SKONTO#...#) ends with a line break.
  const terms =
    profile === "xrechnung-3.0" && /(?:^|\n)\s*#[^\n]*$/.test(stated ?? "")
      ? `${stated}\n`
      : stated;

  const lineElement = (item: Counted, index: number): string => {
    let allowance: Child;
    let price: { readonly price: string; readonly baseQuantity?: string };

    if (inclusive) {
      // The discount is stated net: the list amount less its VAT, less the
      // line net amount. Without its percentage and base amount, since the
      // net amounts don't give the gross percentage back exactly.
      const list = item.list - taxOn(item.list, item.line.taxRateBps, true);
      const off = list - item.net;
      const discounted = item.discount !== 0n && off > 0n;

      allowance = discounted
        ? el("cac:AllowanceCharge", [
            el("cbc:ChargeIndicator", "false"),
            el("cbc:AllowanceChargeReasonCode", discountReason.code),
            el("cbc:AllowanceChargeReason", discountReason.reason),
            amountEl("cbc:Amount", off),
          ])
        : undefined;
      price = priceOf(item, discounted ? list : item.net, minor);
    } else {
      // Cents of the group's rounding come off or onto the line's discount
      // while it has one, and otherwise go into its price.
      const off = item.list - item.net;

      const discounted =
        item.discount !== 0n && off !== 0n && off < 0n === item.discount < 0n;

      // PEPPOL-EN16931-R040: the amount is the percentage of the base amount,
      // within 0.02.
      const drift = off * 10_000n - item.list * BigInt(item.line.discountBps);
      const percentage = (drift < 0n ? -drift : drift) < 10_000n;

      allowance = discounted
        ? el("cac:AllowanceCharge", [
            el("cbc:ChargeIndicator", "false"),
            el("cbc:AllowanceChargeReasonCode", discountReason.code),
            el("cbc:AllowanceChargeReason", discountReason.reason),
            percentage
              ? el(
                  "cbc:MultiplierFactorNumeric",
                  percentText(item.line.discountBps),
                )
              : undefined,
            amountEl("cbc:Amount", off),
            percentage ? amountEl("cbc:BaseAmount", item.list) : undefined,
          ])
        : undefined;
      price =
        item.moved && !discounted
          ? priceOf(item, item.net, minor)
          : { price: toDecimal(item.line.unitAmount) };
    }

    return el(credit ? "cac:CreditNoteLine" : "cac:InvoiceLine", [
      el("cbc:ID", String(index + 1)),
      el(
        credit ? "cbc:CreditedQuantity" : "cbc:InvoicedQuantity",
        quantityText(item.line.quantity),
        { unitCode: item.unitCode },
      ),
      amountEl("cbc:LineExtensionAmount", item.net),
      allowance,
      el("cac:Item", [
        el("cbc:Name", item.line.description.slice(0, 1000)),
        category(
          "cac:ClassifiedTaxCategory",
          item.category,
          item.line.taxRateBps,
        ),
      ]),
      el("cac:Price", [
        el("cbc:PriceAmount", price.price, { currencyID: currency }),
        price.baseQuantity === undefined
          ? undefined
          : el("cbc:BaseQuantity", price.baseQuantity, {
              unitCode: item.unitCode,
            }),
      ]),
    ]);
  };

  const reference = kind.reference;

  const body = el(root, [
    el("cbc:CustomizationID", UBL_CUSTOMIZATIONS[profile]),
    profile === "en-16931"
      ? undefined
      : el("cbc:ProfileID", PEPPOL_BIS_PROFILE),
    el("cbc:ID", id),
    el("cbc:IssueDate", issuedOn.toString()),
    credit ? undefined : el("cbc:DueDate", invoice.dueOn?.toString()),
    el(
      credit ? "cbc:CreditNoteTypeCode" : "cbc:InvoiceTypeCode",
      credit ? "381" : kind.typeCode,
    ),
    el("cbc:Note", invoice.note),
    el("cbc:DocumentCurrencyCode", currency),
    el("cbc:BuyerReference", buyerReference),
    el("cac:InvoicePeriod", [
      el("cbc:StartDate", period?.start?.toString()),
      el("cbc:EndDate", period?.end?.toString()),
    ]),
    orderReference === undefined
      ? undefined
      : el("cac:OrderReference", [el("cbc:ID", orderReference)]),
    reference === undefined
      ? undefined
      : el("cac:BillingReference", [
          el("cac:InvoiceDocumentReference", [
            el("cbc:ID", reference.id),
            el("cbc:IssueDate", reference.issuedOn?.toString()),
          ]),
        ]),
    ...(options.attachments ?? []).map(attachment),
    el("cac:AccountingSupplierParty", [party(options.seller, !notSubject)]),
    el("cac:AccountingCustomerParty", [party(options.buyer, !notSubject)]),
    payeeParty(options.payee),
    el("cac:Delivery", [
      el("cbc:ActualDeliveryDate", deliveredOn?.toString()),
      delivery?.location === undefined
        ? undefined
        : el("cac:DeliveryLocation", [
            el("cac:Address", addressOf(delivery.location)),
          ]),
      delivery?.name === undefined
        ? undefined
        : el("cac:DeliveryParty", [
            el("cac:PartyName", [el("cbc:Name", delivery.name)]),
          ]),
    ]),
    paymentCode === undefined
      ? undefined
      : el("cac:PaymentMeans", [
          el("cbc:PaymentMeansCode", paymentCode),
          el("cbc:PaymentID", payment?.paymentId ?? id),
          payment?.iban === undefined
            ? undefined
            : el("cac:PayeeFinancialAccount", [
                el("cbc:ID", payment.iban.replaceAll(" ", "")),
                el("cbc:Name", payment.accountName),
                payment.bic === undefined
                  ? undefined
                  : el("cac:FinancialInstitutionBranch", [
                      el("cbc:ID", payment.bic),
                    ]),
              ]),
        ]),
    terms === undefined
      ? undefined
      : el("cac:PaymentTerms", [el("cbc:Note", terms)]),
    ...taxed.map((group) =>
      group.allowance === 0n
        ? undefined
        : el("cac:AllowanceCharge", [
            el("cbc:ChargeIndicator", "false"),
            el("cbc:AllowanceChargeReasonCode", discountReason.code),
            el("cbc:AllowanceChargeReason", discountReason.reason),
            amountEl("cbc:Amount", group.allowance),
            category("cac:TaxCategory", group.category, group.rateBps),
          ]),
    ),
    ...charges.map((item) =>
      el("cac:AllowanceCharge", [
        el("cbc:ChargeIndicator", "true"),
        el("cbc:AllowanceChargeReasonCode", item.charge?.code),
        el(
          "cbc:AllowanceChargeReason",
          (item.charge?.reason ?? item.line.description).slice(0, 1000),
        ),
        amountEl("cbc:Amount", item.net),
        category("cac:TaxCategory", item.category, item.line.taxRateBps),
      ]),
    ),
    el("cac:TaxTotal", [
      amountEl("cbc:TaxAmount", taxTotal),
      ...taxed.map((group) =>
        el("cac:TaxSubtotal", [
          amountEl("cbc:TaxableAmount", group.taxable),
          amountEl("cbc:TaxAmount", group.tax),
          category(
            "cac:TaxCategory",
            group.category,
            group.rateBps,
            exemption(group.category, group.exemption),
            // BR-DE-14: XRechnung states the rate of every breakdown, O too.
            profile === "xrechnung-3.0",
          ),
        ]),
      ),
    ]),
    el("cac:LegalMonetaryTotal", [
      amountEl("cbc:LineExtensionAmount", lineTotal),
      amountEl("cbc:TaxExclusiveAmount", exclusive),
      amountEl("cbc:TaxInclusiveAmount", inclusiveTotal),
      allowanceTotal === 0n
        ? undefined
        : amountEl("cbc:AllowanceTotalAmount", allowanceTotal),
      chargeTotal === 0n
        ? undefined
        : amountEl("cbc:ChargeTotalAmount", chargeTotal),
      payableRounding === 0n
        ? undefined
        : amountEl("cbc:PayableRoundingAmount", payableRounding),
      amountEl("cbc:PayableAmount", payable),
    ]),
    ...items.map(lineElement),
  ]);

  const xml = `<?xml version="1.0" encoding="UTF-8"?>\n${body.replace(
    `<${root}>`,
    `<${root} xmlns="${NAMESPACE[root]}" xmlns:cac="${NAMESPACE.cac}" xmlns:cbc="${NAMESPACE.cbc}">`,
  )}\n`;

  return { type: root, id, xml };
}
