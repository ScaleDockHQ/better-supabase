import type { Child, XmlParserModule } from "../core/xml.ts";
import type { EInvoiceMailParty, EInvoiceParty } from "./party.ts";
import type { Tree } from "./ubl-tree.ts";
import type { UblOptions, UblSource } from "./ubl.ts";

import { el, parseXml } from "../core/xml.ts";
import { EN16931_CUSTOMIZATION } from "./profiles.ts";
import { attribute, child, children, text } from "./ubl-tree.ts";
import { toUbl } from "./ubl.ts";

/**
 * The Factur-X profiles with every term of EN 16931. `EXTENDED` may carry more
 * than the core; `toCii` writes the same terms in both, and in `EXTENDED` also
 * the VAT exemption reason of each line.
 */
export type CiiProfile = "EN16931" | "EXTENDED";

/** The specification identifier (BT-24) of each profile. */
export const CII_GUIDELINES: Readonly<Record<CiiProfile, string>> = {
  EN16931: EN16931_CUSTOMIZATION,
  EXTENDED: `${EN16931_CUSTOMIZATION}#conformant#urn:factur-x.eu:1p0:extended`,
};

/** An invoice in the UN/CEFACT Cross Industry Invoice syntax. */
export interface CiiDocument {
  readonly type: "CrossIndustryInvoice";
  /** The document number (BT-1). */
  readonly id: string;
  readonly profile: CiiProfile;
  readonly xml: string;
}

/** What `toUbl` takes, with parties that may have no participant id. */
export interface CiiOptions extends Omit<
  UblOptions,
  "profile" | "seller" | "buyer"
> {
  /** The Factur-X profile the document names. Default `EN16931`. */
  readonly profile?: CiiProfile;
  readonly seller: EInvoiceMailParty;
  readonly buyer: EInvoiceMailParty;
  /** The `fast-xml-parser` module, instead of loading it on first use. */
  readonly xmlParser?: XmlParserModule;
}

const CEFACT = "urn:un:unece:uncefact:data:standard:";

/** `2026-12-01` as the `102` format of UNTDID 2379. */
const dateOf = (name: string, value: string | undefined): string =>
  el(name, [
    el("udt:DateTimeString", value?.replaceAll("-", ""), { format: "102" }),
  ]);

const idOf = (tree: Tree | undefined, key: string): string | undefined =>
  text(child(tree, key), "ID");

const addressOf = (address: Tree | undefined): string =>
  el("ram:PostalTradeAddress", [
    el("ram:PostcodeCode", text(address, "PostalZone")),
    el("ram:LineOne", text(address, "StreetName")),
    el("ram:LineTwo", text(address, "AdditionalStreetName")),
    el("ram:CityName", text(address, "CityName")),
    el("ram:CountryID", text(child(address, "Country"), "IdentificationCode")),
    el("ram:CountrySubDivisionName", text(address, "CountrySubentity")),
  ]);

/** The seller (BG-4) or the buyer (BG-7). */
function partyOf(name: string, party: Tree | undefined): string {
  const legal = child(party, "PartyLegalEntity");
  const legalName = text(legal, "RegistrationName");
  const tradingName = idText(child(party, "PartyName"));
  const contact = child(party, "Contact");

  return el(name, [
    el("ram:Name", legalName),
    el("ram:SpecifiedLegalOrganization", [
      el("ram:ID", text(legal, "CompanyID"), {
        schemeID: attribute(legal, "CompanyID", "schemeID"),
      }),
      el(
        "ram:TradingBusinessName",
        tradingName === legalName ? undefined : tradingName,
      ),
    ]),
    el("ram:DefinedTradeContact", [
      el("ram:PersonName", text(contact, "Name")),
      el("ram:TelephoneUniversalCommunication", [
        el("ram:CompleteNumber", text(contact, "Telephone")),
      ]),
      el("ram:EmailURIUniversalCommunication", [
        el("ram:URIID", text(contact, "ElectronicMail")),
      ]),
    ]),
    addressOf(child(party, "PostalAddress")),
    el("ram:URIUniversalCommunication", [
      el("ram:URIID", text(party, "EndpointID"), {
        schemeID: attribute(party, "EndpointID", "schemeID"),
      }),
    ]),
    el("ram:SpecifiedTaxRegistration", [
      el("ram:ID", text(child(party, "PartyTaxScheme"), "CompanyID"), {
        schemeID: "VA",
      }),
    ]),
  ]);
}

const idText = (tree: Tree | undefined): string | undefined =>
  text(tree, "Name");

/** Who is paid when it is not the seller (BG-10). */
function payeeOf(payee: Tree | undefined): string {
  const identification = child(payee, "PartyIdentification");
  const scheme = attribute(identification, "ID", "schemeID");
  const legal = child(payee, "PartyLegalEntity");

  return el("ram:PayeeTradeParty", [
    el(
      scheme === undefined ? "ram:ID" : "ram:GlobalID",
      idOf(payee, "PartyIdentification"),
      { schemeID: scheme },
    ),
    el("ram:Name", idText(child(payee, "PartyName"))),
    el("ram:SpecifiedLegalOrganization", [
      el("ram:ID", text(legal, "CompanyID"), {
        schemeID: attribute(legal, "CompanyID", "schemeID"),
      }),
    ]),
  ]);
}

/** A VAT category, with the amounts of a breakdown when it has them. */
const taxOf = (
  name: string,
  category: Tree | undefined,
  amounts: {
    readonly tax?: string | undefined;
    readonly basis?: string | undefined;
  } = {},
): string =>
  category === undefined
    ? ""
    : el(name, [
        el("ram:CalculatedAmount", amounts.tax),
        el("ram:TypeCode", "VAT"),
        el("ram:ExemptionReason", text(category, "TaxExemptionReason")),
        el("ram:BasisAmount", amounts.basis),
        el("ram:CategoryCode", text(category, "ID")),
        el("ram:ExemptionReasonCode", text(category, "TaxExemptionReasonCode")),
        el("ram:RateApplicablePercent", text(category, "Percent")),
      ]);

/**
 * The VAT category of each line and discount as the profile states it. EXTENDED
 * also wants the exemption reason of the breakdown on them (BR-FXEXT-AE-08rev
 * and its siblings); the European core has it in the breakdown only.
 */
type CategoryOf = (category: Tree | undefined) => Tree | undefined;

function categoriesOf(root: Tree, profile: CiiProfile): CategoryOf {
  if (profile === "EN16931") {
    return (category) => category;
  }

  const key = (category: Tree | undefined): string =>
    `${text(category, "ID") ?? ""}:${text(category, "Percent") ?? ""}`;

  const stated = new Map(
    children(child(root, "TaxTotal"), "TaxSubtotal").map((group) => {
      const category = child(group, "TaxCategory");

      return [key(category), category];
    }),
  );

  return (category) => stated.get(key(category)) ?? category;
}

const allowanceOf = (part: Tree, categoryOf: CategoryOf): string =>
  el("ram:SpecifiedTradeAllowanceCharge", [
    el("ram:ChargeIndicator", [
      el("udt:Indicator", text(part, "ChargeIndicator")),
    ]),
    el("ram:CalculationPercent", text(part, "MultiplierFactorNumeric")),
    el("ram:BasisAmount", text(part, "BaseAmount")),
    el("ram:ActualAmount", text(part, "Amount")),
    el("ram:ReasonCode", text(part, "AllowanceChargeReasonCode")),
    el("ram:Reason", text(part, "AllowanceChargeReason")),
    taxOf("ram:CategoryTradeTax", categoryOf(child(part, "TaxCategory"))),
  ]);

function lineOf(line: Tree, categoryOf: CategoryOf): string {
  const item = child(line, "Item");

  const quantity =
    "InvoicedQuantity" in line ? "InvoicedQuantity" : "CreditedQuantity";

  return el("ram:IncludedSupplyChainTradeLineItem", [
    el("ram:AssociatedDocumentLineDocument", [
      el("ram:LineID", text(line, "ID")),
    ]),
    el("ram:SpecifiedTradeProduct", [
      el("ram:Name", text(item, "Name")),
      el("ram:Description", text(item, "Description")),
    ]),
    el("ram:SpecifiedLineTradeAgreement", [
      el("ram:NetPriceProductTradePrice", [
        el("ram:ChargeAmount", text(child(line, "Price"), "PriceAmount")),
        el("ram:BasisQuantity", text(child(line, "Price"), "BaseQuantity"), {
          unitCode: attribute(child(line, "Price"), "BaseQuantity", "unitCode"),
        }),
      ]),
    ]),
    el("ram:SpecifiedLineTradeDelivery", [
      el("ram:BilledQuantity", text(line, quantity), {
        unitCode: attribute(line, quantity, "unitCode"),
      }),
    ]),
    el("ram:SpecifiedLineTradeSettlement", [
      taxOf(
        "ram:ApplicableTradeTax",
        categoryOf(child(item, "ClassifiedTaxCategory")),
      ),
      ...children(line, "AllowanceCharge").map((part) =>
        allowanceOf(part, categoryOf),
      ),
      el("ram:SpecifiedTradeSettlementLineMonetarySummation", [
        el("ram:LineTotalAmount", text(line, "LineExtensionAmount")),
      ]),
    ]),
  ]);
}

/** A supporting document (BG-24); UNTDID 1001 calls it `916`. */
function attachmentOf(reference: Tree): string {
  const file = child(reference, "Attachment");

  return el("ram:AdditionalReferencedDocument", [
    el("ram:IssuerAssignedID", text(reference, "ID")),
    el("ram:URIID", text(child(file, "ExternalReference"), "URI")),
    el("ram:TypeCode", "916"),
    el("ram:Name", text(reference, "DocumentDescription")),
    el(
      "ram:AttachmentBinaryObject",
      text(file, "EmbeddedDocumentBinaryObject"),
      {
        mimeCode: attribute(file, "EmbeddedDocumentBinaryObject", "mimeCode"),
        filename: attribute(file, "EmbeddedDocumentBinaryObject", "filename"),
      },
    ),
  ]);
}

const referenceOf = (name: string, id: string | undefined): string =>
  el(name, [el("ram:IssuerAssignedID", id)]);

function agreementOf(root: Tree): string {
  return el("ram:ApplicableHeaderTradeAgreement", [
    el("ram:BuyerReference", text(root, "BuyerReference")),
    partyOf(
      "ram:SellerTradeParty",
      child(child(root, "AccountingSupplierParty"), "Party"),
    ),
    partyOf(
      "ram:BuyerTradeParty",
      child(child(root, "AccountingCustomerParty"), "Party"),
    ),
    referenceOf(
      "ram:BuyerOrderReferencedDocument",
      idOf(root, "OrderReference"),
    ),
    ...children(root, "AdditionalDocumentReference").map(attachmentOf),
  ]);
}

function deliveryOf(delivery: Tree | undefined): string {
  const location = child(child(delivery, "DeliveryLocation"), "Address");

  return el("ram:ApplicableHeaderTradeDelivery", [
    el("ram:ShipToTradeParty", [
      el(
        "ram:Name",
        idText(child(child(delivery, "DeliveryParty"), "PartyName")),
      ),
      addressOf(location),
    ]),
    el("ram:ActualDeliverySupplyChainEvent", [
      dateOf("ram:OccurrenceDateTime", text(delivery, "ActualDeliveryDate")),
    ]),
  ]);
}

function settlementOf(root: Tree, categoryOf: CategoryOf): string {
  const currency = text(root, "DocumentCurrencyCode");
  const means = child(root, "PaymentMeans");
  const account = child(means, "PayeeFinancialAccount");
  const period = child(root, "InvoicePeriod");
  const totals = child(root, "LegalMonetaryTotal");
  const taxTotal = child(root, "TaxTotal");

  return el("ram:ApplicableHeaderTradeSettlement", [
    el("ram:PaymentReference", text(means, "PaymentID")),
    el("ram:InvoiceCurrencyCode", currency),
    payeeOf(child(root, "PayeeParty")),
    el("ram:SpecifiedTradeSettlementPaymentMeans", [
      el("ram:TypeCode", text(means, "PaymentMeansCode")),
      el("ram:PayeePartyCreditorFinancialAccount", [
        el("ram:IBANID", text(account, "ID")),
        el("ram:AccountName", text(account, "Name")),
      ]),
      el("ram:PayeeSpecifiedCreditorFinancialInstitution", [
        el("ram:BICID", idOf(account, "FinancialInstitutionBranch")),
      ]),
    ]),
    ...children(taxTotal, "TaxSubtotal").map((group) =>
      taxOf("ram:ApplicableTradeTax", child(group, "TaxCategory"), {
        tax: text(group, "TaxAmount"),
        basis: text(group, "TaxableAmount"),
      }),
    ),
    el("ram:BillingSpecifiedPeriod", [
      dateOf("ram:StartDateTime", text(period, "StartDate")),
      dateOf("ram:EndDateTime", text(period, "EndDate")),
    ]),
    ...children(root, "AllowanceCharge").map((part) =>
      allowanceOf(part, categoryOf),
    ),
    el("ram:SpecifiedTradePaymentTerms", [
      el("ram:Description", text(child(root, "PaymentTerms"), "Note")),
      dateOf("ram:DueDateDateTime", text(root, "DueDate")),
    ]),
    el("ram:SpecifiedTradeSettlementHeaderMonetarySummation", [
      el("ram:LineTotalAmount", text(totals, "LineExtensionAmount")),
      el("ram:ChargeTotalAmount", text(totals, "ChargeTotalAmount")),
      el("ram:AllowanceTotalAmount", text(totals, "AllowanceTotalAmount")),
      el("ram:TaxBasisTotalAmount", text(totals, "TaxExclusiveAmount")),
      el("ram:TaxTotalAmount", text(taxTotal, "TaxAmount"), {
        currencyID: currency,
      }),
      el("ram:RoundingAmount", text(totals, "PayableRoundingAmount")),
      el("ram:GrandTotalAmount", text(totals, "TaxInclusiveAmount")),
      el("ram:TotalPrepaidAmount", text(totals, "PrepaidAmount")),
      el("ram:DuePayableAmount", text(totals, "PayableAmount")),
    ]),
    ...children(root, "BillingReference").map((reference) =>
      referenceOf(
        "ram:InvoiceReferencedDocument",
        idOf(reference, "InvoiceDocumentReference"),
      ),
    ),
  ]);
}

/** The party as `toUbl` takes it; an absent participant id writes no element. */
const ublParty = (party: EInvoiceMailParty): EInvoiceParty => ({
  ...party,
  endpoint: party.endpoint ?? { scheme: "", id: "" },
});

/**
 * Writes an issued invoice or credit note as a UN/CEFACT Cross Industry
 * Invoice, the XML of a Factur-X or ZUGFeRD hybrid (`embedFacturX` puts it in
 * the PDF). EN 16931 has one set of terms and two syntaxes, so this takes what
 * `toUbl` writes for the European core and binds each term to its CII element:
 * the totals, the VAT categories and the refusals are the ones of `toUbl`. A
 * party needs no participant id, and the invoice no buyer reference. Loads
 * `fast-xml-parser` on first use.
 */
export async function toCii(
  invoice: UblSource,
  options: CiiOptions,
): Promise<CiiDocument> {
  const { profile = "EN16931", seller, buyer, xmlParser, ...rest } = options;

  const document = writeUbl(invoice, {
    ...rest,
    profile: "en-16931",
    seller: ublParty(seller),
    buyer: ublParty(buyer),
  });

  const root = child(
    await parseXml(document.xml, "toCii", xmlParser),
    document.type,
  );

  if (root === undefined) {
    throw new TypeError("toCii: the invoice could not be read back");
  }

  const body = [
    el("rsm:ExchangedDocumentContext", [
      el("ram:GuidelineSpecifiedDocumentContextParameter", [
        el("ram:ID", CII_GUIDELINES[profile]),
      ]),
    ]),
    el("rsm:ExchangedDocument", [
      el("ram:ID", document.id),
      el(
        "ram:TypeCode",
        text(root, "InvoiceTypeCode") ?? text(root, "CreditNoteTypeCode"),
      ),
      dateOf("ram:IssueDateTime", text(root, "IssueDate")),
      el("ram:IncludedNote", [el("ram:Content", text(root, "Note"))]),
    ]),
    `<rsm:SupplyChainTradeTransaction>${transactionOf(root, profile).join("")}</rsm:SupplyChainTradeTransaction>`,
  ].join("");

  return {
    type: "CrossIndustryInvoice",
    id: document.id,
    profile,
    xml: `<?xml version="1.0" encoding="UTF-8"?>\n<rsm:CrossIndustryInvoice xmlns:rsm="${CEFACT}CrossIndustryInvoice:100" xmlns:ram="${CEFACT}ReusableAggregateBusinessInformationEntity:100" xmlns:udt="${CEFACT}UnqualifiedDataType:100">${body}</rsm:CrossIndustryInvoice>\n`,
  };
}

function transactionOf(root: Tree, profile: CiiProfile): Child[] {
  const categoryOf = categoriesOf(root, profile);
  const delivery = deliveryOf(child(root, "Delivery"));

  return [
    ...[
      ...children(root, "InvoiceLine"),
      ...children(root, "CreditNoteLine"),
    ].map((line) => lineOf(line, categoryOf)),
    agreementOf(root),
    // CII D16B has this element in every invoice, with or without a delivery.
    delivery === "" ? "<ram:ApplicableHeaderTradeDelivery/>" : delivery,
    settlementOf(root, categoryOf),
  ];
}

/** `toUbl`, with its refusals in the name of the function the app called. */
function writeUbl(
  invoice: UblSource,
  options: UblOptions,
): ReturnType<typeof toUbl> {
  try {
    return toUbl(invoice, options);
  } catch (cause) {
    if (cause instanceof TypeError) {
      throw new TypeError(cause.message.replace(/^toUbl:/, "toCii:"), {
        cause,
      });
    }

    throw cause;
  }
}
