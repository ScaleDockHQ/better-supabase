import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

import type { EInvoiceChannel } from "../../src/e-invoicing/index.ts";

import {
  allValidators,
  channelValidator,
  coreRulesValidator,
  eInvoiceValidatorOf,
} from "../../src/e-invoicing/index.ts";
import { decimalOf } from "../../src/e-invoicing/validate.ts";

const fixture = (file: string): string =>
  readFileSync(
    resolve(import.meta.dirname, "../fixtures/e-invoicing", file),
    "utf-8",
  );

const INVOICE = fixture("nlcius-invoice.xml");
const CREDIT = fixture("nlcius-credit-note.xml");
const CROSS_BORDER = fixture("bis3-cross-border.xml");

const rules = async (
  xml: string,
  ruleSets?: Parameters<typeof coreRulesValidator>[0],
): Promise<string[]> =>
  (
    await coreRulesValidator(ruleSets).validate({
      type: "Invoice",
      id: "x",
      xml,
    })
  ).assertions.map((assertion) => assertion.rule);

const cut = (xml: string, pattern: RegExp): string => xml.replace(pattern, "");

describe("decimalOf", () => {
  it("reads decimals exactly up to ten places and cuts off the rest", () => {
    expect(decimalOf("12.5")).toBe(125_000_000_000n);
    expect(decimalOf("-0.0000000001")).toBe(-1n);
    expect(decimalOf("+3")).toBe(30_000_000_000n);
    expect(decimalOf("0.061232374")).toBe(612_323_740n);
    expect(decimalOf("1.23456789019")).toBe(12_345_678_901n);
    expect(decimalOf("1.")).toBeUndefined();
    expect(decimalOf("abc")).toBeUndefined();
    expect(decimalOf(undefined)).toBeUndefined();
  });
});

describe("coreRulesValidator", () => {
  it("reports a document that is not an invoice or a credit note", async () => {
    expect(await rules("<Order/>")).toEqual(["XML"]);
  });

  it("names every missing core element of an empty document", async () => {
    const found = await rules(
      '<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"><Note>x</Note></Invoice>',
      { ruleSets: ["en16931"] },
    );

    for (const rule of [
      "BR-01",
      "BR-02",
      "BR-03",
      "BR-04",
      "BR-05",
      "BR-06",
      "BR-07",
      "BR-08",
      "BR-09",
      "BR-10",
      "BR-11",
      "BR-12",
      "BR-13",
      "BR-14",
      "BR-15",
      "BR-16",
      "BR-CO-18",
    ]) {
      expect(found).toContain(rule);
    }
  });

  it("checks each line", async () => {
    const line = INVOICE.replace(
      /<cac:InvoiceLine><cbc:ID>1<\/cbc:ID><cbc:InvoicedQuantity unitCode="C62">12<\/cbc:InvoicedQuantity><cbc:LineExtensionAmount currencyID="EUR">599.40<\/cbc:LineExtensionAmount>/,
      "<cac:InvoiceLine><cbc:InvoicedQuantity>12</cbc:InvoicedQuantity>",
    ).replace('<cbc:PriceAmount currencyID="EUR">49.95</cbc:PriceAmount>', "");

    const found = await rules(line, { ruleSets: ["en16931"] });

    expect(found).toEqual(
      expect.arrayContaining(["BR-21", "BR-23", "BR-24", "BR-26"]),
    );

    const noQuantity = await rules(
      cut(
        INVOICE,
        /<cbc:InvoicedQuantity unitCode="C62">12<\/cbc:InvoicedQuantity>/,
      ),
      { ruleSets: ["en16931"] },
    );

    expect(noQuantity).toEqual(["BR-22"]);
  });

  it("adds document allowances and charges into the totals", async () => {
    const parts =
      '<cac:AllowanceCharge><cbc:ChargeIndicator>false</cbc:ChargeIndicator><cbc:Amount currencyID="EUR">10.00</cbc:Amount></cac:AllowanceCharge><cac:AllowanceCharge><cbc:ChargeIndicator>true</cbc:ChargeIndicator><cbc:Amount currencyID="EUR">5.00</cbc:Amount></cac:AllowanceCharge><cac:TaxTotal>';

    const found = await rules(INVOICE.replace("<cac:TaxTotal>", parts), {
      ruleSets: ["en16931"],
    });

    expect(found).toEqual(["BR-CO-11", "BR-CO-12"]);

    const balanced = INVOICE.replace("<cac:TaxTotal>", parts)
      .replace(
        '<cbc:TaxExclusiveAmount currencyID="EUR">826.90</cbc:TaxExclusiveAmount>',
        '<cbc:TaxExclusiveAmount currencyID="EUR">821.90</cbc:TaxExclusiveAmount>',
      )
      .replace(
        '<cbc:LineExtensionAmount currencyID="EUR">826.90</cbc:LineExtensionAmount><cbc:TaxExclusiveAmount currencyID="EUR">821.90</cbc:TaxExclusiveAmount>',
        '<cbc:LineExtensionAmount currencyID="EUR">826.90</cbc:LineExtensionAmount><cbc:TaxExclusiveAmount currencyID="EUR">821.90</cbc:TaxExclusiveAmount><cbc:AllowanceTotalAmount currencyID="EUR">10.00</cbc:AllowanceTotalAmount><cbc:ChargeTotalAmount currencyID="EUR">5.00</cbc:ChargeTotalAmount>',
      );

    expect(await rules(balanced, { ruleSets: ["en16931"] })).toEqual([
      "BR-CO-15",
    ]);
  });

  it("checks the VAT total and the amount due's terms", async () => {
    const taxTotal = INVOICE.replace(
      '<cac:TaxTotal><cbc:TaxAmount currencyID="EUR">173.65</cbc:TaxAmount>',
      '<cac:TaxTotal><cbc:TaxAmount currencyID="EUR">170.00</cbc:TaxAmount>',
    );

    expect(await rules(taxTotal, { ruleSets: ["en16931"] })).toEqual([
      "BR-CO-14",
      "BR-CO-15",
    ]);

    const noTerms = cut(
      cut(
        cut(INVOICE, /<cbc:DueDate>[^<]*<\/cbc:DueDate>/),
        /<cac:PaymentTerms>.*?<\/cac:PaymentTerms>/,
      ),
      /<cbc:PaymentDueDate>[^<]*<\/cbc:PaymentDueDate>/,
    );

    expect(await rules(noTerms, { ruleSets: ["en16931"] })).toEqual([
      "BR-CO-25",
    ]);
  });

  it("checks the seller's endpoint and each base quantity", async () => {
    expect(
      await rules(
        cut(
          INVOICE,
          /<cbc:EndpointID schemeID="0106">12345678<\/cbc:EndpointID>/,
        ),
        { ruleSets: ["peppol-bis-3"] },
      ),
    ).toEqual(["PEPPOL-EN16931-R020"]);

    expect(
      await rules(
        INVOICE.replace(
          '<cbc:PriceAmount currencyID="EUR">49.95</cbc:PriceAmount>',
          '<cbc:PriceAmount currencyID="EUR">49.95</cbc:PriceAmount><cbc:BaseQuantity>0</cbc:BaseQuantity>',
        ),
        { ruleSets: ["peppol-bis-3"] },
      ),
    ).toEqual(["PEPPOL-EN16931-R121"]);

    expect(
      await rules(
        INVOICE.replace(
          '<cbc:PriceAmount currencyID="EUR">49.95</cbc:PriceAmount>',
          '<cbc:PriceAmount currencyID="EUR">499.50</cbc:PriceAmount><cbc:BaseQuantity>10</cbc:BaseQuantity>',
        ),
        { ruleSets: ["peppol-bis-3"] },
      ),
    ).toEqual([]);
  });

  it("accepts the NLCIUS identifier only with the Dutch rules", async () => {
    const nlcius = fixture("nlcius-customization.xml");

    expect(await rules(nlcius, { ruleSets: ["peppol-bis-3"] })).toEqual([
      "PEPPOL-EN16931-R004",
    ]);
    expect(await rules(nlcius)).toEqual([]);
  });

  it("applies the Dutch rules to a Dutch supplier only", async () => {
    const buyerAddress = cut(
      INVOICE,
      /<cbc:CityName>Amersfoort<\/cbc:CityName>/,
    );

    expect(await rules(buyerAddress, { ruleSets: ["nlcius"] })).toEqual([
      "NL-R-004",
    ]);

    const lineOrder = INVOICE.replace(
      "<cbc:ID>1</cbc:ID><cbc:InvoicedQuantity",
      "<cbc:ID>1</cbc:ID><cac:OrderLineReference><cbc:LineID>3</cbc:LineID></cac:OrderLineReference><cbc:InvoicedQuantity",
    );

    expect(await rules(lineOrder, { ruleSets: ["nlcius"] })).toEqual([]);
    expect(
      await rules(
        cut(lineOrder, /<cac:OrderReference>.*?<\/cac:OrderReference>/),
        { ruleSets: ["nlcius"] },
      ),
    ).toEqual(["NL-R-009"]);

    const belgian = INVOICE.replaceAll(
      "<cbc:IdentificationCode>NL</cbc:IdentificationCode>",
      "<cbc:IdentificationCode>BE</cbc:IdentificationCode>",
    ).replace(
      "<cbc:PaymentMeansCode>58</cbc:PaymentMeansCode>",
      "<cbc:PaymentMeansCode>31</cbc:PaymentMeansCode>",
    );

    expect(await rules(belgian, { ruleSets: ["nlcius"] })).toEqual([]);
    expect(await rules(CROSS_BORDER, { ruleSets: ["nlcius"] })).toEqual([]);
    expect(await rules(CREDIT, { ruleSets: ["nlcius"] })).toEqual([]);
  });

  it("takes the parser from the options", async () => {
    let parsed = 0;

    const validator = coreRulesValidator({
      xmlParser: {
        XMLParser: class {
          parse(): unknown {
            parsed += 1;

            return { Order: {} };
          }
        },
      },
    });

    const result = await validator.validate({
      type: "Invoice",
      id: "x",
      xml: "",
    });

    expect(parsed).toBe(1);
    expect(result.assertions[0]?.message).toContain("not a UBL");
  });

  it("reports a parser that throws", async () => {
    const validator = coreRulesValidator({
      xmlParser: {
        XMLParser: class {
          parse(): unknown {
            throw new Error("boom");
          }
        },
      },
    });

    const result = await validator.validate({
      type: "Invoice",
      id: "x",
      xml: "",
    });

    expect(result.valid).toBe(false);
    expect(result.assertions[0]).toMatchObject({
      rule: "XML",
      message: "boom",
    });
  });
});

describe("channelValidator and allValidators", () => {
  const channel = (valid: boolean): EInvoiceChannel => ({
    apiVersion: 1,
    key: "ap",
    send: () => Promise.resolve({ messageId: "m" }),
    validate: (_document, context) =>
      Promise.resolve({
        valid,
        validator: `ap:${context.organizationId}`,
        assertions: valid
          ? []
          : [
              {
                rule: "PEPPOL-COMMON-R054",
                flag: "fatal",
                message: "new rule",
                source: "access-point",
              },
            ],
      }),
  });

  it("asks the access point", async () => {
    const validator = channelValidator(channel(true));
    const document = { type: "Invoice" as const, id: "x", xml: INVOICE };

    expect(validator.key).toBe("ap");
    expect((await validator.validate(document)).validator).toBe("ap:");
    expect(
      (await validator.validate(document, { organizationId: "o" })).validator,
    ).toBe("ap:o");
  });

  it("refuses a channel that can't validate", () => {
    expect(() =>
      channelValidator({
        apiVersion: 1,
        key: "plain",
        send: () => Promise.resolve({ messageId: "m" }),
      }),
    ).toThrow('"plain" can\'t validate');
  });

  it("joins the findings of several validators", async () => {
    const both = allValidators(
      coreRulesValidator(),
      channelValidator(channel(false)),
    );

    const result = await both.validate({
      type: "Invoice",
      id: "x",
      xml: INVOICE,
    });

    expect(both.key).toBe("core-rules+ap");
    expect(result.valid).toBe(false);
    expect(result.validator).toBe("core-rules+ap");
    expect(result.assertions.map((assertion) => assertion.rule)).toEqual([
      "PEPPOL-COMMON-R054",
    ]);
  });

  it("checks the contract version", () => {
    expect(() =>
      eInvoiceValidatorOf({
        // SAFETY: a validator from a newer contract.
        apiVersion: 2 as 1,
        key: "future",
        validate: () => Promise.reject(new Error("unused")),
      }),
    ).toThrow("targets e-invoice validator API 2");
  });
});
