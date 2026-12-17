import { describe, expect, it } from "vitest";

import { money } from "../../src/commerce/money.ts";
import { fromUblOrder, toUblOrder } from "../../src/e-invoicing/index.ts";
import {
  at,
  buyer,
  day,
  itemOf,
  order,
  seller,
  tagsOf,
} from "./trade-fixtures.ts";

const eur = (amount: number) => money(BigInt(amount), "EUR");
const base = { buyer, seller, issuedAt: at, item: itemOf };

describe("toUblOrder", () => {
  it("writes a Peppol order whose totals follow from its lines", () => {
    const document = toUblOrder(order, { ...base, taxTotal: eur(3240) });

    expect(document).toMatchObject({ type: "Order", id: "PO-2026-0007" });

    const tags = tagsOf(document.xml);

    expect(tags("cbc:ProfileID")).toEqual([
      "urn:fdc:peppol.eu:poacc:bis:ordering:3",
    ]);
    expect(tags("cbc:IssueDate")).toEqual(["2026-12-01"]);
    expect(tags("cbc:IssueTime")).toEqual(["09:30:15Z"]);
    expect(tags("cbc:Note")).toEqual(["Ring &lt;twice&gt;"]);
    // 12 x 12.50, 2.5 x 3.99 rounded to the cent, and their sum.
    expect(tags("cbc:LineExtensionAmount")).toEqual([
      "159.98",
      "150.00",
      "9.98",
    ]);
    expect(tags("cbc:TaxInclusiveAmount")).toEqual(["192.38"]);
    expect(tags("cbc:PayableAmount")).toEqual(["192.38"]);
    expect(document.xml).toContain('<cbc:Quantity unitCode="KGM">2.5<');
    expect(document.xml).toContain(
      '<cac:StandardItemIdentification><cbc:ID schemeID="0160">05704066204093</cbc:ID>',
    );
  });

  it("reads the delivery day of expectedAt in the given time zone", () => {
    const dayOf = (timeZone?: string) =>
      tagsOf(
        toUblOrder(order, {
          ...base,
          ...(timeZone === undefined ? {} : { timeZone }),
        }).xml,
      )("cbc:EndDate");

    expect(dayOf()).toEqual(["2026-12-10"]);
    expect(dayOf("Europe/Amsterdam")).toEqual(["2026-12-11"]);
  });

  it.each<[string, () => unknown, RegExp]>([
    [
      "an order without a number",
      () => toUblOrder({ currency: "EUR", lines: order.lines }, base),
      /no number/,
    ],
    ["no lines", () => toUblOrder({ ...order, lines: [] }, base), /one line/],
    [
      "two lines with one id",
      () =>
        toUblOrder(
          {
            ...order,
            lines: order.lines.map((line) => ({ ...line, id: "1" })),
          },
          base,
        ),
      /two lines have the id "1"/,
    ],
    [
      "another currency",
      () => toUblOrder({ ...order, currency: "USD" }, base),
      /one currency, and it has EUR next to USD/,
    ],
    [
      "a currency with three decimals",
      () => toUblOrder({ ...order, currency: "KWD" }, base),
      /at most two decimals/,
    ],
    [
      "a negative quantity",
      () =>
        toUblOrder(
          {
            ...order,
            lines: [{ variantId: "v1", quantity: -1, unitCost: eur(1) }],
          },
          base,
        ),
      /can't be negative/,
    ],
    [
      "a negative price",
      () =>
        toUblOrder(
          {
            ...order,
            lines: [{ variantId: "v1", quantity: 1, unitCost: eur(-1) }],
          },
          base,
        ),
      /negative price/,
    ],
    [
      "an unknown unit",
      () =>
        toUblOrder(order, {
          ...base,
          item: () => ({ name: "X", unit: "handful" }),
        }),
      /no UN\/ECE Recommendation 20 code/,
    ],
    [
      "VAT category S without a rate",
      () =>
        toUblOrder(order, {
          ...base,
          item: () => ({ name: "X", taxCategory: "S" }),
        }),
      /category S needs a rate/,
    ],
    [
      "a delivery period that ends before it starts",
      () =>
        toUblOrder(order, {
          ...base,
          requestedDelivery: {
            start: day("2026-12-10"),
            end: day("2026-12-09"),
          },
        }),
      /ends before it starts/,
    ],
  ])("refuses %s", (_name, write, message) => {
    expect(write).toThrow(message);
  });
});

describe("fromUblOrder", () => {
  it("reads every term toUblOrder writes", async () => {
    const { xml } = toUblOrder(order, {
      ...base,
      process: "order_only",
      validUntil: day("2026-12-31"),
      customerReference: "Jo",
      quotationReference: "RFQ-3",
      contractReference: "C-1",
      deliverTo: { name: "Dock", address: buyer.address },
      requestedDelivery: { start: day("2026-12-08"), end: day("2026-12-10") },
      paymentTerms: "30 days",
      taxTotal: eur(3240),
    });

    const read = await fromUblOrder(xml);

    expect(read).toMatchObject({
      number: "PO-2026-0007",
      currency: "EUR",
      process: "order_only",
      note: "Ring <twice>",
      customerReference: "Jo",
      quotationReference: "RFQ-3",
      contractReference: "C-1",
      paymentTerms: "30 days",
      buyer,
      seller: { name: "Tools & Pots", endpoint: seller.endpoint },
      deliverTo: { name: "Dock", address: buyer.address },
      taxTotal: eur(3240),
      payable: eur(19_238),
      adjustments: [],
    });
    expect(read.issuedOn.toString()).toBe("2026-12-01");
    expect(read.validUntil?.toString()).toBe("2026-12-31");
    expect(read.requestedDelivery?.start?.toString()).toBe("2026-12-08");
    expect(read.lines).toEqual([
      {
        id: "1",
        item: {
          name: "Spade",
          description: "Steel, 120 cm",
          sellersId: "SP-1",
          buyersId: "4711",
          standardId: { id: "05704066204093", scheme: "0160" },
          unit: "C62",
          taxRateBps: 2100,
          taxCategory: "S",
        },
        quantity: 12,
        unitCode: "C62",
        unitPrice: eur(1250),
        price: { amount: "12.50", baseQuantity: "1" },
        net: eur(15_000),
      },
      {
        id: "2",
        item: {
          name: "Potting soil",
          sellersId: "SO-2",
          unit: "KGM",
          taxRateBps: 900,
          taxCategory: "S",
        },
        quantity: 2.5,
        unitCode: "KGM",
        unitPrice: eur(399),
        price: { amount: "3.99", baseQuantity: "1" },
        net: eur(998),
      },
    ]);
  });

  const { xml: written } = toUblOrder(order, base);

  it("keeps a price it can't state in cents as text", async () => {
    const read = async (price: string) =>
      (
        await fromUblOrder(
          written.replace(
            '<cbc:PriceAmount currencyID="EUR">12.50</cbc:PriceAmount>',
            price,
          ),
        )
      ).lines[0];

    expect(
      await read('<cbc:PriceAmount currencyID="EUR">0.0125</cbc:PriceAmount>'),
    ).not.toHaveProperty("unitPrice");
    expect(
      await read(
        '<cbc:PriceAmount currencyID="EUR">50.000</cbc:PriceAmount><cbc:BaseQuantity>1</cbc:BaseQuantity>',
      ),
    ).toMatchObject({ unitPrice: eur(5000) });
    expect(
      await read(
        '<cbc:PriceAmount currencyID="EUR">5</cbc:PriceAmount><cbc:BaseQuantity>100</cbc:BaseQuantity>',
      ),
    ).toMatchObject({ price: { amount: "5", baseQuantity: "100" } });
  });

  it("reads a discount and a charge on the order", async () => {
    const part = (charge: boolean, amount: string) =>
      `<cac:AllowanceCharge><cbc:ChargeIndicator>${String(charge)}</cbc:ChargeIndicator><cbc:AllowanceChargeReason>R</cbc:AllowanceChargeReason><cbc:Amount currencyID="EUR">${amount}</cbc:Amount></cac:AllowanceCharge>`;

    const read = await fromUblOrder(
      written.replace(
        "<cac:AnticipatedMonetaryTotal>",
        `${part(false, "5.00")}${part(true, "2.50")}<cac:AnticipatedMonetaryTotal>`,
      ),
    );

    expect(read.adjustments).toEqual([
      { kind: "discount", reason: "R", amount: eur(500) },
      { kind: "charge", reason: "R", amount: eur(250) },
    ]);
  });

  it.each<[string, string, RegExp]>([
    ["another document", "<Invoice/>", /not a UBL Order/],
    [
      "a document type declaration",
      `<!DOCTYPE Order [<!ENTITY x "y">]>${written}`,
      /document type declaration/,
    ],
    [
      "an amount in another currency",
      written.replace(
        '<cbc:PayableAmount currencyID="EUR">',
        '<cbc:PayableAmount currencyID="USD">',
      ),
      /is not an amount in EUR/,
    ],
    [
      "an unknown currency",
      written.replace(
        ">EUR</cbc:DocumentCurrencyCode>",
        ">EURO</cbc:DocumentCurrencyCode>",
      ),
      /not an ISO 4217 currency/,
    ],
    [
      "a negative quantity",
      written.replace('unitCode="C62">12<', 'unitCode="C62">-12<'),
      /not a quantity of 0 or more/,
    ],
    [
      "an order without lines",
      written.replace(/<cac:OrderLine>.*<\/cac:OrderLine>/, ""),
      /has no lines/,
    ],
  ])("refuses %s", async (_name, xml, message) => {
    await expect(fromUblOrder(xml)).rejects.toThrow(message);
  });
});
