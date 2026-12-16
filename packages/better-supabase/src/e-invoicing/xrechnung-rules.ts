import type { Checker, Tree } from "./ubl-tree.ts";
import type { EInvoiceRule } from "./validate.ts";

import { isIban } from "../blocks/banking/references.ts";
import { XRECHNUNG_CUSTOMIZATION, XRECHNUNG_EXTENSION } from "./profiles.ts";
import { attribute, child, children, text } from "./ubl-tree.ts";

const rule = (id: string, message: string): EInvoiceRule => ({
  id,
  ruleSet: "xrechnung",
  text: message,
});

/** The XRechnung rules `xrechnungValidator` checks, with KoSIT's ids. */
export const XRECHNUNG_RULES: readonly EInvoiceRule[] = [
  rule("BR-DE-1", "has payment instructions (BG-16)"),
  rule("BR-DE-2", "the seller has a contact (BG-6)"),
  rule("BR-DE-3", "the seller has a city"),
  rule("BR-DE-4", "the seller has a postal code"),
  rule("BR-DE-5", "the seller contact has a name"),
  rule("BR-DE-6", "the seller contact has a phone number"),
  rule("BR-DE-7", "the seller contact has an email address"),
  rule("BR-DE-8", "the buyer has a city"),
  rule("BR-DE-9", "the buyer has a postal code"),
  rule("BR-DE-10", "a delivery address has a city"),
  rule("BR-DE-11", "a delivery address has a postal code"),
  rule("BR-DE-14", "every VAT breakdown has a rate"),
  rule("BR-DE-15", "has a buyer reference (BT-10)"),
  rule(
    "BR-DE-16",
    "a document with VAT has a seller VAT id, a seller tax number or a tax representative",
  ),
  rule("BR-DE-17", "the type code is 326, 380, 384, 389, 381, 875, 876 or 877"),
  rule(
    "BR-DE-18",
    "a cash discount line in the payment terms follows the #SKONTO# syntax",
  ),
  rule("BR-DE-19", "the IBAN of a SEPA credit transfer is valid"),
  rule("BR-DE-20", "the debited IBAN of a SEPA direct debit is valid"),
  rule("BR-DE-21", "the specification identifier is an XRechnung one"),
  rule("BR-DE-22", "every attachment has its own filename"),
  rule("BR-DE-23-a", "a credit transfer (30, 58) names the account to pay"),
  rule("BR-DE-23-b", "a credit transfer (30, 58) has no card and no mandate"),
  rule("BR-DE-24-a", "a card payment (48, 54, 55) has the card"),
  rule(
    "BR-DE-24-b",
    "a card payment (48, 54, 55) has no credit transfer and no mandate",
  ),
  rule("BR-DE-25-a", "a direct debit (59) has a mandate"),
  rule("BR-DE-25-b", "a direct debit (59) has no credit transfer and no card"),
  rule(
    "BR-DE-26",
    "a corrected invoice (384) references the invoice it corrects",
  ),
  rule("BR-DE-27", "the seller's phone number has at least three digits"),
  rule("BR-DE-28", "the seller's email address is an address"),
  rule("BR-DE-30", "a direct debit has the creditor identifier (BT-90)"),
  rule("BR-DE-31", "a direct debit has the debited account (BT-91)"),
  rule("BR-TMP-2", "an external document location is an absolute URL"),
];

/**
 * The Peppol rules KoSIT copies into the XRechnung Schematron, of the ones
 * `checkPeppol` knows. The others (a buyer or an order reference, one currency)
 * don't apply, or XRechnung has a stricter rule of its own.
 */
export const XRECHNUNG_PEPPOL_RULES: ReadonlySet<string> = new Set([
  "PEPPOL-EN16931-R001",
  "PEPPOL-EN16931-R008",
  "PEPPOL-EN16931-R010",
  "PEPPOL-EN16931-R020",
  "PEPPOL-EN16931-R053",
  "PEPPOL-EN16931-R120",
  "PEPPOL-EN16931-R121",
]);

const TYPE_CODES = new Set([
  "326",
  "380",
  "384",
  "389",
  "381",
  "875",
  "876",
  "877",
]);

const TAXED = new Set(["S", "Z", "E", "AE", "K", "G", "L", "M"]);

const SKONTO =
  /^#SKONTO#TAGE=\d+#PROZENT=\d+\.\d{2}(?:#BASISBETRAG=-?\d+\.\d{2})?#$/;

const EMAIL = /^[^@\s]+@(?:[^@.\s]+\.)+[^@.\s]+$/;
const ABSOLUTE_URL = /^[a-zA-Z][a-zA-Z0-9+.-]+:/;

/** The identifiers BR-DE-21 accepts: the CIUS, its extension and its CVD set. */
const CUSTOMIZATIONS = new Set([
  XRECHNUNG_CUSTOMIZATION,
  XRECHNUNG_EXTENSION,
  `${XRECHNUNG_CUSTOMIZATION}#compliant#urn:xeinkauf.de:kosit:xrechnung:cvd_0.9`,
]);

/**
 * A `#` line of the payment terms is a cash discount and follows the fixed
 * syntax. KoSIT also wants a line break after the last one, which the parser
 * trims; `toUbl` writes it.
 */
const skontoValid = (terms: string): boolean =>
  terms
    .split(/\r?\n/)
    .map((line) => line.trim())
    .every((line) => !line.startsWith("#") || SKONTO.test(line));

function checkParties(root: Tree, check: Checker): void {
  const supplier = child(child(root, "AccountingSupplierParty"), "Party");
  const customer = child(child(root, "AccountingCustomerParty"), "Party");
  const contact = child(supplier, "Contact");

  if (contact === undefined) {
    check.fatal("BR-DE-2");
  } else {
    const phone = text(contact, "Telephone");
    const email = text(contact, "ElectronicMail");

    if (text(contact, "Name") === undefined) {
      check.fatal("BR-DE-5");
    }

    if (phone === undefined) {
      check.fatal("BR-DE-6");
    } else if (phone.replaceAll(/\D/g, "").length < 3) {
      check.warning("BR-DE-27", phone);
    }

    if (email === undefined) {
      check.fatal("BR-DE-7");
    } else if (!EMAIL.test(email)) {
      check.warning("BR-DE-28", email);
    }
  }

  const addresses: readonly (readonly [Tree | undefined, string, string])[] = [
    [child(supplier, "PostalAddress"), "BR-DE-3", "BR-DE-4"],
    [child(customer, "PostalAddress"), "BR-DE-8", "BR-DE-9"],
    ...children(root, "Delivery").map(
      (delivery) =>
        [
          child(child(delivery, "DeliveryLocation"), "Address"),
          "BR-DE-10",
          "BR-DE-11",
        ] as const,
    ),
  ];

  for (const [address, city, postalCode] of addresses) {
    if (address === undefined) {
      continue;
    }

    if (text(address, "CityName") === undefined) {
      check.fatal(city);
    }

    if (text(address, "PostalZone") === undefined) {
      check.fatal(postalCode);
    }
  }
}

function checkPayment(root: Tree, check: Checker): void {
  const means = children(root, "PaymentMeans");

  if (means.length === 0) {
    check.fatal("BR-DE-1");
  }

  for (const item of means) {
    const code = text(item, "PaymentMeansCode") ?? "";
    const account = child(item, "PayeeFinancialAccount");
    const card = child(item, "CardAccount");
    const mandate = child(item, "PaymentMandate");

    switch (code) {
      case "30":
      case "58": {
        if (account === undefined) {
          check.fatal("BR-DE-23-a");
        }

        if (card !== undefined || mandate !== undefined) {
          check.fatal("BR-DE-23-b");
        }

        if (code === "58" && !isIban(text(account, "ID") ?? "")) {
          check.warning("BR-DE-19", text(account, "ID"));
        }

        break;
      }

      case "48":
      case "54":
      case "55": {
        if (card === undefined) {
          check.fatal("BR-DE-24-a");
        }

        if (account !== undefined || mandate !== undefined) {
          check.fatal("BR-DE-24-b");
        }

        break;
      }

      case "59": {
        const debited = text(child(mandate, "PayerFinancialAccount"), "ID");

        if (mandate === undefined) {
          check.fatal("BR-DE-25-a");
        }

        if (account !== undefined || card !== undefined) {
          check.fatal("BR-DE-25-b");
        }

        if (!isIban(debited ?? "")) {
          check.warning("BR-DE-20", debited);
        }

        break;
      }

      default: {
        break;
      }
    }
  }

  const mandates = means.flatMap((item) => children(item, "PaymentMandate"));

  if (mandates.length > 0) {
    const creditor = [
      child(child(root, "AccountingSupplierParty"), "Party"),
      child(root, "PayeeParty"),
    ]
      .flatMap((party) => children(party, "PartyIdentification"))
      .some((id) => attribute(id, "ID", "schemeID") === "SEPA");

    if (!creditor) {
      check.fatal("BR-DE-30");
    }

    if (
      !mandates.some(
        (mandate) =>
          text(child(mandate, "PayerFinancialAccount"), "ID") !== undefined,
      )
    ) {
      check.fatal("BR-DE-31");
    }
  }

  const terms = text(child(root, "PaymentTerms"), "Note");

  if (terms !== undefined && !skontoValid(terms)) {
    check.fatal("BR-DE-18");
  }
}

function checkTax(root: Tree, credit: boolean, check: Checker): void {
  const categories = [
    ...children(root, "TaxTotal").flatMap((total) =>
      children(total, "TaxSubtotal").map((item) => child(item, "TaxCategory")),
    ),
    ...children(root, "AllowanceCharge").map((item) =>
      child(item, "TaxCategory"),
    ),
    ...children(root, credit ? "CreditNoteLine" : "InvoiceLine").map((line) =>
      child(child(line, "Item"), "ClassifiedTaxCategory"),
    ),
  ];

  const supplier = child(child(root, "AccountingSupplierParty"), "Party");

  const registered =
    child(root, "TaxRepresentativeParty") !== undefined ||
    children(supplier, "PartyTaxScheme").some(
      (scheme) => text(scheme, "CompanyID") !== undefined,
    );

  if (
    !registered &&
    categories.some((item) => TAXED.has(text(item, "ID") ?? ""))
  ) {
    check.fatal("BR-DE-16");
  }

  for (const total of children(root, "TaxTotal")) {
    for (const subtotal of children(total, "TaxSubtotal")) {
      const category = child(subtotal, "TaxCategory");

      if (text(category, "Percent") === undefined) {
        check.fatal("BR-DE-14", `category ${text(category, "ID") ?? "?"}`);
      }
    }
  }
}

/** Checks the `BR-DE` rules of XRechnung 3.0 over a parsed UBL document. */
export function checkXrechnung(
  root: Tree,
  credit: boolean,
  check: Checker,
): void {
  const customization = text(root, "CustomizationID");

  const typeCode = text(
    root,
    credit ? "CreditNoteTypeCode" : "InvoiceTypeCode",
  );

  if (customization === undefined || !CUSTOMIZATIONS.has(customization)) {
    check.warning("BR-DE-21", customization ?? "none");
  }

  if (typeCode === undefined || !TYPE_CODES.has(typeCode)) {
    check.warning("BR-DE-17", typeCode ?? "none");
  }

  if (text(root, "BuyerReference") === undefined) {
    check.fatal("BR-DE-15");
  }

  if (
    typeCode === "384" &&
    child(child(root, "BillingReference"), "InvoiceDocumentReference") ===
      undefined
  ) {
    check.warning("BR-DE-26");
  }

  const attachments = children(root, "AdditionalDocumentReference").map(
    (item) => child(item, "Attachment"),
  );

  const filenames = attachments
    .map((item) => attribute(item, "EmbeddedDocumentBinaryObject", "filename"))
    .filter((name) => name !== undefined);

  if (new Set(filenames).size !== filenames.length) {
    check.fatal("BR-DE-22");
  }

  for (const item of attachments) {
    const external = child(item, "ExternalReference");

    if (
      external !== undefined &&
      !ABSOLUTE_URL.test(text(external, "URI") ?? "")
    ) {
      check.fatal("BR-TMP-2", text(external, "URI"));
    }
  }

  checkParties(root, check);
  checkPayment(root, check);
  checkTax(root, credit, check);
}
