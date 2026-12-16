import type { Invoice, Line } from "../blocks/invoices/invoices.ts";
import type { TaxCodeType } from "../blocks/tax/tax.ts";
import type { Child } from "../core/xml.ts";
import type { EInvoiceDocument } from "./channel.ts";
import type { EInvoiceAddress, EInvoiceParty } from "./party.ts";
import type { UblProfile } from "./profiles.ts";
import type {
  TaxCategoryCode,
  VatCategory,
  VatExemption,
} from "./vat-categories.ts";

import { minorUnits, money, toDecimal } from "../commerce/money.ts";
import { withoutTrailingZeros } from "../commerce/scaled.ts";
import { unitCodeOf } from "../commerce/units.ts";
import { toBase64 } from "../core/base64.ts";
import { roundDiv } from "../core/round-div.ts";
import { temporal } from "../core/temporal-required.ts";
import { el } from "../core/xml.ts";
import { PEPPOL_BIS_PROFILE, UBL_CUSTOMIZATIONS } from "./profiles.ts";
import { isTaxCategoryCode, vatCategoryOf } from "./vat-categories.ts";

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
}

/** Halves round away from zero, as Postgres rounds `numeric`. */
/** A quantity as an exact decimal: digits over a power of ten. */
export function decimalOf(value: number): { digits: bigint; scale: bigint } {
  const text = Number.isInteger(value) ? String(value) : value.toFixed(10);
  const [whole = "0", fraction = ""] = text.split(".");
  const trimmed = withoutTrailingZeros(fraction);

  return {
    digits: BigInt(whole + trimmed),
    scale: 10n ** BigInt(trimmed.length),
  };
}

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

interface Counted {
  readonly line: Line;
  readonly category: TaxCategoryCode;
  readonly exemption: VatExemption | undefined;
  readonly unitCode: string;
  readonly list: bigint;
  readonly discount: bigint;
  readonly net: bigint;
  /** The line's tax, rounded on its own, as the invoices block counts it. */
  readonly tax: bigint;
}

/** Lines of one tax code, category and rate, as the invoices block groups them. */
interface Share {
  readonly code: string | undefined;
  readonly category: TaxCategoryCode;
  readonly exemption: VatExemption | undefined;
  readonly rateBps: number;
  readonly net: bigint;
  readonly tax: bigint;
}

interface Group {
  readonly category: TaxCategoryCode;
  readonly exemption: VatExemption | undefined;
  readonly rateBps: number;
  readonly net: bigint;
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

  const net = list - discount;

  return {
    line,
    category,
    exemption,
    unitCode: unitOf(line, options),
    list,
    discount,
    net,
    tax: roundDiv(net * BigInt(line.taxRateBps), 10_000n),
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
 * the invoices block spreads it: in proportion to their net, each share rounded
 * on the running sum so the shares add up to the discount, and each group's tax
 * less the tax on its share.
 */
function groupsOf(lines: readonly Counted[], discount: bigint): Group[] {
  const total = lines.reduce((sum, line) => sum + line.net, 0n);

  const keyOf = (category: TaxCategoryCode, rateBps: number): string =>
    `${category}:${rateBps}`;

  const groups = new Map<string, Group>();
  let before = 0n;

  // The groups keep the order in which the lines first name them.
  for (const { category, line } of lines) {
    const key = keyOf(category, line.taxRateBps);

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
    let allowance = 0n;

    if (total > 0n && discount > 0n) {
      const through = before + share.net;
      allowance =
        roundDiv(discount * through, total) -
        roundDiv(discount * before, total);
      before = through;
    }

    const key = keyOf(share.category, share.rateBps);
    const found = groups.get(key);

    groups.set(key, {
      category: share.category,
      exemption: sameExemption(
        share.category,
        found?.exemption,
        share.exemption,
      ),
      rateBps: share.rateBps,
      net: (found?.net ?? 0n) + share.net,
      allowance: (found?.allowance ?? 0n) + allowance,
      tax:
        (found?.tax ?? 0n) +
        share.tax -
        roundDiv(allowance * BigInt(share.rateBps), 10_000n),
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

const filled = (value: string | undefined): boolean =>
  value !== undefined && value.trim() !== "";

/**
 * Refuses an XRechnung without a term its `BR-DE` rules require, naming each
 * one, since a German receiver rejects the document otherwise.
 */
function requireXrechnungTerms(
  options: UblOptions,
  buyerReference: string | undefined,
  paymentCode: string | undefined,
): void {
  const { seller, buyer, delivery, payment } = options;
  const location = delivery?.location;
  const transfer = paymentCode === "30" || paymentCode === "58";

  const filenames = (options.attachments ?? []).flatMap((item) =>
    "content" in item ? [item.filename] : [],
  );

  const required: readonly (readonly [string, string, boolean])[] = [
    ["BR-DE-1", "payment (payment instructions)", paymentCode !== undefined],
    ["BR-DE-3", "seller.address.city", filled(seller.address.city)],
    ["BR-DE-4", "seller.address.postalCode", filled(seller.address.postalCode)],
    ["BR-DE-5", "seller.contact.name", filled(seller.contact?.name)],
    ["BR-DE-6", "seller.contact.phone", filled(seller.contact?.phone)],
    ["BR-DE-7", "seller.contact.email", filled(seller.contact?.email)],
    ["BR-DE-8", "buyer.address.city", filled(buyer.address.city)],
    ["BR-DE-9", "buyer.address.postalCode", filled(buyer.address.postalCode)],
    [
      "BR-DE-10",
      "delivery.location.city",
      location === undefined || filled(location.city),
    ],
    [
      "BR-DE-11",
      "delivery.location.postalCode",
      location === undefined || filled(location.postalCode),
    ],
    [
      "BR-DE-15",
      "buyerReference (the Leitweg-ID of a public buyer)",
      filled(buyerReference),
    ],
    [
      "BR-DE-22",
      "a unique filename per attachment",
      new Set(filenames).size === filenames.length,
    ],
    [
      "BR-DE-23-a",
      "payment.iban for a credit transfer",
      !transfer || filled(payment?.iban),
    ],
  ];

  const missing = required
    .filter(([, , present]) => !present)
    .map(([rule, field]) => `${field} (${rule})`);

  if (missing.length > 0) {
    throw new TypeError(`toUbl: XRechnung needs ${missing.join(", ")}`);
  }
}

/**
 * Writes an issued invoice or credit note as a UBL 2.1 document that follows EN
 * 16931 and Peppol BIS Billing 3.0, or XRechnung 3.0 with `options.profile`.
 * Validate it with the official Schematron before you send it; better-supabase
 * checks only a subset of the rules.
 *
 * Totals follow from the lines the way the invoices block counts them: each
 * line's tax rounds on its own and the VAT breakdown sums it per category and
 * rate, which EN 16931 allows within one unit of the rate times the taxable
 * amount (BR-CO-17), so the document states the invoice's own subtotal and tax
 * to the cent. An invoice whose stored tax rounds once per category and rate
 * instead, as an app that counts its own totals may store it, is stated that
 * way. A total that differs from them by a few cents goes into the rounding
 * amount (BT-114). It throws when the prices include tax, when the stored
 * totals don't follow from the lines, when the invoice has charges added after
 * issue, such as reminder fees, when the currency has more than two decimals,
 * when it has neither a buyer reference nor an order reference, when it mixes
 * lines not subject to VAT (O) with another category (BR-O-11), when a
 * category's stated tax is one currency unit or more from its taxable amount
 * times its rate (BR-CO-17), and when a line's VAT category or unit is unknown.
 * A document not subject to VAT states no seller or buyer VAT id (BR-O-02).
 * With `profile: "xrechnung-3.0"` it also throws, naming every `BR-DE` rule,
 * when a term XRechnung requires is missing.
 */
export function toUbl(
  invoice: UblSource,
  options: UblOptions,
): EInvoiceDocument {
  const id = invoice.identifier;
  const issuedOn = invoice.issuedOn;

  if (id === undefined || issuedOn === undefined) {
    throw new TypeError(
      "toUbl: issue the invoice first; a draft has no number",
    );
  }

  if (invoice.pricesIncludeTax) {
    throw new TypeError(
      "toUbl: EN 16931 states net prices, and this invoice's prices include tax",
    );
  }

  const charged =
    (invoice.chargedTotal !== undefined &&
      invoice.chargedTotal.amount !== 0n) ||
    (invoice.charges ?? []).some((charge) => charge.amount.amount !== 0n);

  if (charged) {
    throw new TypeError(
      "toUbl: this invoice has charges added after issue, which its document can't state; bill them on an invoice of their own, or leave out charges and chargedTotal to write the invoice as issued",
    );
  }

  const currency = invoice.currency;

  if (minorUnits(currency) > 2) {
    throw new TypeError(
      `toUbl: Peppol states amounts with at most two decimals, and ${currency} has ${minorUnits(currency)}`,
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

  const credit = invoice.kind === "credit_note";
  const root = credit ? "CreditNote" : "Invoice";
  const amount = (value: bigint): string => toDecimal(money(value, currency));

  const amountEl = (name: string, value: bigint): string =>
    el(name, amount(value), { currencyID: currency });

  const types = taxCodeTypes(options.taxCodes ?? []);
  const counted = invoice.lines.map((line) => countLine(line, options, types));
  const lineTotal = counted.reduce((sum, line) => sum + line.net, 0n);

  const lineDiscounts = counted.reduce((sum, line) => sum + line.discount, 0n);

  const documentDiscount = invoice.totals.discountTotal.amount - lineDiscounts;
  const groups = groupsOf(counted, documentDiscount);
  const notSubject = groups.some((group) => group.category === "O");

  if (notSubject && groups.some((group) => group.category !== "O")) {
    throw new TypeError(
      "toUbl: a document with lines not subject to VAT (O) can have no other VAT category, BR-O-11; bill the O lines on an invoice of their own",
    );
  }

  const allowanceTotal = groups.reduce(
    (sum, group) => sum + group.allowance,
    0n,
  );

  const perLine = groups.map((group) => ({
    ...group,
    taxable: group.net - group.allowance,
  }));

  // An app that rounds the tax once per VAT group, as BR-CO-17 counts it,
  // stores that sum; the document then states each group's own rounding.
  const perGroup = perLine.map((group) => ({
    ...group,
    tax: roundDiv(group.taxable * BigInt(group.rateBps), 10_000n),
  }));

  const sumOf = (list: readonly { readonly tax: bigint }[]): bigint =>
    list.reduce((sum, group) => sum + group.tax, 0n);

  const storedTax = invoice.totals.taxTotal.amount;

  const taxed =
    storedTax !== sumOf(perLine) && storedTax === sumOf(perGroup)
      ? perGroup
      : perLine;

  // Each line's tax rounds on its own, so a category's tax can drift from its
  // taxable amount times its rate by up to half a cent a line. BR-CO-17
  // allows less than one currency unit; past that a validator rejects it,
  // and the invoice's own tax can't be restated, so refuse it here.
  const unit = 10n ** BigInt(minorUnits(currency));

  for (const group of taxed) {
    const counted = roundDiv(group.taxable * BigInt(group.rateBps), 10_000n);
    const drift = group.tax - counted;

    if ((drift < 0n ? -drift : drift) >= unit) {
      throw new TypeError(
        `toUbl: the ${group.category} tax at ${percentText(group.rateBps)}% is ${amount(group.tax)}, the sum of each line's rounded tax, and BR-CO-17 allows less than one unit from ${amount(counted)}, its taxable amount times its rate; round tax per VAT category on this invoice, or split its lines over several invoices`,
      );
    }
  }

  const taxTotal = sumOf(taxed);
  const exclusive = lineTotal - allowanceTotal;
  const inclusive = exclusive + taxTotal;
  const payable = invoice.totals.total.amount;
  const rounding = payable - inclusive;

  const differs = (name: string, stored: bigint, counted: bigint): void => {
    if (stored !== counted) {
      throw new TypeError(
        `toUbl: the invoice's ${name} ${amount(stored)} doesn't follow from its lines (${amount(counted)})`,
      );
    }
  };

  differs("subtotal", invoice.totals.subtotal.amount, exclusive);
  differs("tax", invoice.totals.taxTotal.amount, taxTotal);

  if ((rounding < 0n ? -rounding : rounding) > BigInt(groups.length + 1)) {
    differs("total", payable, inclusive);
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

  const lines: Child[] = counted.map((item, index) =>
    el(credit ? "cac:CreditNoteLine" : "cac:InvoiceLine", [
      el("cbc:ID", String(index + 1)),
      el(
        credit ? "cbc:CreditedQuantity" : "cbc:InvoicedQuantity",
        quantityText(item.line.quantity),
        { unitCode: item.unitCode },
      ),
      amountEl("cbc:LineExtensionAmount", item.net),
      item.discount === 0n
        ? undefined
        : el("cac:AllowanceCharge", [
            el("cbc:ChargeIndicator", "false"),
            el("cbc:AllowanceChargeReasonCode", "95"),
            el("cbc:AllowanceChargeReason", "Discount"),
            el(
              "cbc:MultiplierFactorNumeric",
              percentText(item.line.discountBps),
            ),
            amountEl("cbc:Amount", item.discount),
            amountEl("cbc:BaseAmount", item.list),
          ]),
      el("cac:Item", [
        el("cbc:Name", item.line.description.slice(0, 1000)),
        category(
          "cac:ClassifiedTaxCategory",
          item.category,
          item.line.taxRateBps,
        ),
      ]),
      el("cac:Price", [
        el("cbc:PriceAmount", toDecimal(item.line.unitAmount), {
          currencyID: currency,
        }),
      ]),
    ]),
  );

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
      credit ? "381" : "380",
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
    options.billingReference === undefined
      ? undefined
      : el("cac:BillingReference", [
          el("cac:InvoiceDocumentReference", [
            el("cbc:ID", options.billingReference),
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
            el("cbc:AllowanceChargeReasonCode", "95"),
            el("cbc:AllowanceChargeReason", "Discount"),
            amountEl("cbc:Amount", group.allowance),
            category("cac:TaxCategory", group.category, group.rateBps),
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
      amountEl("cbc:TaxInclusiveAmount", inclusive),
      allowanceTotal === 0n
        ? undefined
        : amountEl("cbc:AllowanceTotalAmount", allowanceTotal),
      rounding === 0n
        ? undefined
        : amountEl("cbc:PayableRoundingAmount", rounding),
      amountEl("cbc:PayableAmount", payable),
    ]),
    ...lines,
  ]);

  const xml = `<?xml version="1.0" encoding="UTF-8"?>\n${body.replace(
    `<${root}>`,
    `<${root} xmlns="${NAMESPACE[root]}" xmlns:cac="${NAMESPACE.cac}" xmlns:cbc="${NAMESPACE.cbc}">`,
  )}\n`;

  return { type: root, id, xml };
}
