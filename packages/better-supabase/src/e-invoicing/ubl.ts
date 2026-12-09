import type { Invoice, Line } from "../blocks/invoices/invoices.ts";
import type { Child } from "../core/xml.ts";
import type { EInvoiceDocument } from "./channel.ts";
import type { EInvoiceParty } from "./party.ts";

import { money, toDecimal } from "../commerce/money.ts";
import { roundDiv } from "../core/round-div.ts";
import { el } from "../core/xml.ts";

/** The EN 16931 specification identifier of Peppol BIS Billing 3.0 (BT-24). */
export const PEPPOL_BIS_CUSTOMIZATION =
  "urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:3.0";

/** The Peppol business process of a billing document (BT-23). */
export const PEPPOL_BIS_PROFILE = "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0";

const NAMESPACE = {
  Invoice: "urn:oasis:names:specification:ubl:schema:xsd:Invoice-2",
  CreditNote: "urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2",
  cac: "urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2",
  cbc: "urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2",
} as const;

/** UNCL 5305 VAT category codes that EN 16931 allows (BT-118, BT-151). */
export type TaxCategoryCode =
  | "S"
  | "Z"
  | "E"
  | "AE"
  | "K"
  | "G"
  | "O"
  | "L"
  | "M";

const CATEGORIES: ReadonlySet<string> = new Set([
  "S",
  "Z",
  "E",
  "AE",
  "K",
  "G",
  "O",
  "L",
  "M",
]);

/** The categories EN 16931 requires an exemption reason for (BR-E-10 and on). */
const EXEMPTIONS: Readonly<
  Partial<Record<TaxCategoryCode, { code?: string; reason: string }>>
> = {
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
  Partial<Pick<Invoice, "note" | "charges" | "chargedTotal">>;

export interface UblOptions {
  readonly seller: EInvoiceParty;
  readonly buyer: EInvoiceParty;
  /**
   * The buyer's reference (BT-10). Peppol needs it or `orderReference`;
   * defaults to the invoice identifier.
   */
  readonly buyerReference?: string;
  /** The buyer's purchase order number (BT-13). */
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
  /** The UN/ECE Recommendation 20 unit of every line. Default `C62` (one). */
  readonly unitCode?: string;
  /**
   * The VAT category of a line. Defaults to the line's `taxCode` when it is a
   * UNCL 5305 code, then `S` for a rate above 0 and `Z` for 0.
   */
  readonly taxCategory?: (line: Line) => TaxCategoryCode;
  /** Exemption reasons per category, over the defaults. */
  readonly exemptions?: Partial<
    Record<TaxCategoryCode, { readonly code?: string; readonly reason: string }>
  >;
}

/** Halves round away from zero, as Postgres rounds `numeric`. */
/** A quantity as an exact decimal: digits over a power of ten. */
function decimalOf(value: number): { digits: bigint; scale: bigint } {
  const text = Number.isInteger(value) ? String(value) : value.toFixed(10);
  const [whole = "0", fraction = ""] = text.split(".");
  const trimmed = fraction.replace(/0+$/, "");

  return {
    digits: BigInt(whole + trimmed),
    scale: 10n ** BigInt(trimmed.length),
  };
}

const quantityText = (value: number): string => {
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
const percentText = (bps: number): string =>
  quantityText(Math.round(bps) / 100);

interface Counted {
  readonly line: Line;
  readonly category: TaxCategoryCode;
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
  readonly rateBps: number;
  readonly net: bigint;
  readonly tax: bigint;
}

interface Group {
  readonly category: TaxCategoryCode;
  readonly rateBps: number;
  readonly net: bigint;
  readonly allowance: bigint;
  readonly tax: bigint;
}

function categoryOf(line: Line, options: UblOptions): TaxCategoryCode {
  const given = options.taxCategory?.(line);

  if (given !== undefined) {
    return given;
  }

  const code = line.taxCode?.toUpperCase();

  if (code !== undefined && CATEGORIES.has(code)) {
    // SAFETY: CATEGORIES holds exactly the TaxCategoryCode members.
    return code as TaxCategoryCode;
  }

  return line.taxRateBps > 0 ? "S" : "Z";
}

function countLine(line: Line, options: UblOptions): Counted {
  const { digits, scale } = decimalOf(line.quantity);
  const list = roundDiv(digits * line.unitAmount.amount, scale);
  const discount = roundDiv(list * BigInt(line.discountBps), 10_000n);
  const category = categoryOf(line, options);

  if (EXEMPTIONS[category] !== undefined && line.taxRateBps !== 0) {
    throw new TypeError(
      `toUbl: VAT category ${category} needs a 0 rate, and line "${line.description}" has ${line.taxRateBps} basis points`,
    );
  }

  const net = list - discount;

  return {
    line,
    category,
    list,
    discount,
    net,
    tax: roundDiv(net * BigInt(line.taxRateBps), 10_000n),
  };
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

function party(value: EInvoiceParty): string {
  const a = value.address;

  return el("cac:Party", [
    el("cbc:EndpointID", value.endpoint.id, {
      schemeID: value.endpoint.scheme,
    }),
    el("cac:PartyName", [el("cbc:Name", value.name)]),
    el("cac:PostalAddress", [
      el("cbc:StreetName", a.street),
      el("cbc:AdditionalStreetName", a.additionalStreet),
      el("cbc:CityName", a.city),
      el("cbc:PostalZone", a.postalCode),
      el("cbc:CountrySubentity", a.region),
      el("cac:Country", [el("cbc:IdentificationCode", a.country)]),
    ]),
    value.vatId === undefined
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

/**
 * Writes an issued invoice or credit note as a UBL 2.1 document that follows EN
 * 16931 and Peppol BIS Billing 3.0. Validate it with the official Peppol
 * Schematron before you send it; better-supabase bundles no validator.
 *
 * Totals follow from the lines the way the invoices block counts them: each
 * line's tax rounds on its own and the VAT breakdown sums it per category and
 * rate, which EN 16931 allows within one unit of the rate times the taxable
 * amount (BR-CO-17), so the document states the invoice's own subtotal and tax
 * to the cent. A total that differs from them by a few cents goes into the
 * rounding amount (BT-114). It throws when the prices include tax, when the
 * stored totals don't follow from the lines, and when the invoice has charges
 * added after issue, such as reminder fees.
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

  const credit = invoice.kind === "credit_note";
  const root = credit ? "CreditNote" : "Invoice";
  const currency = invoice.currency;
  const amount = (value: bigint): string => toDecimal(money(value, currency));

  const amountEl = (name: string, value: bigint): string =>
    el(name, amount(value), { currencyID: currency });

  const counted = invoice.lines.map((line) => countLine(line, options));
  const lineTotal = counted.reduce((sum, line) => sum + line.net, 0n);

  const lineDiscounts = counted.reduce((sum, line) => sum + line.discount, 0n);

  const documentDiscount = invoice.totals.discountTotal.amount - lineDiscounts;
  const groups = groupsOf(counted, documentDiscount);

  const allowanceTotal = groups.reduce(
    (sum, group) => sum + group.allowance,
    0n,
  );

  const taxed = groups.map((group) => ({
    ...group,
    taxable: group.net - group.allowance,
  }));

  const taxTotal = taxed.reduce((sum, group) => sum + group.tax, 0n);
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

  const exemption = (category: TaxCategoryCode) =>
    options.exemptions?.[category] ?? EXEMPTIONS[category];

  const category = (
    name: string,
    code: TaxCategoryCode,
    rateBps: number,
    withReason: boolean,
  ): string =>
    el(name, [
      el("cbc:ID", code),
      code === "O" ? undefined : el("cbc:Percent", percentText(rateBps)),
      withReason ? el("cbc:TaxExemptionReasonCode", exemption(code)?.code) : "",
      withReason ? el("cbc:TaxExemptionReason", exemption(code)?.reason) : "",
      el("cac:TaxScheme", [el("cbc:ID", "VAT")]),
    ]);

  const payment = options.payment;
  const paymentCode = payment?.code ?? (payment?.iban ? "58" : undefined);

  const terms =
    options.paymentTerms ??
    (invoice.termsDays > 0
      ? `Payment within ${invoice.termsDays} days`
      : undefined);

  const lines: Child[] = counted.map((item, index) =>
    el(credit ? "cac:CreditNoteLine" : "cac:InvoiceLine", [
      el("cbc:ID", String(index + 1)),
      el(
        credit ? "cbc:CreditedQuantity" : "cbc:InvoicedQuantity",
        quantityText(item.line.quantity),
        { unitCode: options.unitCode ?? "C62" },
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
          false,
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
    el("cbc:CustomizationID", PEPPOL_BIS_CUSTOMIZATION),
    el("cbc:ProfileID", PEPPOL_BIS_PROFILE),
    el("cbc:ID", id),
    el("cbc:IssueDate", issuedOn.toString()),
    credit ? undefined : el("cbc:DueDate", invoice.dueOn?.toString()),
    el(
      credit ? "cbc:CreditNoteTypeCode" : "cbc:InvoiceTypeCode",
      credit ? "381" : "380",
    ),
    el("cbc:Note", invoice.note),
    el("cbc:DocumentCurrencyCode", currency),
    el("cbc:BuyerReference", options.buyerReference ?? id),
    options.orderReference === undefined
      ? undefined
      : el("cac:OrderReference", [el("cbc:ID", options.orderReference)]),
    options.billingReference === undefined
      ? undefined
      : el("cac:BillingReference", [
          el("cac:InvoiceDocumentReference", [
            el("cbc:ID", options.billingReference),
          ]),
        ]),
    el("cac:AccountingSupplierParty", [party(options.seller)]),
    el("cac:AccountingCustomerParty", [party(options.buyer)]),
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
            category("cac:TaxCategory", group.category, group.rateBps, false),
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
            exemption(group.category) !== undefined,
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
