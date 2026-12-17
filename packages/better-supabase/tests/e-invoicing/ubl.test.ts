import * as fastXmlParser from "fast-xml-parser";
import { describe, expect, it } from "vitest";

import type { Line, Totals } from "../../src/blocks/invoices/invoices.ts";
import type {
  EInvoiceDocument,
  UblSource,
} from "../../src/e-invoicing/index.ts";

import { money } from "../../src/commerce/money.ts";
import {
  coreRulesValidator,
  eInvoiceChannelOf,
  fromUbl,
  toUbl,
  toUblDebitNote,
} from "../../src/e-invoicing/index.ts";

const eur = (amount: number) => money(BigInt(amount), "EUR");

const seller = {
  name: "Acme B.V.",
  endpoint: { scheme: "0106", id: "12345678" },
  address: {
    street: "Main 1",
    city: "Utrecht",
    postalCode: "3511 AA",
    country: "NL",
  },
  vatId: "NL123456789B01",
  legalId: { id: "12345678", scheme: "0106" },
  contact: { email: "billing@acme.test" },
};

const buyer = {
  name: "Buyer & Co",
  endpoint: { scheme: "0208", id: "0123456789" },
  address: { city: "Brussels", country: "BE" },
  vatId: "BE0123456789",
};

const line = (
  description: string,
  quantity: number,
  unit: number,
  taxRateBps: number,
  discountBps = 0,
  taxCode?: string,
) => ({
  description,
  quantity,
  unitAmount: eur(unit),
  discountBps,
  taxRateBps,
  ...(taxCode === undefined ? {} : { taxCode }),
});

const draft = (): UblSource => {
  const { identifier: _identifier, ...rest } = invoice();

  return rest;
};

const invoice = (overrides: Partial<UblSource> = {}): UblSource => ({
  kind: "invoice",
  identifier: "INV-0001",
  issuedOn: Temporal.PlainDate.from("2026-10-01"),
  dueOn: Temporal.PlainDate.from("2026-10-31"),
  currency: "EUR",
  termsDays: 30,
  pricesIncludeTax: false,
  buyerReference: "Dept 42",
  note: "Thanks <3",
  lines: [
    line("Consulting", 2, 10_000, 2100, 1000),
    line("Book", 1.5, 1999, 900),
  ],
  // 2 x 100.00 less 10% is 180.00 at 21%; 1.5 x 19.99 is 29.99 (rounded) at 9%.
  totals: {
    listTotal: eur(22_999),
    discountTotal: eur(2000),
    subtotal: eur(20_999),
    taxTotal: eur(3780 + 270),
    total: eur(20_999 + 3780 + 270),
  },
  ...overrides,
});

const tags = (xml: string, name: string): string[] =>
  [...xml.matchAll(new RegExp(`<${name}[^>]*>([^<]*)</${name}>`, "g"))].map(
    (match) => match[1] ?? "",
  );

describe("toUbl", () => {
  it("writes a Peppol BIS invoice whose totals follow from the lines", () => {
    const document = toUbl(invoice(), {
      seller,
      buyer,
      payment: { iban: "NL91 ABNA 0417 1643 00", bic: "ABNANL2A" },
    });

    expect(document.type).toBe("Invoice");
    expect(document.id).toBe("INV-0001");
    expect(document.xml).toMatch(
      /^<\?xml version="1.0" encoding="UTF-8"\?>\n<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"/,
    );
    expect(tags(document.xml, "cbc:InvoiceTypeCode")).toEqual(["380"]);
    expect(tags(document.xml, "cbc:DueDate")).toEqual(["2026-10-31"]);
    expect(tags(document.xml, "cbc:BuyerReference")).toEqual(["Dept 42"]);
    expect(tags(document.xml, "cbc:Note")).toEqual([
      "Thanks &lt;3",
      "Payment within 30 days",
    ]);
    expect(tags(document.xml, "cbc:PaymentMeansCode")).toEqual(["58"]);
    expect(document.xml).toContain("<cbc:ID>NL91ABNA0417164300</cbc:ID>");
    expect(tags(document.xml, "cbc:LineExtensionAmount")).toEqual([
      "209.99",
      "180.00",
      "29.99",
    ]);
    expect(tags(document.xml, "cbc:TaxAmount")).toEqual([
      "40.50",
      "37.80",
      "2.70",
    ]);
    expect(tags(document.xml, "cbc:TaxExclusiveAmount")).toEqual(["209.99"]);
    expect(tags(document.xml, "cbc:TaxInclusiveAmount")).toEqual(["250.49"]);
    expect(tags(document.xml, "cbc:PayableAmount")).toEqual(["250.49"]);
    expect(document.xml).not.toContain("PayableRoundingAmount");
    expect(tags(document.xml, "cbc:InvoicedQuantity")).toEqual(["2", "1.5"]);
    expect(tags(document.xml, "cbc:MultiplierFactorNumeric")).toEqual(["10"]);
    expect(tags(document.xml, "cbc:Percent")).toEqual(["21", "9", "21", "9"]);
    expect(tags(document.xml, "cbc:RegistrationName")).toEqual([
      "Acme B.V.",
      "Buyer &amp; Co",
    ]);
  });

  it("spreads a document discount over the VAT groups and rounds to the total", () => {
    const document = toUbl(
      invoice({
        lines: [line("A", 1, 10_000, 2100), line("B", 1, 5000, 900)],
        totals: {
          listTotal: eur(15_000),
          discountTotal: eur(1501),
          subtotal: eur(13_499),
          taxTotal: eur(1890 + 405),
          total: eur(13_499 + 1890 + 405 + 1),
        },
      }),
      { seller, buyer, buyerReference: "PO-7", orderReference: "PO-7" },
    );

    expect(tags(document.xml, "cbc:Amount")).toEqual(["10.01", "5.00"]);
    expect(tags(document.xml, "cbc:TaxableAmount")).toEqual(["89.99", "45.00"]);
    expect(tags(document.xml, "cbc:AllowanceTotalAmount")).toEqual(["15.01"]);
    expect(tags(document.xml, "cbc:PayableRoundingAmount")).toEqual(["0.01"]);
    expect(tags(document.xml, "cbc:PayableAmount")).toEqual(["157.95"]);
    expect(document.xml).toContain("<cac:OrderReference><cbc:ID>PO-7</cbc:ID>");
  });

  it("states the tax the invoice counted, each line rounded on its own", () => {
    // Five lines of 1.15 at 21%: 0.24 each, 1.20 in all; 5.75 at 21% is 1.21.
    const document = toUbl(
      invoice({
        lines: Array.from({ length: 5 }, (_, index) =>
          line(`Part ${index + 1}`, 1, 115, 2100),
        ),
        totals: {
          listTotal: eur(575),
          discountTotal: eur(0),
          subtotal: eur(575),
          taxTotal: eur(120),
          total: eur(695),
        },
      }),
      { seller, buyer },
    );

    expect(tags(document.xml, "cbc:TaxAmount")).toEqual(["1.20", "1.20"]);
    expect(tags(document.xml, "cbc:TaxableAmount")).toEqual(["5.75"]);
    expect(tags(document.xml, "cbc:TaxInclusiveAmount")).toEqual(["6.95"]);
    expect(tags(document.xml, "cbc:PayableAmount")).toEqual(["6.95"]);
    expect(document.xml).not.toContain("PayableRoundingAmount");
  });

  it("writes an invoice whose lines round their tax down many times", () => {
    // Twenty lines of 1.15 at 21%: 4.80 counted per line, 4.83 over the sum.
    const document = toUbl(
      invoice({
        lines: Array.from({ length: 20 }, (_, index) =>
          line(`Part ${index + 1}`, 1, 115, 2100),
        ),
        totals: {
          listTotal: eur(2300),
          discountTotal: eur(0),
          subtotal: eur(2300),
          taxTotal: eur(480),
          total: eur(2780),
        },
      }),
      { seller, buyer },
    );

    expect(tags(document.xml, "cbc:TaxAmount")).toEqual(["4.80", "4.80"]);
    expect(tags(document.xml, "cbc:PayableAmount")).toEqual(["27.80"]);
  });

  it("states the tax an app rounded once per VAT group", () => {
    // Two lines of 2.50 at 21%: 0.53 each per line, 1.05 over the group.
    const document = toUbl(
      invoice({
        lines: [line("Part 1", 1, 250, 2100), line("Part 2", 1, 250, 2100)],
        totals: {
          listTotal: eur(500),
          discountTotal: eur(0),
          subtotal: eur(500),
          taxTotal: eur(105),
          total: eur(605),
        },
      }),
      { seller, buyer },
    );

    expect(tags(document.xml, "cbc:TaxAmount")).toEqual(["1.05", "1.05"]);
    expect(tags(document.xml, "cbc:TaxableAmount")).toEqual(["5.00"]);
    expect(tags(document.xml, "cbc:PayableAmount")).toEqual(["6.05"]);
    expect(document.xml).not.toContain("PayableRoundingAmount");
  });

  it("refuses an invoice with charges added after issue", () => {
    const charged = invoice({
      charges: [{ id: "fee-1", amount: eur(500), description: "Reminder fee" }],
      chargedTotal: eur(500),
    });

    expect(() => toUbl(charged, { seller, buyer })).toThrow(
      /charges added after issue/,
    );
    expect(() =>
      toUbl(
        { ...charged, charges: [], chargedTotal: eur(0) },
        { seller, buyer },
      ),
    ).not.toThrow();
  });

  it("writes a credit note with its billing reference and exemption reasons", () => {
    const document = toUbl(
      invoice({
        kind: "credit_note",
        identifier: "CN-0001",
        lines: [line("Export", 1, 5000, 0, 0, "ae")],
        totals: {
          listTotal: eur(5000),
          discountTotal: eur(0),
          subtotal: eur(5000),
          taxTotal: eur(0),
          total: eur(5000),
        },
      }),
      { seller, buyer, billingReference: "INV-0001", paymentTerms: "Offset" },
    );

    expect(document.type).toBe("CreditNote");
    expect(document.xml).toContain("<CreditNote xmlns=");
    expect(tags(document.xml, "cbc:CreditNoteTypeCode")).toEqual(["381"]);
    expect(tags(document.xml, "cbc:CreditedQuantity")).toEqual(["1"]);
    expect(document.xml).not.toContain("cbc:DueDate");
    expect(tags(document.xml, "cbc:TaxExemptionReasonCode")).toEqual([
      "VATEX-EU-AE",
    ]);
    expect(tags(document.xml, "cbc:TaxExemptionReason")).toEqual([
      "Reverse charge",
    ]);
    expect(document.xml).toContain(
      "<cac:InvoiceDocumentReference><cbc:ID>INV-0001</cbc:ID>",
    );
  });

  it("refuses drafts, gross totals stored as net, rated exemptions and totals the lines don't give", () => {
    expect(() => toUbl(draft(), { seller, buyer })).toThrow(/draft/);
    expect(() =>
      toUbl(invoice({ pricesIncludeTax: true }), { seller, buyer }),
    ).toThrow(/subtotal 209.99 doesn't follow from its lines \(176.27\)/);
    expect(() =>
      toUbl(invoice({ lines: [line("X", 1, 100, 2100, 0, "E")] }), {
        seller,
        buyer,
      }),
    ).toThrow(/needs a 0 rate/);
    expect(() =>
      toUbl(invoice({ totals: { ...invoice().totals, total: eur(1) } }), {
        seller,
        buyer,
      }),
    ).toThrow(/doesn't follow/);
  });

  it("takes the app's category mapping and leaves out the percent for O", () => {
    const document = toUbl(
      invoice({
        lines: [line("Fee", 1, 1000, 0)],
        totals: {
          listTotal: eur(1000),
          discountTotal: eur(0),
          subtotal: eur(1000),
          taxTotal: eur(0),
          total: eur(1000),
        },
        termsDays: 0,
      }),
      { seller, buyer, taxCategory: () => "O", unitCode: "HUR" },
    );

    expect(tags(document.xml, "cbc:Percent")).toEqual([]);
    expect(document.xml).toContain('unitCode="HUR"');
    expect(document.xml).not.toContain("cac:PaymentTerms");
  });
});

/** Rounds half away from zero, as Postgres rounds `numeric`. */
const round = (value: number): number =>
  Math.sign(value) * Math.round(Math.abs(value));

/**
 * The totals the invoices block stores for these lines, counted the way
 * `set_invoice_lines_recount` counts them: each line's tax rounded on its own
 * (out of the gross amount when the prices include tax), grouped per rate and
 * code, and the document discount spread over the groups in that order.
 */
const blockTotals = (
  lines: readonly Line[],
  inclusive: boolean,
  documentDiscount = 0,
): Totals => {
  const counted = lines.map((item) => {
    const list = round(item.quantity * Number(item.unitAmount.amount));
    const discount = round((list * item.discountBps) / 10_000);

    return { item, list, discount, base: list - discount };
  });

  const total = counted.reduce((sum, { base }) => sum + base, 0);

  const divisor = (rate: number): number =>
    inclusive ? 10_000 + rate : 10_000;

  const groups = new Map<
    string,
    { rate: number; amount: number; tax: number }
  >();

  for (const { item, base } of counted) {
    const key = `${String(item.taxRateBps).padStart(6, "0")}:${item.taxCode ?? ""}`;

    const found = groups.get(key) ?? {
      rate: item.taxRateBps,
      amount: 0,
      tax: 0,
    };

    groups.set(key, {
      rate: item.taxRateBps,
      amount: found.amount + base,
      tax:
        found.tax + round((base * item.taxRateBps) / divisor(item.taxRateBps)),
    });
  }

  let before = 0;
  let subtotal = 0;
  let tax = 0;
  let grossTotal = 0;

  for (const [, group] of [...groups].toSorted(([a], [b]) =>
    a < b ? -1 : 1,
  )) {
    const through = before + group.amount;

    const share =
      total > 0
        ? round((documentDiscount * through) / total) -
          round((documentDiscount * before) / total)
        : 0;

    before = through;

    const amount = group.amount - share;

    const groupTax =
      group.tax - round((share * group.rate) / divisor(group.rate));

    subtotal += inclusive ? amount - groupTax : amount;
    tax += groupTax;
    grossTotal += inclusive ? amount : amount + groupTax;
  }

  return {
    listTotal: eur(counted.reduce((sum, { list }) => sum + list, 0)),
    discountTotal: eur(
      counted.reduce((sum, { discount }) => sum + discount, 0) +
        documentDiscount,
    ),
    subtotal: eur(subtotal),
    taxTotal: eur(tax),
    total: eur(grossTotal),
  };
};

const fullLine = (
  description: string,
  quantity: number,
  unit: number,
  taxRateBps: number,
  discountBps = 0,
  taxCode?: string,
): Line => ({
  description,
  quantity,
  unitAmount: eur(unit),
  discountBps,
  taxRateBps,
  ...(taxCode === undefined ? {} : { taxCode }),
});

const gross = (
  lines: readonly Line[],
  documentDiscount = 0,
  overrides: Partial<UblSource> = {},
): UblSource =>
  invoice({
    pricesIncludeTax: true,
    lines,
    totals: blockTotals(lines, true, documentDiscount),
    ...overrides,
  });

/** The fatal rules `coreRulesValidator` finds, all three rule sets. */
const findings = async (document: EInvoiceDocument): Promise<string[]> => {
  const result = await coreRulesValidator({
    xmlParser: fastXmlParser,
  }).validate(document);

  return result.assertions.map(
    (assertion) => `${assertion.rule}: ${assertion.message}`,
  );
};

const cents = (text: string | undefined): number =>
  Math.round(Number(text) * 100);

/** The stated totals in cents, to compare with the stored ones. */
const statedTotals = (xml: string) => ({
  subtotal: cents(tags(xml, "cbc:TaxExclusiveAmount")[0]),
  tax: cents(tags(xml, "cbc:TaxAmount")[0]),
  total: cents(tags(xml, "cbc:TaxInclusiveAmount")[0]),
  payable: cents(tags(xml, "cbc:PayableAmount")[0]),
});

const storedTotals = (totals: Totals) => ({
  subtotal: Number(totals.subtotal.amount),
  tax: Number(totals.taxTotal.amount),
  total: Number(totals.total.amount),
  payable: Number(totals.total.amount),
});

describe("toUbl with prices that include VAT", () => {
  const mixed = [
    fullLine("Consulting", 3, 12_100, 2100, 1000),
    fullLine("Coffee", 7, 199, 900),
    fullLine("Book", 1.5, 1999, 900),
    fullLine("Course", 1, 5000, 0, 0, "E"),
    fullLine("Installation abroad", 2, 7550, 0, 0, "AE"),
    fullLine("Shipping", 1, 1495, 2100),
  ];

  it("states net lines whose totals are the stored gross totals to the cent", async () => {
    const source = gross(mixed, 1000);

    const document = toUbl(source, {
      seller,
      buyer,
      documentCharge: (item) =>
        item.description === "Shipping" ? { code: "FC" } : undefined,
    });

    expect(await findings(document)).toEqual([]);
    expect(statedTotals(document.xml)).toEqual(storedTotals(source.totals));
    expect(document.xml).not.toContain("PayableRoundingAmount");

    // 3 x 121.00 less 10% is 326.70 gross, 270.00 net and 56.70 VAT. 7 x 1.99
    // is 13.93 gross with 1.15 VAT, so 12.78 net, which 7 doesn't divide.
    expect(tags(document.xml, "cbc:LineExtensionAmount").slice(1)).toEqual([
      "270.00",
      "12.78",
      "27.51",
      "50.00",
      "151.00",
    ]);
    expect(tags(document.xml, "cbc:PriceAmount")).toEqual([
      "100.00",
      "12.78",
      "18.34",
      "50.00",
      "75.50",
    ]);
    expect(tags(document.xml, "cbc:BaseQuantity")).toEqual(["7"]);
    expect(document.xml).toContain(
      '<cbc:BaseQuantity unitCode="C62">7</cbc:BaseQuantity>',
    );
    // The line discount is net: 300.00 less 270.00, with no gross percentage.
    expect(document.xml).toContain(
      '<cbc:AllowanceChargeReason>Discount</cbc:AllowanceChargeReason><cbc:Amount currencyID="EUR">30.00</cbc:Amount></cac:AllowanceCharge>',
    );
    expect(document.xml).not.toContain("MultiplierFactorNumeric");
    // Shipping 14.95 gross is a charge of 12.36 net at 21%.
    expect(document.xml).toContain(
      '<cbc:ChargeIndicator>true</cbc:ChargeIndicator><cbc:AllowanceChargeReasonCode>FC</cbc:AllowanceChargeReasonCode><cbc:AllowanceChargeReason>Shipping</cbc:AllowanceChargeReason><cbc:Amount currencyID="EUR">12.36</cbc:Amount>',
    );
    expect(tags(document.xml, "cbc:ChargeTotalAmount")).toEqual(["12.36"]);
    expect(document.xml.match(/<cac:InvoiceLine>/g)).toHaveLength(5);
    expect(tags(document.xml, "cbc:TaxExemptionReasonCode")).toEqual([
      "VATEX-EU-AE",
    ]);
    expect(tags(document.xml, "cbc:TaxExemptionReason")).toEqual([
      "Exempt from VAT",
      "Reverse charge",
    ]);
  });

  it("spreads the gross document discount and states it net per rate", async () => {
    const lines = [
      fullLine("A", 1, 12_100, 2100),
      fullLine("B", 1, 10_900, 900),
    ];

    const source = gross(lines, 2300);
    const document = toUbl(source, { seller, buyer });

    expect(await findings(document)).toEqual([]);
    expect(statedTotals(document.xml)).toEqual(storedTotals(source.totals));
    // 23.00 over 121.00 and 109.00 is 12.10 and 10.90 gross: 10.00 net each.
    expect(tags(document.xml, "cbc:AllowanceTotalAmount")).toEqual(["20.00"]);
    expect(tags(document.xml, "cbc:TaxableAmount")).toEqual(["90.00", "90.00"]);
    expect(tags(document.xml, "cbc:TaxExclusiveAmount")).toEqual(["180.00"]);
    expect(tags(document.xml, "cbc:TaxInclusiveAmount")).toEqual(["207.00"]);
    expect(tags(document.xml, "cbc:AllowanceChargeReasonCode")).toEqual([
      "95",
      "95",
    ]);
  });

  it("puts the cent a per-group rounding leaves on the group's largest line", async () => {
    // 1.00, 1.00 and 3 x 1.00 at 21%: 0.17, 0.17 and 0.52 VAT, 0.86 in all,
    // and 0.87 on 5.00 at once. The app stored 4.13 net, 0.87 VAT and 5.00.
    const lines = [
      fullLine("Part 1", 1, 100, 2100),
      fullLine("Part 2", 1, 100, 2100),
      fullLine("Big part", 3, 100, 2100),
    ];

    const document = toUbl(
      invoice({
        pricesIncludeTax: true,
        lines,
        totals: {
          listTotal: eur(500),
          discountTotal: eur(0),
          subtotal: eur(413),
          taxTotal: eur(87),
          total: eur(500),
        },
      }),
      { seller, buyer },
    );

    expect(await findings(document)).toEqual([]);
    // Per line: 0.83, 0.83 and 2.48 net, 4.14; the group is 4.13.
    expect(tags(document.xml, "cbc:LineExtensionAmount")).toEqual([
      "4.13",
      "0.83",
      "0.83",
      "2.47",
    ]);
    expect(tags(document.xml, "cbc:PriceAmount")).toEqual([
      "0.83",
      "0.83",
      "2.47",
    ]);
    expect(tags(document.xml, "cbc:BaseQuantity")).toEqual(["3"]);
    expect(tags(document.xml, "cbc:TaxAmount")).toEqual(["0.87", "0.87"]);
    expect(tags(document.xml, "cbc:TaxInclusiveAmount")).toEqual(["5.00"]);
    expect(document.xml).not.toContain("PayableRoundingAmount");
  });

  it("refuses a gross total that differs from the stated one", () => {
    const source = gross(mixed.slice(0, 2));

    expect(() =>
      toUbl(
        { ...source, totals: { ...source.totals, total: eur(1) } },
        { seller, buyer },
      ),
    ).toThrow(/total 0.01 doesn't follow/);
  });

  it("writes a gross credit note with a reverse-charge line", async () => {
    const lines = [
      fullLine("Returned consulting", 2, 12_100, 2100),
      fullLine("Returned book", 3, 1999, 900),
      fullLine("Returned installation", 1, 7550, 0, 0, "AE"),
    ];

    const source = gross(lines, 0, {
      kind: "credit_note",
      identifier: "CN-0002",
    });

    const document = toUbl(source, {
      seller,
      buyer,
      billingReference: "INV-0001",
    });

    expect(document.type).toBe("CreditNote");
    expect(await findings(document)).toEqual([]);
    expect(statedTotals(document.xml)).toEqual(storedTotals(source.totals));
    expect(tags(document.xml, "cbc:CreditedQuantity")).toEqual(["2", "3", "1"]);
    // 3 x 19.99 is 59.97 gross, 4.95 VAT, 55.02 net: 18.34 a book.
    expect(tags(document.xml, "cbc:PriceAmount")).toEqual([
      "100.00",
      "18.34",
      "75.50",
    ]);
  });

  it("writes document charges on a net invoice too, with the app's discount reason", async () => {
    const lines = [
      fullLine("Widget", 4, 2500, 2100, 500),
      fullLine("Packaging", 1, 350, 2100),
    ];

    const source = invoice({ lines, totals: blockTotals(lines, false, 500) });

    const document = toUbl(source, {
      seller,
      buyer,
      discountReason: { code: "100", reason: "Special agreement" },
      documentCharge: (item) =>
        item.description === "Packaging"
          ? { code: "ABL", reason: "Packaging" }
          : undefined,
    });

    expect(await findings(document)).toEqual([]);
    expect(statedTotals(document.xml)).toEqual(storedTotals(source.totals));
    expect(tags(document.xml, "cbc:AllowanceChargeReasonCode")).toEqual([
      "100",
      "ABL",
      "100",
    ]);
    expect(tags(document.xml, "cbc:ChargeTotalAmount")).toEqual(["3.50"]);
  });

  it("refuses a document whose every line is a charge, and a negative charge", () => {
    const lines = [fullLine("Freight", 1, 1000, 2100)];
    const source = gross(lines);

    expect(() =>
      toUbl(source, { seller, buyer, documentCharge: () => ({ code: "FC" }) }),
    ).toThrow(/BR-16/);
    expect(() =>
      toUbl(gross([...mixed, fullLine("Refund", 1, -500, 2100)]), {
        seller,
        buyer,
        documentCharge: (item) =>
          item.description === "Refund" ? { code: "FC" } : undefined,
      }),
    ).toThrow(/negative amount/);
  });

  it("reads a gross invoice's document back with its totals", async () => {
    const source = gross(mixed, 1000);

    const bill = await fromUbl(toUbl(source, { seller, buyer }).xml, {
      xmlParser: fastXmlParser,
    });

    const net = bill.lines.reduce(
      (sum, item) =>
        sum +
        round(
          round((item.quantity ?? 1) * Number(item.unitAmount.amount)) *
            (1 - (item.discountBps ?? 0) / 10_000),
        ),
      0,
    );

    expect(net).toBe(Number(source.totals.subtotal.amount));
    expect(bill.taxTotal).toEqual(source.totals.taxTotal);
    expect(bill.payable).toEqual(source.totals.total);
  });
});

describe("toUblDebitNote", () => {
  const charged = invoice({
    charges: [
      { id: "wik-1", amount: eur(4000), description: "Collection costs (WIK)" },
    ],
    chargedTotal: eur(4000),
  });

  it("writes charges added after issue as a debit note that refers to the invoice", async () => {
    expect(() => toUbl(charged, { seller, buyer })).toThrow(/toUblDebitNote/);

    const document = toUblDebitNote(charged, {
      seller,
      buyer,
      identifier: "INV-0002",
      issuedOn: Temporal.PlainDate.from("2026-12-01"),
      note: "Buitengerechtelijke incassokosten",
    });

    expect(document).toMatchObject({ type: "Invoice", id: "INV-0002" });
    expect(await findings(document)).toEqual([]);
    expect(tags(document.xml, "cbc:InvoiceTypeCode")).toEqual(["383"]);
    expect(document.xml).toContain(
      "<cac:BillingReference><cac:InvoiceDocumentReference><cbc:ID>INV-0001</cbc:ID><cbc:IssueDate>2026-10-01</cbc:IssueDate></cac:InvoiceDocumentReference></cac:BillingReference>",
    );
    expect(tags(document.xml, "cbc:Name")).toContain("Collection costs (WIK)");
    // Not subject to VAT: no percent and no VAT ids (BR-O-02).
    expect(tags(document.xml, "cbc:Percent")).toEqual([]);
    expect(document.xml).not.toContain("cac:PartyTaxScheme");
    expect(tags(document.xml, "cbc:TaxExemptionReasonCode")).toEqual([
      "VATEX-EU-O",
    ]);
    expect(statedTotals(document.xml)).toEqual({
      subtotal: 4000,
      tax: 0,
      total: 4000,
      payable: 4000,
    });
    expect(tags(document.xml, "cbc:BuyerReference")).toEqual(["Dept 42"]);
    expect(tags(document.xml, "cbc:Note")).toEqual([
      "Buitengerechtelijke incassokosten",
      "Payment within 30 days",
    ]);

    const bill = await fromUbl(document.xml, { xmlParser: fastXmlParser });

    expect(bill).toMatchObject({
      kind: "invoice",
      identifier: "INV-0002",
      billingReference: "INV-0001",
      payable: eur(4000),
      lines: [
        {
          description: "Collection costs (WIK)",
          quantity: 1,
          unitAmount: eur(4000),
          taxCode: "O",
        },
      ],
    });
  });

  it("bills a rated fee with its VAT on top, as a commercial invoice when asked", async () => {
    const document = toUblDebitNote(invoice(), {
      seller,
      buyer,
      identifier: "INV-0003",
      issuedOn: Temporal.PlainDate.from("2026-12-01"),
      dueOn: Temporal.PlainDate.from("2026-12-15"),
      typeCode: "380",
      charges: [
        {
          description: "Reminder fee",
          amount: eur(1250),
          category: "S",
          taxRateBps: 2100,
        },
      ],
    });

    expect(await findings(document)).toEqual([]);
    expect(tags(document.xml, "cbc:InvoiceTypeCode")).toEqual(["380"]);
    expect(tags(document.xml, "cbc:DueDate")).toEqual(["2026-12-15"]);
    expect(document.xml).not.toContain("cac:PaymentTerms");
    expect(statedTotals(document.xml)).toEqual({
      subtotal: 1250,
      tax: 263,
      total: 1513,
      payable: 1513,
    });
  });

  it("refuses drafts, no charges and charges it can't bill", () => {
    const options = {
      seller,
      buyer,
      identifier: "INV-0004",
      issuedOn: Temporal.PlainDate.from("2026-12-01"),
    };

    expect(() => toUblDebitNote(draft(), options)).toThrow(/issue the invoice/);
    expect(() => toUblDebitNote(invoice(), options)).toThrow(/no charge/);
    expect(() =>
      toUblDebitNote(invoice(), {
        ...options,
        charges: [{ description: "Fee", amount: eur(-100) }],
      }),
    ).toThrow(/not positive/);
    expect(() =>
      toUblDebitNote(invoice(), {
        ...options,
        charges: [{ description: "Fee", amount: money(100n, "USD") }],
      }),
    ).toThrow(/in USD/);
  });
});

describe("fromUbl", () => {
  it("reads a written invoice back into a purchase bill", async () => {
    const document = toUbl(invoice(), {
      seller,
      buyer,
      orderReference: "PO-1",
    });

    const bill = await fromUbl(document.xml);

    expect(bill).toMatchObject({
      kind: "invoice",
      identifier: "INV-0001",
      currency: "EUR",
      orderReference: "PO-1",
      seller: {
        name: "Acme B.V.",
        endpoint: { scheme: "0106", id: "12345678" },
        vatId: "NL123456789B01",
        legalId: { id: "12345678", scheme: "0106" },
        contact: { email: "billing@acme.test" },
        address: { city: "Utrecht", postalCode: "3511 AA", country: "NL" },
      },
      buyer: { name: "Buyer & Co", address: { country: "BE" } },
      input: {
        title: "Acme B.V. INV-0001",
        direction: "purchase",
        supplierReference: "INV-0001",
        currency: "EUR",
        termsDays: 30,
        note: "Thanks <3",
      },
    });
    expect(bill.issuedOn.toString()).toBe("2026-10-01");
    expect(bill.dueOn?.toString()).toBe("2026-10-31");
    expect(bill.lines).toEqual([
      {
        description: "Consulting",
        quantity: 2,
        unitAmount: eur(10_000),
        discountBps: 1000,
        taxRateBps: 2100,
        taxCode: "S",
      },
      {
        description: "Book",
        quantity: 1.5,
        unitAmount: eur(1999),
        taxRateBps: 900,
        taxCode: "S",
      },
    ]);
    expect(bill.taxTotal).toEqual(eur(4050));
    expect(bill.payable).toEqual(eur(25_049));
  });

  it("keeps lines it can't price exactly as their net amount and documents' allowances as lines", async () => {
    const xml = `<?xml version="1.0"?>
<CreditNote xmlns="urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2" xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2" xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2">
  <cbc:ID>CN-9</cbc:ID>
  <cbc:IssueDate>2026-10-02</cbc:IssueDate>
  <cbc:DocumentCurrencyCode>EUR</cbc:DocumentCurrencyCode>
  <cac:BillingReference><cac:InvoiceDocumentReference><cbc:ID>INV-8</cbc:ID></cac:InvoiceDocumentReference></cac:BillingReference>
  <cac:AccountingSupplierParty><cac:Party><cbc:EndpointID schemeID="0088">5790000435968</cbc:EndpointID><cac:PartyLegalEntity><cbc:RegistrationName>Supplier A/S</cbc:RegistrationName></cac:PartyLegalEntity></cac:Party></cac:AccountingSupplierParty>
  <cac:AccountingCustomerParty><cac:Party><cbc:EndpointID schemeID="0106">1</cbc:EndpointID><cac:PartyName><cbc:Name>Us</cbc:Name></cac:PartyName><cac:PostalAddress><cac:Country><cbc:IdentificationCode>NL</cbc:IdentificationCode></cac:Country></cac:PostalAddress></cac:Party></cac:AccountingCustomerParty>
  <cac:PaymentMeans><cbc:PaymentMeansCode>30</cbc:PaymentMeansCode><cbc:PaymentDueDate>2026-10-12</cbc:PaymentDueDate></cac:PaymentMeans>
  <cac:AllowanceCharge><cbc:ChargeIndicator>true</cbc:ChargeIndicator><cbc:AllowanceChargeReason>Freight</cbc:AllowanceChargeReason><cbc:Amount currencyID="EUR">5.00</cbc:Amount><cac:TaxCategory><cbc:ID>S</cbc:ID><cbc:Percent>25</cbc:Percent></cac:TaxCategory></cac:AllowanceCharge>
  <cac:AllowanceCharge><cbc:ChargeIndicator>false</cbc:ChargeIndicator><cbc:Amount currencyID="EUR">1.00</cbc:Amount><cac:TaxCategory><cbc:ID>S</cbc:ID><cbc:Percent>25</cbc:Percent></cac:TaxCategory></cac:AllowanceCharge>
  <cac:TaxTotal><cbc:TaxAmount currencyID="EUR">3.33</cbc:TaxAmount></cac:TaxTotal>
  <cac:LegalMonetaryTotal><cbc:PayableAmount currencyID="EUR">16.66</cbc:PayableAmount></cac:LegalMonetaryTotal>
  <cac:CreditNoteLine><cbc:ID>1</cbc:ID><cbc:CreditedQuantity unitCode="C62">3</cbc:CreditedQuantity><cbc:LineExtensionAmount currencyID="EUR">3.33</cbc:LineExtensionAmount><cac:Item><cbc:Name>Screws</cbc:Name><cac:ClassifiedTaxCategory><cbc:ID>S</cbc:ID><cbc:Percent>25</cbc:Percent></cac:ClassifiedTaxCategory></cac:Item><cac:Price><cbc:PriceAmount currencyID="EUR">1.111</cbc:PriceAmount></cac:Price></cac:CreditNoteLine>
  <cac:CreditNoteLine><cbc:ID>2</cbc:ID><cbc:CreditedQuantity unitCode="C62">1</cbc:CreditedQuantity><cbc:LineExtensionAmount currencyID="EUR">4.00</cbc:LineExtensionAmount><cac:AllowanceCharge><cbc:ChargeIndicator>true</cbc:ChargeIndicator><cbc:Amount currencyID="EUR">1.00</cbc:Amount></cac:AllowanceCharge><cac:Item><cbc:Description>Bolt</cbc:Description></cac:Item><cac:Price><cbc:PriceAmount currencyID="EUR">3.00</cbc:PriceAmount></cac:Price></cac:CreditNoteLine>
</CreditNote>`;

    const bill = await fromUbl(xml, { xmlParser: fastXmlParser });

    expect(bill.kind).toBe("credit_note");
    expect(bill.billingReference).toBe("INV-8");
    expect(bill.dueOn?.toString()).toBe("2026-10-12");
    expect(bill.seller).toEqual({
      name: "Supplier A/S",
      endpoint: { scheme: "0088", id: "5790000435968" },
      address: { country: "" },
    });
    expect(bill.lines).toEqual([
      {
        description: "Screws",
        quantity: 1,
        unitAmount: eur(333),
        taxRateBps: 2500,
        taxCode: "S",
      },
      { description: "Bolt", quantity: 1, unitAmount: eur(400), taxRateBps: 0 },
      {
        description: "Freight",
        quantity: 1,
        unitAmount: eur(500),
        taxRateBps: 2500,
        taxCode: "S",
      },
      {
        description: "Discount",
        quantity: 1,
        unitAmount: eur(-100),
        taxRateBps: 2500,
        taxCode: "S",
      },
    ]);
    expect(bill.input.termsDays).toBe(10);
  });

  it("reads a corrective invoice with party details and lines it can't price", async () => {
    const party = (role: string, inner: string) =>
      `<cac:${role}><cac:Party><cbc:EndpointID>9</cbc:EndpointID>${inner}</cac:Party></cac:${role}>`;

    const xml = `<Invoice xmlns:cac="a" xmlns:cbc="b">
  <cbc:ID>INV-3</cbc:ID>
  <cbc:IssueDate>2026-10-05</cbc:IssueDate>
  <cbc:DueDate>2026-10-01</cbc:DueDate>
  <cbc:InvoiceTypeCode>381</cbc:InvoiceTypeCode>
  <cbc:DocumentCurrencyCode>EUR</cbc:DocumentCurrencyCode>
  ${party("AccountingSupplierParty", "<cac:PartyName><cbc:Name>Shop</cbc:Name></cac:PartyName><cac:PartyTaxScheme><cbc:CompanyID>NL1</cbc:CompanyID><cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:PartyTaxScheme><cac:PartyLegalEntity><cbc:RegistrationName>Shop Holding</cbc:RegistrationName><cbc:CompanyID>77</cbc:CompanyID></cac:PartyLegalEntity><cac:Contact><cbc:Name>Ann</cbc:Name><cbc:Telephone>123</cbc:Telephone></cac:Contact>")}
  ${party("AccountingCustomerParty", "<cac:PartyName><cbc:Name>Us</cbc:Name></cac:PartyName>")}
  <cac:TaxTotal><cbc:TaxAmount>0</cbc:TaxAmount></cac:TaxTotal>
  <cac:LegalMonetaryTotal><cbc:PayableAmount>9</cbc:PayableAmount></cac:LegalMonetaryTotal>
  <cac:InvoiceLine><cbc:InvoicedQuantity>2</cbc:InvoicedQuantity><cbc:LineExtensionAmount>2.00</cbc:LineExtensionAmount><cac:Price><cbc:PriceAmount>10.00</cbc:PriceAmount><cbc:BaseQuantity>10</cbc:BaseQuantity></cac:Price></cac:InvoiceLine>
  <cac:InvoiceLine><cbc:InvoicedQuantity>-1</cbc:InvoicedQuantity><cbc:LineExtensionAmount>-3.00</cbc:LineExtensionAmount><cac:Item><cbc:Name>Return</cbc:Name></cac:Item><cac:Price><cbc:PriceAmount>3.00</cbc:PriceAmount></cac:Price></cac:InvoiceLine>
  <cac:InvoiceLine><cbc:InvoicedQuantity>1e2</cbc:InvoicedQuantity><cbc:LineExtensionAmount>4.00</cbc:LineExtensionAmount></cac:InvoiceLine>
  <cac:InvoiceLine><cbc:LineExtensionAmount>6.00</cbc:LineExtensionAmount><cac:Price><cbc:PriceAmount>6.00</cbc:PriceAmount></cac:Price></cac:InvoiceLine>
</Invoice>`;

    const bill = await fromUbl(xml, { xmlParser: fastXmlParser });

    expect(bill.kind).toBe("credit_note");
    expect(bill.input.termsDays).toBeUndefined();
    expect(bill.seller).toEqual({
      name: "Shop",
      endpoint: { scheme: "", id: "9" },
      address: { country: "" },
      vatId: "NL1",
      legalName: "Shop Holding",
      legalId: { id: "77" },
      contact: { name: "Ann", phone: "123" },
    });
    expect(
      bill.lines.map((found) => [found.quantity, found.unitAmount]),
    ).toEqual([
      [1, eur(200)],
      [1, eur(-300)],
      [1, eur(400)],
      [1, eur(600)],
    ]);
    expect(bill.lines[0]?.description).toBe("Line");
  });

  it("names what a document is missing", async () => {
    const head =
      '<Invoice xmlns:cbc="x" xmlns:cac="y"><cbc:ID>1</cbc:ID><cbc:IssueDate>2026-10-01</cbc:IssueDate><cbc:DocumentCurrencyCode>EUR</cbc:DocumentCurrencyCode>';

    await expect(
      fromUbl(`${head}</Invoice>`, { xmlParser: fastXmlParser }),
    ).rejects.toThrow(/no AccountingSupplierParty/);
    await expect(
      fromUbl(
        `${head}<cac:AccountingSupplierParty><cac:Party><cbc:EndpointID>1</cbc:EndpointID></cac:Party></cac:AccountingSupplierParty></Invoice>`,
        { xmlParser: fastXmlParser },
      ),
    ).rejects.toThrow(/has no name/);
    await expect(
      fromUbl(
        `${head}<cac:AccountingSupplierParty><cac:Party><cbc:EndpointID>1</cbc:EndpointID><cac:PartyName><cbc:Name>A</cbc:Name></cac:PartyName></cac:Party></cac:AccountingSupplierParty><cac:AccountingCustomerParty><cac:Party><cbc:EndpointID>2</cbc:EndpointID><cac:PartyName><cbc:Name>B</cbc:Name></cac:PartyName></cac:Party></cac:AccountingCustomerParty><cac:TaxTotal><cbc:TaxAmount>1.001</cbc:TaxAmount></cac:TaxTotal></Invoice>`,
        { xmlParser: fastXmlParser },
      ),
    ).rejects.toThrow(/is not an amount in EUR/);
    await expect(fromUbl("<Order/>")).rejects.toThrow(/not a UBL/);
    await expect(
      fromUbl(
        '<Invoice xmlns:cbc="x"><cbc:ID>1</cbc:ID><cbc:DocumentCurrencyCode>XXY</cbc:DocumentCurrencyCode></Invoice>',
      ),
    ).rejects.toThrow(/ISO 4217/);
    await expect(
      fromUbl(
        '<Invoice xmlns:cbc="x"><cbc:DocumentCurrencyCode>EUR</cbc:DocumentCurrencyCode></Invoice>',
      ),
    ).rejects.toThrow(/no number/);
  });
});

describe("eInvoiceChannelOf", () => {
  it("accepts apiVersion 1 and refuses others", () => {
    const channel = {
      apiVersion: 1 as const,
      key: "test",
      send: async () => ({ messageId: "m-1" }),
    };

    expect(eInvoiceChannelOf(channel)).toBe(channel);
    expect(() =>
      // @ts-expect-error a channel for a later contract.
      eInvoiceChannelOf({ ...channel, apiVersion: 2 }),
    ).toThrow(/API 2/);
  });
});
