import type { XmlParserModule } from "../core/xml.ts";
import type { EInvoiceMailParty } from "./party.ts";
import type { UblBill } from "./read.ts";
import type { Tree } from "./ubl-tree.ts";

import { parseDocument } from "./parse-document.ts";
import { billFrom } from "./read.ts";
import {
  abs,
  attribute,
  child,
  children,
  decimalOf,
  sum,
  text,
  textOf,
} from "./ubl-tree.ts";

export interface FromCiiOptions {
  /** The `fast-xml-parser` module, instead of loading it on first use. */
  readonly xmlParser?: XmlParserModule;
}

/** A received CII invoice or credit note, ready to create as a purchase bill. */
export interface CiiBill extends Omit<UblBill, "seller" | "buyer"> {
  /** The specification the document names (BT-24). */
  readonly guideline: string;
  /** The supplier; match it to a company before you create the bill. */
  readonly seller: EInvoiceMailParty;
  readonly buyer: EInvoiceMailParty;
}

const READER = "fromCii";

/** The UNTDID 1001 codes EN 16931 reads as a credit note (BR-CL-01). */
const CREDIT_NOTES: ReadonlySet<string> = new Set([
  "81",
  "83",
  "261",
  "262",
  "296",
  "308",
  "381",
  "396",
  "420",
  "458",
  "502",
  "503",
  "532",
]);

/** An element of the tree this builds; `undefined` leaves it out. */
type Value = string | Tree | readonly Tree[] | undefined;

const node = (values: Readonly<Record<string, Value>>): Tree =>
  Object.fromEntries(
    Object.entries(values).filter(([, value]) => value !== undefined),
  );

const withScheme = (
  value: string | undefined,
  scheme: string | undefined,
): Tree | undefined =>
  value === undefined
    ? undefined
    : node({ "#text": value, "@schemeID": scheme });

/** A `102` date (`20261201`) as ISO, refusing another format. */
function dateOf(parent: Tree | undefined, key: string): string | undefined {
  const value = text(child(parent, key), "DateTimeString");

  if (value === undefined) {
    return undefined;
  }

  const match = /^(\d{4})-?(\d{2})-?(\d{2})$/.exec(value);

  if (match === null) {
    throw new TypeError(
      `${READER}: ${JSON.stringify(value)} in ${key} is not a date in format 102`,
    );
  }

  return `${match[1]}-${match[2]}-${match[3]}`;
}

const addressTree = (address: Tree | undefined): Tree =>
  node({
    StreetName: text(address, "LineOne"),
    AdditionalStreetName: text(address, "LineTwo"),
    CityName: text(address, "CityName"),
    PostalZone: text(address, "PostcodeCode"),
    CountrySubentity: text(address, "CountrySubDivisionName"),
    Country: node({ IdentificationCode: text(address, "CountryID") }),
  });

function partyTree(party: Tree | undefined): Tree | undefined {
  if (party === undefined) {
    return undefined;
  }

  const legal = child(party, "SpecifiedLegalOrganization");
  const contact = child(party, "DefinedTradeContact");
  const endpoint = child(party, "URIUniversalCommunication");
  const name = text(party, "Name");

  const vat = children(party, "SpecifiedTaxRegistration").find(
    (registration) => attribute(registration, "ID", "schemeID") === "VA",
  );

  return node({
    Party: node({
      EndpointID: withScheme(
        text(endpoint, "URIID"),
        attribute(endpoint, "URIID", "schemeID"),
      ),
      PartyName: node({ Name: text(legal, "TradingBusinessName") ?? name }),
      PostalAddress: addressTree(child(party, "PostalTradeAddress")),
      PartyTaxScheme: node({
        CompanyID: text(vat, "ID"),
        TaxScheme: node({ ID: "VAT" }),
      }),
      PartyLegalEntity: node({
        RegistrationName: name,
        CompanyID: withScheme(
          text(legal, "ID"),
          attribute(legal, "ID", "schemeID"),
        ),
      }),
      Contact: node({
        Name: text(contact, "PersonName") ?? text(contact, "DepartmentName"),
        Telephone: text(
          child(contact, "TelephoneUniversalCommunication"),
          "CompleteNumber",
        ),
        ElectronicMail: text(
          child(contact, "EmailURIUniversalCommunication"),
          "URIID",
        ),
      }),
    }),
  });
}

const taxTree = (tax: Tree | undefined): Tree | undefined =>
  tax === undefined
    ? undefined
    : node({
        ID: text(tax, "CategoryCode"),
        Percent: text(tax, "RateApplicablePercent"),
      });

const allowanceTree = (part: Tree): Tree =>
  node({
    ChargeIndicator: text(child(part, "ChargeIndicator"), "Indicator"),
    AllowanceChargeReason: text(part, "Reason"),
    Amount: text(part, "ActualAmount"),
    TaxCategory: taxTree(child(part, "CategoryTradeTax")),
  });

/** A freight or packing charge, which only the EXTENDED profile has. */
const logisticsTree = (part: Tree): Tree =>
  node({
    ChargeIndicator: "true",
    AllowanceChargeReason: text(part, "Description"),
    Amount: text(part, "AppliedAmount"),
    TaxCategory: taxTree(child(part, "AppliedTradeTax")),
  });

function lineTree(line: Tree): Tree {
  const product = child(line, "SpecifiedTradeProduct");
  const settlement = child(line, "SpecifiedLineTradeSettlement");
  const delivery = child(line, "SpecifiedLineTradeDelivery");

  const price = child(
    child(line, "SpecifiedLineTradeAgreement"),
    "NetPriceProductTradePrice",
  );

  const unit = attribute(delivery, "BilledQuantity", "unitCode");

  return node({
    InvoicedQuantity: node({
      "#text": text(delivery, "BilledQuantity"),
      "@unitCode": unit,
    }),
    LineExtensionAmount: text(
      child(settlement, "SpecifiedTradeSettlementLineMonetarySummation"),
      "LineTotalAmount",
    ),
    AllowanceCharge: children(settlement, "SpecifiedTradeAllowanceCharge").map(
      allowanceTree,
    ),
    Item: node({
      Name: text(product, "Name"),
      Description: text(product, "Description"),
      ClassifiedTaxCategory: taxTree(child(settlement, "ApplicableTradeTax")),
    }),
    Price: node({
      PriceAmount: text(price, "ChargeAmount"),
      BaseQuantity: text(price, "BasisQuantity"),
    }),
  });
}

/**
 * Whether a line counts in the total. The EXTENDED profile has lines that group
 * or explain others (`GROUP`, `INFORMATION`), and their amounts repeat them.
 */
const counts = (line: Tree): boolean =>
  !["GROUP", "INFORMATION"].includes(
    text(
      child(line, "AssociatedDocumentLineDocument"),
      "LineStatusReasonCode",
    ) ?? "",
  );

/**
 * Refuses a document whose lines, discounts and charges don't add up to its
 * total before VAT (BT-109), so no amount is lost in a bill made from it.
 */
function requireTotal(
  lines: readonly Tree[],
  adjustments: readonly Tree[],
  total: string | undefined,
): void {
  const amounts = [
    ...lines.map((line) => decimalOf(text(line, "LineExtensionAmount"))),
    ...adjustments.map((part) => {
      const value = decimalOf(text(part, "Amount"));

      return value === undefined || text(part, "ChargeIndicator") === "true"
        ? value
        : -value;
    }),
  ].map((value) => value ?? 0n);

  const stated = decimalOf(total);
  const cent = decimalOf("0.01") ?? 0n;

  // The EXTENDED profile lets a sender round each line on its own.
  if (
    stated === undefined ||
    abs(sum(amounts) - stated) > cent * BigInt(amounts.length)
  ) {
    throw new TypeError(
      `${READER}: the lines, discounts and charges don't add up to the total before VAT (${total ?? "which is missing"})`,
    );
  }
}

/**
 * Reads a UN/CEFACT Cross Industry Invoice, the XML inside a Factur-X or
 * ZUGFeRD PDF or an XRechnung in CII, into the input of a purchase bill, the
 * way `fromUbl` reads the other syntax. Take the XML out of the PDF with your
 * PDF library first. It reads the profiles with lines (BASIC, EN 16931,
 * EXTENDED, XRechnung) and refuses MINIMUM and BASIC WL, which are no full
 * invoices. Loads `fast-xml-parser` on first use; it reads the document only
 * and does not validate it.
 */
export async function fromCii(
  xml: string,
  options: FromCiiOptions = {},
): Promise<CiiBill> {
  const root = child(
    await parseDocument(xml, READER, options.xmlParser),
    "CrossIndustryInvoice",
  );

  if (root === undefined) {
    throw new TypeError(
      `${READER}: the document is not a Cross Industry Invoice`,
    );
  }

  const document = child(root, "ExchangedDocument");
  const transaction = child(root, "SupplyChainTradeTransaction");
  const agreement = child(transaction, "ApplicableHeaderTradeAgreement");
  const settlement = child(transaction, "ApplicableHeaderTradeSettlement");
  const terms = child(settlement, "SpecifiedTradePaymentTerms");

  const totals = child(
    settlement,
    "SpecifiedTradeSettlementHeaderMonetarySummation",
  );

  const guideline =
    text(
      child(
        child(root, "ExchangedDocumentContext"),
        "GuidelineSpecifiedDocumentContextParameter",
      ),
      "ID",
    ) ?? "";

  const lines = children(transaction, "IncludedSupplyChainTradeLineItem")
    .filter(counts)
    .map(lineTree);

  if (lines.length === 0) {
    throw new TypeError(
      `${READER}: the document has no lines; a MINIMUM or BASIC WL document is no full invoice (${guideline})`,
    );
  }

  const adjustments = [
    ...children(settlement, "SpecifiedTradeAllowanceCharge").map(allowanceTree),
    ...children(settlement, "SpecifiedLogisticsServiceCharge").map(
      logisticsTree,
    ),
  ];

  requireTotal(lines, adjustments, text(totals, "TaxBasisTotalAmount"));

  const currency = text(settlement, "InvoiceCurrencyCode");

  // BT-110 is in the invoice currency; BT-111 repeats it in another. A
  // document without VAT may state neither.
  const taxes = children(totals, "TaxTotalAmount");

  const tax =
    taxes.length === 0
      ? (text(totals, "TaxTotalAmount") ?? "0")
      : textOf(
          taxes.find(
            (entry) => (textOf(entry["@currencyID"]) ?? currency) === currency,
          ),
        );

  return {
    guideline,
    ...billFrom(
      node({
        ID: text(document, "ID"),
        IssueDate: dateOf(document, "IssueDateTime"),
        DueDate: dateOf(terms, "DueDateDateTime"),
        InvoiceTypeCode: CREDIT_NOTES.has(text(document, "TypeCode") ?? "")
          ? "381"
          : "380",
        Note: text(child(document, "IncludedNote"), "Content"),
        DocumentCurrencyCode: currency,
        OrderReference: node({
          ID: text(
            child(agreement, "BuyerOrderReferencedDocument"),
            "IssuerAssignedID",
          ),
        }),
        BillingReference: node({
          InvoiceDocumentReference: node({
            ID: text(
              child(settlement, "InvoiceReferencedDocument"),
              "IssuerAssignedID",
            ),
          }),
        }),
        AccountingSupplierParty: partyTree(
          child(agreement, "SellerTradeParty"),
        ),
        AccountingCustomerParty: partyTree(child(agreement, "BuyerTradeParty")),
        AllowanceCharge: adjustments,
        TaxTotal: node({ TaxAmount: tax }),
        LegalMonetaryTotal: node({
          PayableAmount: text(totals, "DuePayableAmount"),
        }),
        InvoiceLine: lines,
      }),
      false,
      READER,
    ),
  };
}
