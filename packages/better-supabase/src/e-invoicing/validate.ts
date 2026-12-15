import type { XmlParserModule } from "../core/xml.ts";
import type {
  EInvoiceChannel,
  EInvoiceContext,
  EInvoiceDocument,
} from "./channel.ts";
import type { Checker, Tree } from "./ubl-tree.ts";

import { isRecord, portOf } from "../core/block-helpers.ts";
import { getXmlParser } from "../core/xml.ts";
import {
  NLCIUS_CUSTOMIZATION,
  PEPPOL_BIS_CUSTOMIZATION,
  XRECHNUNG_CUSTOMIZATION,
  XRECHNUNG_EXTENSION,
} from "./profiles.ts";
import {
  abs,
  attribute,
  child,
  children,
  decimalOf,
  roundCents,
  SCALE,
  show,
  sum,
  text,
  textOf,
} from "./ubl-tree.ts";
import {
  checkCategories,
  checkDecimals,
  checkPeppolDocument,
  DECIMAL_RULE_TEXTS,
  VAT_CATEGORY_RULES,
} from "./validate-rules.ts";
import {
  checkXrechnung,
  XRECHNUNG_PEPPOL_RULES,
  XRECHNUNG_RULES,
} from "./xrechnung-rules.ts";

export { decimalOf } from "./ubl-tree.ts";

/**
 * A set of business rules: the EN 16931 core rules (`BR-*`, `BR-CO-*`), the
 * Peppol BIS Billing 3.0 rules (`PEPPOL-EN16931-*`) and the Dutch rules both
 * the BIS 3.0 and the NLCIUS (SI-UBL 2.0) artefacts apply to a supplier in the
 * Netherlands (`NL-R-*`). `xrechnung` is the German XRechnung 3.0 (`BR-DE-*`),
 * with the Peppol rules KoSIT copies into it.
 */
export type EInvoiceRuleSet =
  | "en16931"
  | "peppol-bis-3"
  | "nlcius"
  | "xrechnung";

/** One finding of a validator. */
export interface EInvoiceAssertion {
  /** The official rule id, such as `BR-CO-10` or `PEPPOL-EN16931-R010`. */
  readonly rule: string;
  /** `fatal` stops the document; a `warning` doesn't. */
  readonly flag: "fatal" | "warning";
  readonly message: string;
  /** The rule set, or `access-point` for a finding the channel reported. */
  readonly source: EInvoiceRuleSet | "access-point" | "xml";
}

/** What a validator found. */
export interface EInvoiceValidation {
  /** No `fatal` assertion. */
  readonly valid: boolean;
  readonly assertions: readonly EInvoiceAssertion[];
  /** Which validator ran, such as `core-rules` or `econnect`. */
  readonly validator: string;
}

/**
 * Checks a rendered e-invoice before it is sent. Versioned: a breaking change
 * ships a new `apiVersion`. `coreRulesValidator` runs offline;
 * `channelValidator` asks the access point.
 */
export interface EInvoiceValidator {
  readonly apiVersion: 1;
  readonly key: string;
  validate(
    document: EInvoiceDocument,
    context?: EInvoiceContext,
  ): Promise<EInvoiceValidation>;
}

/** Checks a validator's contract version before the app uses it. */
export function eInvoiceValidatorOf(
  validator: EInvoiceValidator,
): EInvoiceValidator {
  portOf(
    `e-invoice validator "${validator.key}"`,
    "e-invoice validator",
    validator,
  );

  return validator;
}

/** One rule `coreRulesValidator` checks, as the docs list them. */
export interface EInvoiceRule {
  readonly id: string;
  readonly ruleSet: EInvoiceRuleSet;
  readonly text: string;
}

/**
 * The rules `coreRulesValidator` and `xrechnungValidator` check: a subset of
 * the official artefacts, which have many more (code lists, every cardinality).
 * The access point's validator stays the authority (ADR 1337).
 */
export const E_INVOICE_RULES: readonly EInvoiceRule[] = [
  { id: "BR-01", ruleSet: "en16931", text: "has a specification identifier" },
  { id: "BR-02", ruleSet: "en16931", text: "has an invoice number" },
  { id: "BR-03", ruleSet: "en16931", text: "has an issue date" },
  { id: "BR-04", ruleSet: "en16931", text: "has a type code" },
  { id: "BR-05", ruleSet: "en16931", text: "has a currency code" },
  { id: "BR-06", ruleSet: "en16931", text: "the seller has a legal name" },
  { id: "BR-07", ruleSet: "en16931", text: "the buyer has a legal name" },
  { id: "BR-08", ruleSet: "en16931", text: "the seller has a postal address" },
  { id: "BR-09", ruleSet: "en16931", text: "the seller has a country code" },
  { id: "BR-10", ruleSet: "en16931", text: "the buyer has a postal address" },
  { id: "BR-11", ruleSet: "en16931", text: "the buyer has a country code" },
  { id: "BR-12", ruleSet: "en16931", text: "has the sum of line net amounts" },
  { id: "BR-13", ruleSet: "en16931", text: "has the total without VAT" },
  { id: "BR-14", ruleSet: "en16931", text: "has the total with VAT" },
  { id: "BR-15", ruleSet: "en16931", text: "has the amount due" },
  { id: "BR-16", ruleSet: "en16931", text: "has at least one line" },
  { id: "BR-21", ruleSet: "en16931", text: "each line has an id" },
  { id: "BR-22", ruleSet: "en16931", text: "each line has a quantity" },
  { id: "BR-23", ruleSet: "en16931", text: "each quantity has a unit" },
  { id: "BR-24", ruleSet: "en16931", text: "each line has a net amount" },
  { id: "BR-25", ruleSet: "en16931", text: "each item has a name" },
  { id: "BR-26", ruleSet: "en16931", text: "each line has a net price" },
  { id: "BR-27", ruleSet: "en16931", text: "no net price is negative" },
  {
    id: "BR-CO-10",
    ruleSet: "en16931",
    text: "the sum of line net amounts equals the line net amounts",
  },
  {
    id: "BR-CO-11",
    ruleSet: "en16931",
    text: "the allowance total equals the document allowances",
  },
  {
    id: "BR-CO-12",
    ruleSet: "en16931",
    text: "the charge total equals the document charges",
  },
  {
    id: "BR-CO-13",
    ruleSet: "en16931",
    text: "the total without VAT is the line total minus allowances plus charges",
  },
  {
    id: "BR-CO-14",
    ruleSet: "en16931",
    text: "the VAT total is the sum of the VAT breakdown",
  },
  {
    id: "BR-CO-15",
    ruleSet: "en16931",
    text: "the total with VAT is the total without VAT plus the VAT total",
  },
  {
    id: "BR-CO-16",
    ruleSet: "en16931",
    text: "the amount due is the total with VAT minus prepaid plus rounding",
  },
  {
    id: "BR-CO-17",
    ruleSet: "en16931",
    text: "each VAT amount is less than 1.00 from its taxable amount times its rate",
  },
  {
    id: "BR-CO-18",
    ruleSet: "en16931",
    text: "has at least one VAT breakdown",
  },
  {
    id: "BR-CO-25",
    ruleSet: "en16931",
    text: "a positive amount due has a due date or payment terms",
  },
  ...VAT_CATEGORY_RULES,
  ...DECIMAL_RULE_TEXTS,
  {
    id: "PEPPOL-EN16931-R001",
    ruleSet: "peppol-bis-3",
    text: "has a business process (ProfileID)",
  },
  {
    id: "PEPPOL-EN16931-R003",
    ruleSet: "peppol-bis-3",
    text: "has a buyer reference or an order reference",
  },
  {
    id: "PEPPOL-EN16931-R004",
    ruleSet: "peppol-bis-3",
    text: "the specification identifier is the BIS Billing 3.0 one",
  },
  {
    id: "PEPPOL-EN16931-R008",
    ruleSet: "peppol-bis-3",
    text: "has no empty elements",
  },
  {
    id: "PEPPOL-EN16931-R010",
    ruleSet: "peppol-bis-3",
    text: "the buyer has an electronic address",
  },
  {
    id: "PEPPOL-EN16931-R020",
    ruleSet: "peppol-bis-3",
    text: "the seller has an electronic address",
  },
  {
    id: "PEPPOL-EN16931-R051",
    ruleSet: "peppol-bis-3",
    text: "every currencyID is the document currency, except the VAT total in the tax currency",
  },
  {
    id: "PEPPOL-EN16931-R053",
    ruleSet: "peppol-bis-3",
    text: "has exactly one tax total with tax subtotals",
  },
  {
    id: "PEPPOL-EN16931-R120",
    ruleSet: "peppol-bis-3",
    text: "each line net amount is quantity times price per base quantity, plus charges, minus allowances (within 0.02)",
  },
  {
    id: "PEPPOL-EN16931-R121",
    ruleSet: "peppol-bis-3",
    text: "each base quantity is positive",
  },
  {
    id: "PEPPOL-EN16931-F001",
    ruleSet: "peppol-bis-3",
    text: "every date is formatted YYYY-MM-DD",
  },
  {
    id: "NL-R-001",
    ruleSet: "nlcius",
    text: "a Dutch supplier's credit note references the invoice",
  },
  {
    id: "NL-R-002",
    ruleSet: "nlcius",
    text: "a Dutch supplier's address has a street, a city and a postal code",
  },
  {
    id: "NL-R-003",
    ruleSet: "nlcius",
    text: "a Dutch supplier's legal entity id is a KVK (0106) or OIN (0190) number",
  },
  {
    id: "NL-R-004",
    ruleSet: "nlcius",
    text: "a Dutch customer's address has a street, a city and a postal code",
  },
  {
    id: "NL-R-005",
    ruleSet: "nlcius",
    text: "a Dutch customer's legal entity id is a KVK (0106) or OIN (0190) number",
  },
  {
    id: "NL-R-008",
    ruleSet: "nlcius",
    text: "a Dutch supplier's payment means code is 30, 48, 49, 57, 58 or 59",
  },
  {
    id: "NL-R-009",
    ruleSet: "nlcius",
    text: "a line order reference needs a document order reference",
  },
  ...XRECHNUNG_RULES,
];

const RULE_TEXT: ReadonlyMap<string, EInvoiceRule> = new Map(
  E_INVOICE_RULES.map((rule) => [rule.id, rule]),
);

/** Whether an element or any element under it is empty. */
function hasEmptyElement(tree: unknown): boolean {
  if (Array.isArray(tree)) {
    return tree.some(hasEmptyElement);
  }

  if (typeof tree === "string") {
    return tree.trim() === "";
  }

  if (!isRecord(tree)) {
    return false;
  }

  const keys = Object.keys(tree).filter((key) => !key.startsWith("@"));

  if (keys.length === 0) {
    return true;
  }

  return keys.some((key) =>
    key === "#text"
      ? textOf(tree[key]) === undefined
      : hasEmptyElement(tree[key]),
  );
}

function checkCore(root: Tree, credit: boolean, check: Checker): void {
  const requireValue = (rule: string, present: unknown): void => {
    if (present === undefined) {
      check.fatal(rule);
    }
  };

  requireValue("BR-01", text(root, "CustomizationID"));
  requireValue("BR-02", text(root, "ID"));
  requireValue("BR-03", text(root, "IssueDate"));
  requireValue(
    "BR-04",
    text(root, credit ? "CreditNoteTypeCode" : "InvoiceTypeCode"),
  );
  requireValue("BR-05", text(root, "DocumentCurrencyCode"));

  for (const [role, name, address, country] of [
    ["AccountingSupplierParty", "BR-06", "BR-08", "BR-09"],
    ["AccountingCustomerParty", "BR-07", "BR-10", "BR-11"],
  ] as const) {
    const party = child(child(root, role), "Party");
    const postal = child(party, "PostalAddress");

    requireValue(
      name,
      text(child(party, "PartyLegalEntity"), "RegistrationName"),
    );
    requireValue(address, postal);
    requireValue(country, text(child(postal, "Country"), "IdentificationCode"));
  }

  const totals = child(root, "LegalMonetaryTotal");
  const lineTotal = decimalOf(text(totals, "LineExtensionAmount"));
  const exclusive = decimalOf(text(totals, "TaxExclusiveAmount"));
  const inclusive = decimalOf(text(totals, "TaxInclusiveAmount"));
  const payable = decimalOf(text(totals, "PayableAmount"));

  requireValue("BR-12", lineTotal);
  requireValue("BR-13", exclusive);
  requireValue("BR-14", inclusive);
  requireValue("BR-15", payable);

  const lines = children(root, credit ? "CreditNoteLine" : "InvoiceLine");

  if (lines.length === 0) {
    check.fatal("BR-16");
  }

  const lineAmounts: bigint[] = [];

  for (const [index, line] of lines.entries()) {
    const at = `line ${text(line, "ID") ?? index + 1}`;
    const quantityKey = credit ? "CreditedQuantity" : "InvoicedQuantity";
    const net = decimalOf(text(line, "LineExtensionAmount"));
    const price = decimalOf(text(child(line, "Price"), "PriceAmount"));

    if (text(line, "ID") === undefined) {
      check.fatal("BR-21", at);
    }

    if (text(line, quantityKey) === undefined) {
      check.fatal("BR-22", at);
    } else if (attribute(line, quantityKey, "unitCode") === undefined) {
      check.fatal("BR-23", at);
    }

    if (net === undefined) {
      check.fatal("BR-24", at);
    } else {
      lineAmounts.push(net);
    }

    if (text(child(line, "Item"), "Name") === undefined) {
      check.fatal("BR-25", at);
    }

    if (price === undefined) {
      check.fatal("BR-26", at);
    } else if (price < 0n) {
      check.fatal("BR-27", at);
    }
  }

  if (
    lineTotal !== undefined &&
    lineAmounts.length === lines.length &&
    sum(lineAmounts) !== lineTotal
  ) {
    check.fatal(
      "BR-CO-10",
      `${show(lineTotal)} is not the sum of the lines, ${show(sum(lineAmounts))}`,
    );
  }

  const parts = children(root, "AllowanceCharge");

  const partSum = (charge: boolean): bigint =>
    sum(
      parts
        .filter((part) => (text(part, "ChargeIndicator") === "true") === charge)
        .map((part) => decimalOf(text(part, "Amount")) ?? 0n),
    );

  const allowances = partSum(false);
  const charges = partSum(true);
  const allowanceTotal = decimalOf(text(totals, "AllowanceTotalAmount"));
  const chargeTotal = decimalOf(text(totals, "ChargeTotalAmount"));

  if ((allowanceTotal ?? 0n) !== allowances) {
    check.fatal(
      "BR-CO-11",
      `${show(allowanceTotal ?? 0n)} against ${show(allowances)}`,
    );
  }

  if ((chargeTotal ?? 0n) !== charges) {
    check.fatal(
      "BR-CO-12",
      `${show(chargeTotal ?? 0n)} against ${show(charges)}`,
    );
  }

  if (
    lineTotal !== undefined &&
    exclusive !== undefined &&
    exclusive !== lineTotal - (allowanceTotal ?? 0n) + (chargeTotal ?? 0n)
  ) {
    check.fatal("BR-CO-13", show(exclusive));
  }

  const currency = text(root, "DocumentCurrencyCode");

  const taxTotal = children(root, "TaxTotal").find(
    (total) => attribute(total, "TaxAmount", "currencyID") === currency,
  );

  const subtotals = children(taxTotal, "TaxSubtotal");
  const taxAmount = decimalOf(text(taxTotal, "TaxAmount"));

  if (subtotals.length === 0) {
    check.fatal("BR-CO-18");
  }

  const subtotalTaxes = subtotals.map(
    (subtotal) => decimalOf(text(subtotal, "TaxAmount")) ?? 0n,
  );

  if (taxAmount !== undefined && taxAmount !== sum(subtotalTaxes)) {
    check.fatal(
      "BR-CO-14",
      `${show(taxAmount)} against ${show(sum(subtotalTaxes))}`,
    );
  }

  for (const subtotal of subtotals) {
    const taxable = decimalOf(text(subtotal, "TaxableAmount"));
    const tax = decimalOf(text(subtotal, "TaxAmount"));
    const category = child(subtotal, "TaxCategory");
    const percent = decimalOf(text(category, "Percent"));

    if (taxable === undefined || tax === undefined || percent === undefined) {
      continue;
    }

    const expected = roundCents((taxable * percent) / (100n * SCALE));

    // The EN 16931 Schematron accepts a VAT amount less than one unit from
    // the rounded product, so per-line rounding passes (`toUbl` keeps it).
    if (abs(expected - tax) >= SCALE) {
      check.fatal(
        "BR-CO-17",
        `category ${text(category, "ID") ?? "?"}: ${show(tax)} against ${show(expected)}`,
      );
    }
  }

  if (
    exclusive !== undefined &&
    inclusive !== undefined &&
    inclusive !== exclusive + (taxAmount ?? 0n)
  ) {
    check.fatal("BR-CO-15", show(inclusive));
  }

  // The XRechnung extension lets a third party pay part of it (BR-DEX-09).
  const thirdParty = sum(
    children(root, "PrepaidPayment").map(
      (payment) => decimalOf(text(payment, "PaidAmount")) ?? 0n,
    ),
  );

  const extended = text(root, "CustomizationID") === XRECHNUNG_EXTENSION;

  const prepaid =
    (decimalOf(text(totals, "PrepaidAmount")) ?? 0n) -
    (extended ? thirdParty : 0n);

  const rounding = decimalOf(text(totals, "PayableRoundingAmount")) ?? 0n;

  if (
    inclusive !== undefined &&
    payable !== undefined &&
    payable !== inclusive - prepaid + rounding
  ) {
    check.fatal("BR-CO-16", show(payable));
  }

  if (
    payable !== undefined &&
    payable > 0n &&
    text(root, "DueDate") === undefined &&
    text(child(root, "PaymentMeans"), "PaymentDueDate") === undefined &&
    text(child(root, "PaymentTerms"), "Note") === undefined
  ) {
    check.fatal("BR-CO-25");
  }

  checkCategories(root, credit, check);
  checkDecimals(root, credit, check);
}

function checkPeppol(
  root: Tree,
  credit: boolean,
  customizations: ReadonlySet<string>,
  check: Checker,
): void {
  if (text(root, "ProfileID") === undefined) {
    check.fatal("PEPPOL-EN16931-R001");
  }

  const customization = text(root, "CustomizationID");

  if (customization === undefined || !customizations.has(customization)) {
    check.fatal("PEPPOL-EN16931-R004", customization ?? "none");
  }

  if (hasEmptyElement(root)) {
    check.fatal("PEPPOL-EN16931-R008");
  }

  checkPeppolDocument(root, check);

  for (const [role, rule] of [
    ["AccountingCustomerParty", "PEPPOL-EN16931-R010"],
    ["AccountingSupplierParty", "PEPPOL-EN16931-R020"],
  ] as const) {
    if (text(child(child(root, role), "Party"), "EndpointID") === undefined) {
      check.fatal(rule);
    }
  }

  for (const line of children(
    root,
    credit ? "CreditNoteLine" : "InvoiceLine",
  )) {
    const at = `line ${text(line, "ID") ?? "?"}`;
    const price = child(line, "Price");
    const baseText = text(price, "BaseQuantity");
    const base = baseText === undefined ? SCALE : decimalOf(baseText);

    if (base === undefined || base <= 0n) {
      check.fatal("PEPPOL-EN16931-R121", at);
      continue;
    }

    const quantity = decimalOf(
      text(line, credit ? "CreditedQuantity" : "InvoicedQuantity"),
    );

    const unit = decimalOf(text(price, "PriceAmount"));
    const net = decimalOf(text(line, "LineExtensionAmount"));

    if (quantity === undefined || unit === undefined || net === undefined) {
      continue;
    }

    let adjusted = (quantity * unit) / base;

    for (const part of children(line, "AllowanceCharge")) {
      const value = decimalOf(text(part, "Amount")) ?? 0n;

      adjusted += text(part, "ChargeIndicator") === "true" ? value : -value;
    }

    if (abs(roundCents(adjusted) - net) > (2n * SCALE) / 100n) {
      check.fatal(
        "PEPPOL-EN16931-R120",
        `${at}: ${show(net)} against ${show(roundCents(adjusted))}`,
      );
    }
  }
}

const DUTCH_LEGAL_SCHEMES = new Set(["0106", "0190"]);
const DUTCH_PAYMENT_MEANS = new Set(["30", "48", "49", "57", "58", "59"]);

function checkDutch(root: Tree, credit: boolean, check: Checker): void {
  const supplier = child(child(root, "AccountingSupplierParty"), "Party");
  const customer = child(child(root, "AccountingCustomerParty"), "Party");

  const countryOf = (party: Tree | undefined): string | undefined =>
    text(child(child(party, "PostalAddress"), "Country"), "IdentificationCode");

  if (countryOf(supplier) !== "NL") {
    return;
  }

  const typeCode = text(
    root,
    credit ? "CreditNoteTypeCode" : "InvoiceTypeCode",
  );

  if (
    (credit || typeCode === "381") &&
    text(
      child(child(root, "BillingReference"), "InvoiceDocumentReference"),
      "ID",
    ) === undefined
  ) {
    check.fatal("NL-R-001");
  }

  const fullAddress = (party: Tree | undefined): boolean => {
    const postal = child(party, "PostalAddress");

    return (
      text(postal, "StreetName") !== undefined &&
      text(postal, "CityName") !== undefined &&
      text(postal, "PostalZone") !== undefined
    );
  };

  const dutchLegalId = (party: Tree | undefined): boolean => {
    const scheme = attribute(
      child(party, "PartyLegalEntity"),
      "CompanyID",
      "schemeID",
    );

    return scheme !== undefined && DUTCH_LEGAL_SCHEMES.has(scheme);
  };

  if (!fullAddress(supplier)) {
    check.fatal("NL-R-002");
  }

  if (!dutchLegalId(supplier)) {
    check.fatal("NL-R-003");
  }

  if (countryOf(customer) === "NL") {
    if (!fullAddress(customer)) {
      check.fatal("NL-R-004");
    }

    if (!dutchLegalId(customer)) {
      check.fatal("NL-R-005");
    }
  }

  for (const means of children(root, "PaymentMeans")) {
    const code = text(means, "PaymentMeansCode");

    if (code !== undefined && !DUTCH_PAYMENT_MEANS.has(code)) {
      check.fatal("NL-R-008", code);
    }
  }

  const lineOrderReferences = children(
    root,
    credit ? "CreditNoteLine" : "InvoiceLine",
  ).some((line) => text(child(line, "OrderLineReference"), "LineID"));

  if (
    lineOrderReferences &&
    text(child(root, "OrderReference"), "ID") === undefined
  ) {
    check.fatal("NL-R-009");
  }
}

export interface CoreRulesValidatorOptions {
  /** Defaults to `en16931`, `peppol-bis-3` and `nlcius`. */
  readonly ruleSets?: readonly EInvoiceRuleSet[];
  /** The `fast-xml-parser` module, instead of loading it on first use. */
  readonly xmlParser?: XmlParserModule;
}

/**
 * Checks a UBL invoice or credit note offline against the subset of the EN
 * 16931, Peppol BIS Billing 3.0 and Dutch rules in `E_INVOICE_RULES`, with
 * their official ids. It catches the mistakes an app makes (totals that don't
 * add up, a missing participant id, a Dutch party without a KVK number) before
 * a document leaves; it is not the official Schematron, so let the access point
 * validate too (`channelValidator`). Loads `fast-xml-parser` on first use.
 */
export function coreRulesValidator(
  options: CoreRulesValidatorOptions = {},
): EInvoiceValidator {
  const ruleSets = new Set<EInvoiceRuleSet>(
    options.ruleSets ?? ["en16931", "peppol-bis-3", "nlcius"],
  );

  return rulesValidator("core-rules", ruleSets, options.xmlParser);
}

/**
 * Checks an XRechnung 3.0 document offline: the EN 16931 rules, the `BR-DE`
 * rules of KoSIT's XRechnung Schematron and the Peppol rules that Schematron
 * copies, with their official ids. A rule KoSIT flags as a warning doesn't
 * refuse the document. Like `coreRulesValidator` it is a subset: run KoSIT's
 * own validator, or the access point's, for the full set. Loads
 * `fast-xml-parser` on first use.
 */
export function xrechnungValidator(
  options: Pick<CoreRulesValidatorOptions, "xmlParser"> = {},
): EInvoiceValidator {
  return rulesValidator(
    "xrechnung",
    new Set<EInvoiceRuleSet>(["en16931", "xrechnung"]),
    options.xmlParser,
  );
}

function rulesValidator(
  key: string,
  ruleSets: ReadonlySet<EInvoiceRuleSet>,
  xmlParser: XmlParserModule | undefined,
): EInvoiceValidator {
  // A document that follows several rule sets may name any of them.
  const customizations = new Set([
    PEPPOL_BIS_CUSTOMIZATION,
    ...(ruleSets.has("nlcius") ? [NLCIUS_CUSTOMIZATION] : []),
    ...(ruleSets.has("xrechnung") ? [XRECHNUNG_CUSTOMIZATION] : []),
  ]);

  return {
    apiVersion: 1,
    key,
    async validate(document) {
      const parserModule =
        xmlParser ??
        (await getXmlParser(
          key === "xrechnung" ? "xrechnungValidator" : "coreRulesValidator",
          ", or pass it as options.xmlParser",
        ));

      const parser = new parserModule.XMLParser({
        ignoreAttributes: false,
        attributeNamePrefix: "@",
        removeNSPrefix: true,
        parseTagValue: false,
        parseAttributeValue: false,
        processEntities: true,
      });

      const assertions: EInvoiceAssertion[] = [];

      const report =
        (flag: EInvoiceAssertion["flag"]) =>
        (rule: string, detail?: string): void => {
          const known = RULE_TEXT.get(rule);
          const base = known?.text ?? rule;

          assertions.push({
            rule,
            flag,
            message: detail === undefined ? base : `${base}: ${detail}`,
            source: known?.ruleSet ?? "xml",
          });
        };

      const check: Checker = {
        fatal: report("fatal"),
        warning: report("warning"),
      };

      let parsed: unknown;

      try {
        parsed = parser.parse(document.xml);
      } catch (cause) {
        assertions.push({
          rule: "XML",
          flag: "fatal",
          message: cause instanceof Error ? cause.message : "unreadable XML",
          source: "xml",
        });

        return { valid: false, assertions, validator: key };
      }

      const invoice = child(parsed, "Invoice");
      const creditNote = child(parsed, "CreditNote");
      const root = invoice ?? creditNote;

      if (root === undefined) {
        assertions.push({
          rule: "XML",
          flag: "fatal",
          message: "the document is not a UBL Invoice or CreditNote",
          source: "xml",
        });

        return { valid: false, assertions, validator: key };
      }

      const credit = creditNote !== undefined;

      if (ruleSets.has("en16931")) {
        checkCore(root, credit, check);
      }

      if (ruleSets.has("peppol-bis-3")) {
        checkPeppol(root, credit, customizations, check);
      } else if (ruleSets.has("xrechnung")) {
        checkPeppol(root, credit, customizations, {
          ...check,
          fatal(rule, detail) {
            if (!XRECHNUNG_PEPPOL_RULES.has(rule)) {
              return;
            }

            // KoSIT flags the line amount check as a warning.
            check[rule === "PEPPOL-EN16931-R120" ? "warning" : "fatal"](
              rule,
              detail,
            );
          },
        });
      }

      if (ruleSets.has("nlcius")) {
        checkDutch(root, credit, check);
      }

      if (ruleSets.has("xrechnung")) {
        checkXrechnung(root, credit, check);
      }

      return {
        valid: assertions.every((assertion) => assertion.flag !== "fatal"),
        assertions,
        validator: key,
      };
    },
  };
}

/**
 * Validates with the access point's own validator (`channel.validate`), which
 * runs the official Schematron artefacts its network currently enforces.
 */
export function channelValidator(channel: EInvoiceChannel): EInvoiceValidator {
  const validate = channel.validate?.bind(channel);

  if (validate === undefined) {
    throw new TypeError(`e-invoice channel "${channel.key}" can't validate`);
  }

  return {
    apiVersion: 1,
    key: channel.key,
    validate: (document, context) =>
      validate(document, context ?? { organizationId: "" }),
  };
}

/**
 * Runs validators in order and joins their findings; a fatal finding of any
 * makes the whole result invalid. Use it to check offline first and then at the
 * access point.
 */
export function allValidators(
  ...validators: readonly EInvoiceValidator[]
): EInvoiceValidator {
  const key = validators.map((validator) => validator.key).join("+");

  return {
    apiVersion: 1,
    key,
    async validate(document, context) {
      const assertions: EInvoiceAssertion[] = [];

      for (const validator of validators) {
        const found = await eInvoiceValidatorOf(validator).validate(
          document,
          context,
        );

        assertions.push(...found.assertions);
      }

      return {
        valid: assertions.every((assertion) => assertion.flag !== "fatal"),
        assertions,
        validator: key,
      };
    },
  };
}
