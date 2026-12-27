import * as fastXmlParser from "fast-xml-parser";
import { describe, expect, it } from "vitest";

import type { Line } from "../../src/blocks/invoices/invoices.ts";
import type {
  EInvoiceChannel,
  EInvoiceDocument,
  UblOptions,
  UblRounding,
  UblSource,
} from "../../src/e-invoicing/index.ts";

import { money } from "../../src/commerce/money.ts";
import { roundDiv } from "../../src/core/round-div.ts";
import {
  allValidators,
  channelValidator,
  coreRulesValidator,
  fromCii,
  peppolBis3Format,
  toCii,
  toUbl,
  xrechnungValidator,
} from "../../src/e-invoicing/index.ts";

const eur = (amount: bigint | number) => money(BigInt(amount), "EUR");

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
  contact: { name: "Ann", phone: "030 1234567", email: "billing@acme.test" },
};

const buyer = {
  name: "Buyer GmbH",
  endpoint: { scheme: "9930", id: "DE123456788" },
  address: { city: "Berlin", postalCode: "10115", country: "DE" },
  vatId: "DE123456788",
};

const line = (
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

const perGroup: UblRounding = { per: "vat-group" };

/** Quantities have four decimals and discounts four, so this holds any line. */
const SCALE = 10n ** 8n;

/**
 * The totals of an app that sums unrounded line amounts per rate, takes the
 * discount on the whole invoice off those sums, and rounds each once.
 */
const stored = (
  lines: readonly Line[],
  discount: { readonly bps?: number; readonly amount?: number } = {},
  inclusive = false,
): UblSource["totals"] => {
  const sums = new Map<number, bigint>();
  let lineDiscounts = 0n;

  for (const item of lines) {
    const units = BigInt(Math.round(item.quantity * 10_000));
    const list = roundDiv(units * item.unitAmount.amount, 10_000n);

    lineDiscounts += roundDiv(list * BigInt(item.discountBps), 10_000n);
    sums.set(
      item.taxRateBps,
      (sums.get(item.taxRateBps) ?? 0n) +
        units * item.unitAmount.amount * BigInt(10_000 - item.discountBps),
    );
  }

  const total = [...sums.values()].reduce((sum, value) => sum + value, 0n);

  const kept =
    total * BigInt(10_000 - (discount.bps ?? 0)) -
    BigInt(discount.amount ?? 0) * SCALE * 10_000n;

  let before = 0n;
  let subtotal = 0n;
  let tax = 0n;

  for (const [rate, sum] of sums) {
    const amount = roundDiv(sum * kept, total * 10_000n * SCALE);

    const groupTax = roundDiv(
      amount * BigInt(rate),
      BigInt(inclusive ? 10_000 + rate : 10_000),
    );

    before += roundDiv(sum, SCALE);
    subtotal += inclusive ? amount - groupTax : amount;
    tax += groupTax;
  }

  const documentDiscount = before - subtotal - (inclusive ? tax : 0n);

  return {
    listTotal: eur(before + lineDiscounts),
    discountTotal: eur(lineDiscounts + documentDiscount),
    subtotal: eur(subtotal),
    taxTotal: eur(tax),
    total: eur(subtotal + tax),
  };
};

const invoice = (
  lines: readonly Line[],
  overrides: Partial<UblSource> = {},
): UblSource => ({
  kind: "invoice",
  identifier: "INV-0001",
  issuedOn: Temporal.PlainDate.from("2026-10-01"),
  dueOn: Temporal.PlainDate.from("2026-10-31"),
  currency: "EUR",
  termsDays: 30,
  pricesIncludeTax: false,
  buyerReference: "Dept 42",
  lines,
  totals: stored(lines),
  ...overrides,
});

const write = (
  source: UblSource,
  options: Partial<UblOptions> = {},
): EInvoiceDocument =>
  toUbl(source, { seller, buyer, rounding: perGroup, ...options });

const tags = (xml: string, name: string): string[] =>
  [...xml.matchAll(new RegExp(`<${name}[^>]*>([^<]*)</${name}>`, "g"))].map(
    (match) => match[1] ?? "",
  );

/**
 * An access point that checks the two Peppol line rules with an amount in them,
 * in the words of the official Schematron: `PEPPOL-EN16931-R040` and `R120`.
 */
const channel: EInvoiceChannel = {
  apiVersion: 1,
  key: "ap",
  send: () => Promise.resolve({ messageId: "m" }),
  validate: ({ xml }) => {
    const lines = xml.match(/<cac:(Invoice|CreditNote)Line>.*?<\/cac:\1Line>/g);

    const broken = (lines ?? []).flatMap((element) => {
      const read = (name: string): number | undefined => {
        const [value] = tags(element, `cbc:${name}`);

        return value === undefined ? undefined : Number(value);
      };

      const quantity = read("InvoicedQuantity") ?? read("CreditedQuantity");
      const price = (read("PriceAmount") ?? 0) / (read("BaseQuantity") ?? 1);
      const off = read("Amount") ?? 0;
      const percentage = read("MultiplierFactorNumeric");
      const base = read("BaseAmount") ?? 0;
      const net = read("LineExtensionAmount") ?? 0;

      const slack = (a: number, b: number): boolean =>
        Math.abs(a - b) <= 0.02 + 1e-9;

      return [
        ...(slack(net, (quantity ?? 0) * price - off)
          ? []
          : ["PEPPOL-EN16931-R120"]),
        ...(percentage === undefined || slack(off, (base * percentage) / 100)
          ? []
          : ["PEPPOL-EN16931-R040"]),
      ];
    });

    return Promise.resolve({
      valid: broken.length === 0,
      validator: "ap",
      assertions: broken.map((rule) => ({
        rule,
        flag: "fatal" as const,
        message: rule,
        source: "access-point" as const,
      })),
    });
  },
};

const findings = async (document: EInvoiceDocument): Promise<string[]> => {
  const result = await allValidators(
    coreRulesValidator({ xmlParser: fastXmlParser }),
    channelValidator(channel),
  ).validate(document);

  return result.assertions.map(
    (assertion) => `${assertion.rule}: ${assertion.message}`,
  );
};

const cents = (text: string | undefined): bigint =>
  BigInt(Math.round(Number(text) * 100));

/** Valid, with the stored totals stated to the cent and no BT-114. */
const expectStored = async (
  document: EInvoiceDocument,
  { totals }: UblSource,
): Promise<void> => {
  expect(await findings(document)).toEqual([]);
  expect({
    subtotal: cents(tags(document.xml, "cbc:TaxExclusiveAmount")[0]),
    tax: cents(tags(document.xml, "cbc:TaxAmount")[0]),
    payable: cents(tags(document.xml, "cbc:PayableAmount")[0]),
  }).toEqual({
    subtotal: totals.subtotal.amount,
    tax: totals.taxTotal.amount,
    payable: totals.total.amount,
  });
  expect(document.xml).not.toContain("PayableRoundingAmount");
};

const discounted = [line("Tile", 1, 1250, 2100, 500)];
const thirds = ["A", "B", "C"].map((name) => line(name, 0.3333, 1000, 2100));

describe("toUbl with totals rounded per VAT group", () => {
  it("takes a cent the lines miss off the line's discount", async () => {
    // 12.50 less 5% is 11.875: the group stores 11.88, the line counts 11.87.
    const source = invoice(discounted);

    expect(source.totals.subtotal).toEqual(eur(1188));
    expect(() => toUbl(source, { seller, buyer })).toThrow(
      /subtotal 11.88 doesn't follow from its lines \(11.87\)/,
    );

    const { xml, ...document } = write(source);

    await expectStored({ ...document, xml }, source);

    expect(tags(xml, "cbc:LineExtensionAmount")).toEqual(["11.88", "11.88"]);
    expect(tags(xml, "cbc:PriceAmount")).toEqual(["12.50"]);
    expect(tags(xml, "cbc:MultiplierFactorNumeric")).toEqual(["5"]);
    expect(tags(xml, "cbc:Amount")).toEqual(["0.62"]);
    expect(tags(xml, "cbc:BaseAmount")).toEqual(["12.50"]);
  });

  it("puts a cent the lines miss into the price of a line without a discount", async () => {
    // 3 x 0.3333 x 10.00 is 9.999: 10.00 for the group, 9.99 for the lines.
    const source = invoice(thirds);
    const document = write(source);

    expect(source.totals.subtotal).toEqual(eur(1000));

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:LineExtensionAmount")).toEqual([
      "10.00",
      "3.34",
      "3.33",
      "3.33",
    ]);
    expect(tags(document.xml, "cbc:InvoicedQuantity")).toEqual([
      "0.3333",
      "0.3333",
      "0.3333",
    ]);
    expect(tags(document.xml, "cbc:PriceAmount")).toEqual([
      "3.34",
      "10.00",
      "10.00",
    ]);
    expect(tags(document.xml, "cbc:BaseQuantity")).toEqual(["0.3333"]);
  });

  it("takes the cents off when the lines add up to more than the group", async () => {
    // 3 x 0.6667 x 10.00 is 20.001: 20.00 for the group, 20.01 for the lines.
    const lines = ["A", "B", "C"].map((name) => line(name, 0.6667, 1000, 2100));
    const source = invoice(lines);
    const document = write(source);

    expect(source.totals.subtotal).toEqual(eur(2000));

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:LineExtensionAmount")).toEqual([
      "20.00",
      "6.66",
      "6.67",
      "6.67",
    ]);

    // 1.11 less 5% is 1.0545: 1.05 a line, and 3.1635 for three.
    const reduced = invoice(
      ["A", "B", "C"].map((name) => line(name, 1, 111, 2100, 500)),
    );

    expect(reduced.totals.subtotal).toEqual(eur(316));

    const raised = write(reduced);

    await expectStored(raised, reduced);

    expect(tags(raised.xml, "cbc:Amount")).toEqual(["0.05", "0.06", "0.06"]);
  });

  it("gives each rate its own cents and its own tax", async () => {
    const lines = [
      ...thirds,
      line("Book", 0.6667, 1000, 900),
      line("Magazine", 0.6667, 1000, 900),
      line("Atlas", 0.6667, 1000, 900),
    ];

    const source = invoice(lines);
    const document = write(source);

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:TaxableAmount")).toEqual(["10.00", "20.00"]);
    expect(tags(document.xml, "cbc:TaxAmount")).toEqual([
      "3.90",
      "2.10",
      "1.80",
    ]);
    expect(tags(document.xml, "cbc:LineExtensionAmount")).toEqual([
      "30.00",
      "3.34",
      "3.33",
      "3.33",
      "6.66",
      "6.67",
      "6.67",
    ]);
  });

  it("combines line discounts with a percentage off the whole invoice", async () => {
    const lines = [
      line("Tile", 1, 1250, 2100, 500),
      line("Grout", 2.5, 333, 2100, 750),
      line("Book", 0.3333, 1999, 900, 500),
    ];

    const source = invoice(lines, { totals: stored(lines, { bps: 750 }) });

    await expectStored(
      write(source, {
        rounding: { per: "vat-group", documentDiscount: { bps: 750 } },
      }),
      source,
    );
  });

  it("takes the document discount off the unrounded sums, in the app's cents", async () => {
    // 10.45 and 10.925 less 10% are 9.405 and 9.8325: 9.41 and 9.83, with 0.85
    // and 2.06 VAT. In whole cents the spread gives 9.40 and 9.84, with 2.92.
    const lines = [
      line("Book", 1, 1100, 900, 500),
      line("Tile", 1, 1150, 2100, 500),
    ];

    const source = invoice(lines, { totals: stored(lines, { bps: 1000 }) });

    expect(() => write(source)).toThrow(
      /tax 2.91 doesn't follow from its lines/,
    );

    const document = write(source, {
      rounding: { per: "vat-group", documentDiscount: { bps: 1000 } },
    });

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:TaxableAmount")).toEqual(["9.41", "9.83"]);
    expect(tags(document.xml, "cbc:TaxAmount")).toEqual([
      "2.91",
      "0.85",
      "2.06",
    ]);
  });

  it("takes a fixed discount off after the percentage", async () => {
    const lines = [...thirds, line("Book", 1, 1100, 900, 500)];

    const source = invoice(lines, {
      totals: stored(lines, { bps: 1000, amount: 125 }),
    });

    const rounding: UblRounding = {
      per: "vat-group",
      documentDiscount: { bps: 1000, amount: eur(125) },
    };

    await expectStored(write(source, { rounding }), source);
  });

  it("reads the document discount from discountTotal without one in the option", async () => {
    const lines = [...thirds, line("Tile", 1, 1250, 2100, 500)];
    const source = invoice(lines, { totals: stored(lines, { amount: 250 }) });
    const document = write(source);

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:AllowanceTotalAmount")).toEqual(["2.50"]);
  });

  it("states one document discount for a group with two tax codes", async () => {
    const lines = [
      line("Goods", 0.3333, 1000, 2100, 0, "high"),
      line("Services", 0.3333, 1000, 2100, 0, "high-services"),
      line("Rest", 0.3333, 1000, 2100, 0, "high"),
    ];

    const source = invoice(lines, { totals: stored(lines, { bps: 1000 }) });

    const document = write(source, {
      taxCategory: () => "S",
      rounding: { per: "vat-group", documentDiscount: { bps: 1000 } },
    });

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:AllowanceTotalAmount")).toEqual(["1.00"]);
  });

  it("writes a fixed line discount that doesn't divide", async () => {
    // 3 x 33.33 less 10.00 is 89.99, stated as one unit. 0.3333 x 10.00 less
    // 1.00 has a fraction of a cent, so its discount is a line of its own.
    const lines = [
      line("Support", 1, 8999, 2100),
      line("Travel", 0.3333, 1000, 2100),
      line("Discount on travel", -1, 100, 2100),
      line("Tile", 1, 1250, 2100, 500),
    ];

    const source = invoice(lines);
    const document = write(source);

    // 89.99 + 3.333 - 1.00 + 11.875 is 104.198; the lines give 104.19.
    expect(source.totals.subtotal).toEqual(eur(10_420));

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:LineExtensionAmount")).toEqual([
      "104.20",
      "90.00",
      "3.33",
      "-1.00",
      "11.87",
    ]);
  });

  it("keeps the amount of a deposit deduction larger than any line", async () => {
    const lines = [
      ...["A", "B", "C"].map((name) => line(name, 3.3333, 1000, 2100)),
      line("Deposit invoice INV-0000", -1, 5000, 2100),
    ];

    const source = invoice(lines);
    const document = write(source);

    // 3 x 33.333 is 99.999, less 50.00: 50.00, where the lines give 49.99.
    expect(source.totals.subtotal).toEqual(eur(5000));

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:LineExtensionAmount")).toEqual([
      "50.00",
      "33.34",
      "33.33",
      "33.33",
      "-50.00",
    ]);
    expect(tags(document.xml, "cbc:PriceAmount").at(-1)).toBe("50.00");
  });

  it("puts the cents on a deduction when the group is negative", async () => {
    const lines = [
      line("Work", 1, 1000, 2100),
      line("Deposit", -3.3333, 1000, 2100),
      line("Deposit", -3.3333, 1000, 2100),
      line("Deposit", -3.3333, 1000, 2100),
    ];

    const source = invoice(lines, { kind: "credit_note" });
    const document = write(source, { billingReference: "INV-0000" });

    expect(source.totals.subtotal).toEqual(eur(-9000));

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:LineExtensionAmount")).toEqual([
      "-90.00",
      "10.00",
      "-33.34",
      "-33.33",
      "-33.33",
    ]);
    expect(document.xml).not.toMatch(/<cbc:PriceAmount[^>]*>-/);
  });

  it("writes a credit note", async () => {
    const source = invoice([...thirds, ...discounted], { kind: "credit_note" });
    const document = write(source, { billingReference: "INV-0000" });

    expect(document.type).toBe("CreditNote");

    await expectStored(document, source);
  });

  it.each(["AE", "E", "O"])(
    "writes lines without VAT of category %s",
    async (code) => {
      const lines = ["A", "B", "C"].map((name) =>
        line(name, 0.3333, 1000, 0, 0, code),
      );

      const source = invoice(lines);
      const document = write(source);

      await expectStored(document, source);

      expect(tags(document.xml, "cbc:TaxableAmount")).toEqual(["10.00"]);
    },
  );

  it("spreads cents the largest line doesn't have over the next ones", async () => {
    // 10 lines of 0.006 round to 0.01 each and to 0.06 together.
    const source = invoice(
      Array.from({ length: 10 }, (_, index) =>
        line(`Call ${index}`, 0.6, 1, 2100),
      ),
    );

    const document = write(source);

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:LineExtensionAmount")).toEqual([
      "0.06",
      ...Array.from({ length: 4 }, () => "0.00"),
      ...Array.from({ length: 6 }, () => "0.01"),
    ]);
  });

  it("drops the percentage, then the discount, when many cents land on a line", async () => {
    // 20 lines of 1.00 less 1.5% are 0.985 each, and 0.98 as a line.
    const parts = Array.from({ length: 20 }, (_, index) =>
      line(`Part ${index}`, 1, 100, 2100, 150),
    );

    const source = invoice([line("Machine", 1, 10_000, 2100, 500), ...parts]);
    const document = write(source);

    await expectStored(document, source);

    expect(tags(document.xml, "cbc:Amount")).toEqual([
      "4.90",
      ...parts.map(() => "0.02"),
    ]);
    expect(tags(document.xml, "cbc:BaseAmount")).toHaveLength(20);

    const small = invoice(parts);
    const lumped = write(small);

    await expectStored(lumped, small);

    expect(tags(lumped.xml, "cbc:Amount")).toHaveLength(19);
    expect(tags(lumped.xml, "cbc:PriceAmount")[0]).toBe("1.08");
  });

  it("rounds a gross invoice per group before it takes the VAT out", async () => {
    const lines = [...thirds, line("Book", 1, 1250, 900, 500)];

    const source = invoice(lines, {
      pricesIncludeTax: true,
      totals: stored(lines, {}, true),
    });

    expect(() => toUbl(source, { seller, buyer })).toThrow(/doesn't follow/);

    await expectStored(write(source), source);
  });

  it("writes the same bytes when no cents are missing", () => {
    const lines = [
      line("Consulting", 2, 10_000, 2100, 1000),
      line("Book", 1.5, 2000, 900),
    ];

    const totals = stored(lines, { amount: 1000 });

    for (const kind of ["invoice", "credit_note"] as const) {
      const source = invoice(lines, { kind, totals });

      expect(write(source)).toEqual(toUbl(source, { seller, buyer }));
    }
  });

  it("still refuses totals that don't follow", () => {
    const source = invoice(thirds);

    for (const totals of [
      { ...source.totals, subtotal: eur(999) },
      { ...source.totals, taxTotal: eur(209) },
      { ...source.totals, total: eur(1) },
    ]) {
      expect(() => write({ ...source, totals })).toThrow(/doesn't follow/);
    }
  });

  it("refuses a document discount it can't read", () => {
    const source = invoice(thirds);

    for (const documentDiscount of [
      { bps: -1 },
      { bps: 10_001 },
      { bps: 0.5 },
      { amount: eur(-1) },
    ]) {
      expect(() =>
        write(source, { rounding: { per: "vat-group", documentDiscount } }),
      ).toThrow(/from 0 to 10000/);
    }

    expect(() =>
      write(source, {
        rounding: {
          per: "vat-group",
          documentDiscount: { amount: money(1n, "USD") },
        },
      }),
    ).toThrow(/in USD, and the invoice in EUR/);
  });

  it("carries the totals into XRechnung, CII and the Peppol format", async () => {
    const source = invoice([...thirds, ...discounted]);
    const payment = { iban: "NL91ABNA0417164300" };
    const german = write(source, { profile: "xrechnung-3.0", payment });

    const { assertions } = await xrechnungValidator({
      xmlParser: fastXmlParser,
    }).validate(german);

    expect(assertions).toEqual([]);

    const cii = await toCii(source, {
      seller,
      buyer,
      rounding: perGroup,
      xmlParser: fastXmlParser,
    });

    const bill = await fromCii(cii.xml, { xmlParser: fastXmlParser });

    expect(bill.taxTotal).toEqual(source.totals.taxTotal);
    expect(bill.payable).toEqual(source.totals.total);

    const rendered = await peppolBis3Format({
      parties: () => ({ seller, buyer }),
      options: () => ({ rounding: perGroup }),
    }).render(
      // SAFETY: the format hands the invoice to toUbl, which reads UblSource.
      source as Parameters<ReturnType<typeof peppolBis3Format>["render"]>[0],
      { organizationId: "o" },
    );

    expect(rendered).toEqual(write(source));
  });
});
