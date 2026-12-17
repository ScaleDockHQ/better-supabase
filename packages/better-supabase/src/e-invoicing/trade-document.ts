import type { Money } from "../commerce/money.ts";
import type { Child } from "../core/xml.ts";
import type { EInvoiceTradeDocument } from "./channel.ts";
import type { EInvoiceParty } from "./party.ts";
import type { TaxCategoryCode } from "./vat-categories.ts";

import { minorUnits, toDecimal } from "../commerce/money.ts";
import { unitCodeOf } from "../commerce/units.ts";
import { temporal } from "../core/temporal-required.ts";
import { el } from "../core/xml.ts";
import { addressOf } from "./ubl.ts";
import { percentText, quantityText } from "./ubl-numbers.ts";

// What the Peppol ordering, despatch and catalogue documents share.

/** The scheme of a GTIN in the ISO 6523 list, which Peppol uses for items. */
const GTIN_SCHEME = "0160";

/**
 * An item as the network names it. The blocks know a line by its variant, so
 * the app says what the variant is called and which numbers both sides know.
 */
export interface UblItem {
  readonly name: string;
  readonly description?: string | undefined;
  /** The seller's article number. */
  readonly sellersId?: string | undefined;
  /** The buyer's own article number. */
  readonly buyersId?: string | undefined;
  readonly manufacturersId?: string | undefined;
  /** A registered number, such as a GTIN. `scheme` defaults to GTIN (`0160`). */
  readonly standardId?:
    | { readonly id: string; readonly scheme?: string | undefined }
    | undefined;
  /** A Recommendation 20 code or an everyday unit (`kg`). Default `C62`, one. */
  readonly unit?: string | undefined;
  /** The VAT rate in basis points; 2100 is 21 percent. */
  readonly taxRateBps?: number | undefined;
  /** The VAT category. Defaults to `S` with a rate above 0; needed for a 0 rate. */
  readonly taxCategory?: TaxCategoryCode | undefined;
}

/** A first and a last day, either of them open. */
export interface UblPeriod {
  readonly start?: Temporal.PlainDate;
  readonly end?: Temporal.PlainDate;
}

export function periodOf(
  name: string,
  period: UblPeriod | undefined,
  caller: string,
): Child {
  if (
    period?.start !== undefined &&
    period.end !== undefined &&
    temporal().PlainDate.compare(period.end, period.start) < 0
  ) {
    throw new TypeError(`${caller}: a period ends before it starts`);
  }

  return el(name, [
    el("cbc:StartDate", period?.start?.toString()),
    el("cbc:EndDate", period?.end?.toString()),
  ]);
}

/** The unit code of an item, refusing a unit it can't read. */
export function itemUnit(item: UblItem, caller: string): string {
  const code = unitCodeOf(item.unit ?? "C62");

  if (code === undefined) {
    throw new TypeError(
      `${caller}: "${item.name}" has the unit "${item.unit}", which is no UN/ECE Recommendation 20 code (such as C62, HUR, DAY or KGM)`,
    );
  }

  return code;
}

/** A quantity of 0 or more as text. */
export function quantityOf(
  value: number,
  item: UblItem,
  caller: string,
): string {
  if (!Number.isFinite(value) || value < 0) {
    throw new TypeError(
      `${caller}: "${item.name}" has the quantity ${value}; it can't be negative`,
    );
  }

  return quantityText(value);
}

/** The item's identifiers, in the order UBL lists them. */
export const itemIds = (item: UblItem, buyers = true): Child[] => [
  buyers
    ? el("cac:BuyersItemIdentification", [el("cbc:ID", item.buyersId)])
    : undefined,
  el("cac:SellersItemIdentification", [el("cbc:ID", item.sellersId)]),
];

export const standardItemId = (item: UblItem): Child =>
  el("cac:StandardItemIdentification", [
    el("cbc:ID", item.standardId?.id, {
      schemeID: item.standardId?.scheme ?? GTIN_SCHEME,
    }),
  ]);

/** Refuses an item neither side can look up (PEPPOL-T16-R003, T19-R012). */
export function requireItemId(item: UblItem, caller: string): void {
  if (!item.sellersId && !item.standardId?.id) {
    throw new TypeError(
      `${caller}: "${item.name}" needs a sellersId or a standardId, such as a GTIN`,
    );
  }
}

/** The VAT category of an item, when the app states its rate or category. */
export function itemTax(item: UblItem, caller: string): Child {
  const rate = item.taxRateBps;
  const code = item.taxCategory ?? (rate && rate > 0 ? "S" : undefined);

  if (code === undefined) {
    return undefined;
  }

  if (code === "S" && (rate === undefined || rate <= 0)) {
    throw new TypeError(
      `${caller}: VAT category S needs a rate above 0, and "${item.name}" has none`,
    );
  }

  return el("cac:ClassifiedTaxCategory", [
    el("cbc:ID", code),
    code === "O" ? undefined : el("cbc:Percent", percentText(rate ?? 0)),
    el("cac:TaxScheme", [el("cbc:ID", "VAT")]),
  ]);
}

/** The parts of a party a document states; each Peppol transaction has its own. */
export interface PartyParts {
  readonly name?: boolean;
  readonly endpoint?: boolean;
  readonly vat?: boolean;
  readonly legal?: boolean;
  readonly legalId?: boolean;
  readonly contact?: boolean;
}

/** The children of a `cac:Party`. */
export function partyParts(party: EInvoiceParty, parts: PartyParts): Child[] {
  const contact = party.contact;

  return [
    parts.endpoint === false
      ? undefined
      : el("cbc:EndpointID", party.endpoint.id, {
          schemeID: party.endpoint.scheme,
        }),
    parts.name ? el("cac:PartyName", [el("cbc:Name", party.name)]) : undefined,
    el("cac:PostalAddress", addressOf(party.address)),
    parts.vat && party.vatId !== undefined
      ? el("cac:PartyTaxScheme", [
          el("cbc:CompanyID", party.vatId),
          el("cac:TaxScheme", [el("cbc:ID", "VAT")]),
        ])
      : undefined,
    parts.legal === false
      ? undefined
      : el("cac:PartyLegalEntity", [
          el("cbc:RegistrationName", party.legalName ?? party.name),
          parts.legalId
            ? el("cbc:CompanyID", party.legalId?.id, {
                schemeID: party.legalId?.scheme,
              })
            : undefined,
        ]),
    parts.contact && contact !== undefined
      ? el("cac:Contact", [
          el("cbc:Name", contact.name),
          el("cbc:Telephone", contact.phone),
          el("cbc:ElectronicMail", contact.email),
        ])
      : undefined,
  ];
}

/** An amount element in the document's one currency. */
export function amountElement(
  name: string,
  value: Money,
  currency: string,
  caller: string,
): string {
  if (value.currency !== currency) {
    throw new TypeError(
      `${caller}: a Peppol document states one currency, and it has ${value.currency} next to ${currency}`,
    );
  }

  return el(name, toDecimal(value), { currencyID: currency });
}

/** Refuses a currency whose amounts Peppol can't state. */
export function requireTwoDecimals(currency: string, caller: string): void {
  if (minorUnits(currency) > 2) {
    throw new TypeError(
      `${caller}: Peppol states amounts with at most two decimals, and ${currency} has ${minorUnits(currency)}`,
    );
  }
}

/** `cbc:IssueDate` and `cbc:IssueTime` of an instant, in UTC. */
export function issued(at: Temporal.Instant): Child[] {
  const utc = at.toZonedDateTimeISO("UTC");

  return [
    el("cbc:IssueDate", utc.toPlainDate().toString()),
    el(
      "cbc:IssueTime",
      `${utc.toPlainTime().toString({ smallestUnit: "second" })}Z`,
    ),
  ];
}

const UBL = "urn:oasis:names:specification:ubl:schema:xsd:";

/** Wraps the children in the root element with the UBL namespaces. */
export function tradeDocument(
  type: EInvoiceTradeDocument["type"],
  id: string,
  content: readonly Child[],
): EInvoiceTradeDocument {
  const body = content.filter((part) => part !== undefined).join("");

  return {
    type,
    id,
    xml: `<?xml version="1.0" encoding="UTF-8"?>\n<${type} xmlns="${UBL}${type}-2" xmlns:cac="${UBL}CommonAggregateComponents-2" xmlns:cbc="${UBL}CommonBasicComponents-2">${body}</${type}>\n`,
  };
}

/** The lines with an id each; two lines with one id are refused. */
export function withLineIds<L extends { readonly id?: string }>(
  lines: readonly L[],
  caller: string,
): { readonly line: L; readonly id: string }[] {
  if (lines.length === 0) {
    throw new TypeError(`${caller}: the document needs at least one line`);
  }

  const seen = new Set<string>();

  return lines.map((line, index) => {
    const id = line.id ?? String(index + 1);

    if (seen.has(id)) {
      throw new TypeError(`${caller}: two lines have the id "${id}"`);
    }

    seen.add(id);

    return { line, id };
  });
}
