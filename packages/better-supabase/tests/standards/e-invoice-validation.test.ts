import { readdirSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import {
  coreRulesValidator,
  E_INVOICE_ARTEFACTS,
  E_INVOICE_RULES,
} from "../../src/e-invoicing/index.ts";

const DIR = resolve(import.meta.dirname, "../fixtures/e-invoicing");

const FIXTURES = readdirSync(DIR)
  .filter((file) => file.endsWith(".xml"))
  .map((file) => ({ file, xml: readFileSync(resolve(DIR, file), "utf-8") }));

const fixture = (file: string): string =>
  FIXTURES.find((entry) => entry.file === file)?.xml ?? "";

const validator = coreRulesValidator();

/** A change that breaks a total also breaks the totals built on it. */
const CASCADES: Readonly<Record<string, readonly string[]>> = {
  "BR-CO-10": ["BR-CO-10", "BR-CO-13"],
  "BR-27": ["BR-27", "PEPPOL-EN16931-R120"],
  // A subtotal rate no line carries also breaks the standard-rate rules.
  "BR-CO-17": ["BR-CO-17", "BR-S-08", "BR-S-09"],
};

const findings = async (xml: string): Promise<string[]> =>
  (await validator.validate({ type: "Invoice", id: "x", xml })).assertions.map(
    (assertion) => assertion.rule,
  );

describe(`Peppol BIS Billing ${SPEC_PINS.peppolBisArtefacts}, EN 16931 and NLCIUS ${SPEC_PINS.nlciusArtefacts} rules, offline`, () => {
  it("pins the artefact sets it follows", () => {
    expect(SPEC_PINS.peppolBisArtefacts).toBe(
      E_INVOICE_ARTEFACTS.peppolBis.version,
    );
    expect(SPEC_PINS.nlciusArtefacts).toBe(E_INVOICE_ARTEFACTS.nlcius.version);
    expect(E_INVOICE_ARTEFACTS.nlcius.mandatoryFrom).toBe("2026-08-17");
  });

  it("has a fixture set", () => {
    expect(FIXTURES.map((entry) => entry.file).toSorted()).toEqual([
      "bis3-cross-border.xml",
      "nlcius-credit-note.xml",
      "nlcius-customization.xml",
      "nlcius-invoice.xml",
    ]);
  });

  it.each(FIXTURES)("validates $file offline", async ({ xml }) => {
    const result = await validator.validate({ type: "Invoice", id: "x", xml });

    expect(result.assertions).toEqual([]);
    expect(result.valid).toBe(true);
  });

  // Each row breaks one rule in a valid fixture and expects exactly that id,
  // or the rules that follow from it the same way the official set reports.
  it.each([
    [
      "BR-CO-10",
      "nlcius-invoice.xml",
      '<cbc:LineExtensionAmount currencyID="EUR">826.90</cbc:LineExtensionAmount><cbc:TaxExclusiveAmount',
      '<cbc:LineExtensionAmount currencyID="EUR">826.00</cbc:LineExtensionAmount><cbc:TaxExclusiveAmount',
    ],
    [
      "BR-CO-17",
      "nlcius-invoice.xml",
      "<cbc:Percent>21</cbc:Percent><cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:TaxCategory></cac:TaxSubtotal>",
      "<cbc:Percent>9</cbc:Percent><cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:TaxCategory></cac:TaxSubtotal>",
    ],
    [
      "BR-CO-16",
      "nlcius-invoice.xml",
      '<cbc:PayableAmount currencyID="EUR">1000.55</cbc:PayableAmount>',
      '<cbc:PayableAmount currencyID="EUR">1000.00</cbc:PayableAmount>',
    ],
    ["BR-25", "nlcius-invoice.xml", "<cbc:Name>Montage</cbc:Name>", ""],
    [
      "BR-27",
      "nlcius-invoice.xml",
      '<cbc:PriceAmount currencyID="EUR">49.95</cbc:PriceAmount>',
      '<cbc:PriceAmount currencyID="EUR">-49.95</cbc:PriceAmount>',
    ],
    [
      "PEPPOL-EN16931-R001",
      "nlcius-invoice.xml",
      "<cbc:ProfileID>urn:fdc:peppol.eu:2017:poacc:billing:01:1.0</cbc:ProfileID>",
      "",
    ],
    [
      "PEPPOL-EN16931-R004",
      "nlcius-invoice.xml",
      "poacc:billing:3.0</cbc:CustomizationID>",
      "poacc:billing:2.0</cbc:CustomizationID>",
    ],
    [
      "PEPPOL-EN16931-R008",
      "nlcius-invoice.xml",
      "<cbc:BuyerReference>INV-2026-001</cbc:BuyerReference>",
      "<cbc:BuyerReference></cbc:BuyerReference>",
    ],
    [
      "PEPPOL-EN16931-R010",
      "nlcius-invoice.xml",
      '<cbc:EndpointID schemeID="0106">87654321</cbc:EndpointID>',
      "",
    ],
    [
      "PEPPOL-EN16931-R120",
      "nlcius-invoice.xml",
      '<cbc:LineExtensionAmount currencyID="EUR">599.40</cbc:LineExtensionAmount>',
      '<cbc:LineExtensionAmount currencyID="EUR">599.40</cbc:LineExtensionAmount><cac:AllowanceCharge><cbc:ChargeIndicator>false</cbc:ChargeIndicator><cbc:Amount currencyID="EUR">10.00</cbc:Amount></cac:AllowanceCharge>',
    ],
    [
      "NL-R-001",
      "nlcius-credit-note.xml",
      "<cac:BillingReference><cac:InvoiceDocumentReference><cbc:ID>INV-2026-001</cbc:ID></cac:InvoiceDocumentReference></cac:BillingReference>",
      "",
    ],
    [
      "NL-R-002",
      "nlcius-invoice.xml",
      "<cbc:CityName>Utrecht</cbc:CityName>",
      "",
    ],
    [
      "NL-R-003",
      "nlcius-invoice.xml",
      '<cbc:CompanyID schemeID="0106">12345678</cbc:CompanyID>',
      "<cbc:CompanyID>12345678</cbc:CompanyID>",
    ],
    [
      "NL-R-005",
      "nlcius-invoice.xml",
      '<cbc:CompanyID schemeID="0106">87654321</cbc:CompanyID>',
      '<cbc:CompanyID schemeID="0002">87654321</cbc:CompanyID>',
    ],
    [
      "NL-R-008",
      "nlcius-invoice.xml",
      "<cbc:PaymentMeansCode>58</cbc:PaymentMeansCode>",
      "<cbc:PaymentMeansCode>31</cbc:PaymentMeansCode>",
    ],
  ])("reports %s", async (rule, file, from, to) => {
    const xml = fixture(file);

    expect(xml).toContain(from);
    expect(await findings(xml.replace(from, to))).toEqual(
      CASCADES[rule] ?? [rule],
    );
  });

  it("lists every rule it reports with its rule set", () => {
    const ids = E_INVOICE_RULES.map((rule) => rule.id);

    expect(new Set(ids).size).toBe(ids.length);
    expect(ids.filter((id) => id.startsWith("BR-")).length).toBeGreaterThan(30);
    expect(
      E_INVOICE_RULES.filter((rule) => rule.ruleSet === "nlcius").every(
        (rule) => rule.id.startsWith("NL-R-"),
      ),
    ).toBe(true);
  });
});
