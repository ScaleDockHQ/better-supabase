import { describe, expect, it } from "vitest";

import { money } from "../../src/commerce/money.ts";
import {
  coreRulesValidator,
  fromCii,
  fromUbl,
  fromUblOrder,
  parseApplicationResponse,
  toCii,
  toUbl,
  toUblOrder,
  xrechnungValidator,
} from "../../src/e-invoicing/index.ts";
import { invoice } from "./cii-fixtures.ts";
import { at, buyer, itemOf, order, seller } from "./trade-fixtures.ts";

/** A number that makes a pattern for trailing zeros start over at each zero. */
const ZEROS = `0.${"0".repeat(200_000)}1`;

/** A whole number of 200,000 digits. */
const DIGITS = "9".repeat(200_000);

const parties = { seller, buyer, orderReference: "PO-1" };

/** `xml` with the text of every element of this name replaced. */
function withText(xml: string, name: string, value: string): string {
  const changed = xml.replaceAll(
    new RegExp(`(<${name}(?: [^>]*)?>)[^<]*(</${name}>)`, "gu"),
    `$1${value}$2`,
  );

  expect(changed).not.toBe(xml);

  return changed;
}

/** `xml` with a base quantity after each price. */
function withBase(xml: string, price: string, element: string): string {
  const changed = xml.replaceAll(`</${price}>`, `</${price}>${element}`);

  expect(changed).not.toBe(xml);

  return changed;
}

const ubl = toUbl(invoice(), parties).xml;

const orderXml = toUblOrder(order, {
  ...parties,
  issuedAt: at,
  item: itemOf,
  taxTotal: money(3240n, "EUR"),
}).xml;

describe.each([
  ["a long run of zeros", ZEROS],
  ["many digits", DIGITS],
])("a received number of %s", (_, value) => {
  it.each([
    ["cbc:PayableAmount", "PayableAmount"],
    ["cbc:LineExtensionAmount", "LineExtensionAmount"],
    ["cbc:PriceAmount", "PriceAmount"],
    ["cbc:InvoicedQuantity", "InvoicedQuantity"],
    ["cbc:Percent", "Percent"],
    ["cbc:IssueDate", "IssueDate"],
  ])("is refused in %s by fromUbl and the validators", async (tag, name) => {
    const xml = withText(ubl, tag, value);
    const refusal = new RegExp(`: ${name} has more than 64 characters$`, "u");

    await expect(fromUbl(xml)).rejects.toThrow(refusal);

    for (const validator of [coreRulesValidator(), xrechnungValidator()]) {
      const found = await validator.validate({ type: "Invoice", id: "1", xml });

      expect(found.valid).toBe(false);
      expect(found.assertions).toMatchObject([
        { rule: "XML", flag: "fatal", message: expect.stringMatching(refusal) },
      ]);
    }
  });

  it("is refused as a base quantity of an invoice", async () => {
    const xml = withBase(
      ubl,
      "cbc:PriceAmount",
      `<cbc:BaseQuantity>${value}</cbc:BaseQuantity>`,
    );

    await expect(fromUbl(xml)).rejects.toThrow(/BaseQuantity has more than 64/);

    const { valid } = await coreRulesValidator().validate({
      type: "Invoice",
      id: "1",
      xml,
    });

    expect(valid).toBe(false);
  });

  it.each([
    "ram:LineTotalAmount",
    "ram:TaxBasisTotalAmount",
    "ram:TaxTotalAmount",
    "ram:ChargeAmount",
    "ram:BilledQuantity",
    "ram:RateApplicablePercent",
    "udt:DateTimeString",
  ])("is refused in %s by fromCii", async (tag) => {
    const { xml } = await toCii(invoice(), parties);

    await expect(fromCii(withText(xml, tag, value))).rejects.toThrow(
      /^fromCii: \w+ has more than 64 characters$/,
    );
  });

  it("is refused as a base quantity by fromCii", async () => {
    const { xml } = await toCii(invoice(), parties);

    await expect(
      fromCii(
        withBase(
          xml,
          "ram:ChargeAmount",
          `<ram:BasisQuantity>${value}</ram:BasisQuantity>`,
        ),
      ),
    ).rejects.toThrow(/BasisQuantity has more than 64/);
  });

  it.each(["cbc:Quantity", "cbc:PriceAmount", "cbc:TaxAmount", "cbc:EndDate"])(
    "is refused in %s by fromUblOrder",
    async (tag) => {
      await expect(
        fromUblOrder(withText(orderXml, tag, value)),
      ).rejects.toThrow(/^fromUblOrder: \w+ has more than 64 characters$/);
    },
  );

  it("is refused as a base quantity by fromUblOrder", async () => {
    await expect(
      fromUblOrder(
        withBase(
          orderXml,
          "cbc:PriceAmount",
          `<cbc:BaseQuantity>${value}</cbc:BaseQuantity>`,
        ),
      ),
    ).rejects.toThrow(/BaseQuantity has more than 64/);
  });
});

describe("parseDocument", () => {
  it("refuses an overlong time of a response", async () => {
    await expect(
      parseApplicationResponse(
        `<ApplicationResponse><IssueTime>${DIGITS}</IssueTime></ApplicationResponse>`,
      ),
    ).rejects.toThrow(/IssueTime has more than 64/);
  });

  it("finds an overlong number in any of several elements", async () => {
    await expect(
      fromUbl(
        `<Invoice><TaxAmount>1</TaxAmount><TaxAmount currencyID="EUR">${ZEROS}</TaxAmount></Invoice>`,
      ),
    ).rejects.toThrow(/TaxAmount has more than 64/);
  });

  it("leaves long texts and numbers of 64 characters alone", async () => {
    const note = "n".repeat(10_000);
    const amount = "296.5".padEnd(64, "0");

    const bill = await fromUbl(
      withText(withText(ubl, "cbc:Note", note), "cbc:PayableAmount", amount),
    );

    expect(bill.input.note).toBe(note);
    expect(bill.payable).toEqual(money(29_650n, "EUR"));
  });
});
