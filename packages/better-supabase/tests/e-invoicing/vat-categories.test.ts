import * as fastXmlParser from "fast-xml-parser";
import { describe, expect, it } from "vitest";

import type { Invoice } from "../../src/blocks/invoices/index.ts";
import type { UblOptions, UblSource } from "../../src/e-invoicing/index.ts";

import { money } from "../../src/commerce/money.ts";
import {
  coreRulesValidator,
  peppolBis3Format,
  toUbl,
  vatCategoryOf,
  VATEX_CODES,
} from "../../src/e-invoicing/index.ts";
import { TAX_CODE_TYPES } from "../../src/sql/modules/tax-sql.ts";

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
};

const buyer = {
  name: "Buyer NV",
  endpoint: { scheme: "0208", id: "0123456789" },
  address: { city: "Brussels", country: "BE" },
  vatId: "BE0123456789",
};

/** One line of 100.00 at `rateBps` with tax code `taxCode`. */
const invoice = (
  taxCode: string | undefined,
  rateBps: number,
  overrides: Partial<UblSource> = {},
): UblSource => {
  const tax = (10_000 * rateBps) / 10_000;

  return {
    kind: "invoice",
    identifier: "INV-1",
    issuedOn: Temporal.PlainDate.from("2026-10-01"),
    dueOn: Temporal.PlainDate.from("2026-10-31"),
    currency: "EUR",
    termsDays: 30,
    pricesIncludeTax: false,
    buyerReference: "Dept 42",
    lines: [
      {
        description: "Goods",
        quantity: 1,
        unitAmount: eur(10_000),
        discountBps: 0,
        taxRateBps: rateBps,
        ...(taxCode === undefined ? {} : { taxCode }),
      },
    ],
    totals: {
      listTotal: eur(10_000),
      discountTotal: eur(0),
      subtotal: eur(10_000),
      taxTotal: eur(tax),
      total: eur(10_000 + tax),
    },
    ...overrides,
  };
};

const options = (extra: Partial<UblOptions> = {}): UblOptions => ({
  seller,
  buyer,
  taxCodes: [
    { code: "NL-HIGH", type: "sales" },
    { code: "NL-ZERO", type: "zero" },
    { code: "NL-EXEMPT", type: "exempt" },
    { code: "RC", type: "reverse_charge" },
    { code: "ICP", type: "intra_eu_goods" },
    { code: "EXPORT", type: "export" },
    { code: "MARGIN", type: "margin" },
  ],
  ...extra,
});

const tags = (xml: string, name: string): string[] =>
  [...xml.matchAll(new RegExp(`<${name}[^>]*>([^<]*)</${name}>`, "g"))].map(
    (match) => match[1] ?? "",
  );

const validate = async (xml: string): Promise<string[]> =>
  (
    await coreRulesValidator({
      ruleSets: ["en16931", "peppol-bis-3"],
      xmlParser: fastXmlParser,
    }).validate({ type: "Invoice", id: "INV-1", xml })
  ).assertions.map((assertion) => assertion.rule);

describe("vatCategoryOf", () => {
  it("maps every tax code type to a UNCL 5305 category", () => {
    const codes = Object.fromEntries(
      TAX_CODE_TYPES.map((type) => [type, vatCategoryOf(type).code]),
    );

    expect(codes).toEqual({
      sales: "S",
      purchase: "S",
      exempt: "E",
      zero: "Z",
      reverse_charge: "AE",
      intra_eu_goods: "K",
      intra_eu_services: "K",
      export: "G",
      margin: "E",
    });
    expect(vatCategoryOf("margin").exemption).toEqual({
      code: "VATEX-EU-F",
      reason: VATEX_CODES["VATEX-EU-F"].reason,
    });
    expect(vatCategoryOf("reverse_charge").exemption?.code).toBe("VATEX-EU-AE");
  });
});

describe("toUbl VAT categories", () => {
  it("states each tax code's category and passes the category rules", async () => {
    for (const [code, category, reason] of [
      ["NL-HIGH", "S", undefined],
      ["NL-ZERO", "Z", undefined],
      ["NL-EXEMPT", "E", undefined],
      ["RC", "AE", "VATEX-EU-AE"],
      ["EXPORT", "G", "VATEX-EU-G"],
      ["MARGIN", "E", "VATEX-EU-F"],
    ] as const) {
      const rate = category === "S" ? 2100 : 0;
      const document = toUbl(invoice(code, rate), options());

      expect(tags(document.xml, "cbc:ID")).toContain(category);
      expect(tags(document.xml, "cbc:TaxExemptionReasonCode")).toEqual(
        reason === undefined ? [] : [reason],
      );
      expect(await validate(document.xml)).toEqual([]);
    }
  });

  it("needs a delivery date and country for an intra-community supply", async () => {
    const bare = toUbl(invoice("ICP", 0), options());

    expect(await validate(bare.xml)).toEqual(["BR-IC-11", "BR-IC-12"]);

    const delivered = toUbl(
      invoice("ICP", 0, { suppliedOn: Temporal.PlainDate.from("2026-09-28") }),
      options({ delivery: { location: { city: "Brussels", country: "BE" } } }),
    );

    expect(tags(delivered.xml, "cbc:ActualDeliveryDate")).toEqual([
      "2026-09-28",
    ]);
    expect(await validate(delivered.xml)).toEqual([]);
  });

  it("refuses a 0% line it can't place and an unknown tax code", () => {
    expect(() => toUbl(invoice(undefined, 0), options())).toThrow(
      /no tax code and a 0 rate/,
    );
    expect(() => toUbl(invoice("OTHER", 0), options())).toThrow(
      /taxCodes doesn't list/,
    );
    expect(() => toUbl(invoice("NL-HIGH", 0), options())).toThrow(
      /S needs a rate above 0/,
    );
    expect(() =>
      toUbl(
        invoice("X", 0),
        options({
          taxCodes: [
            { code: "X", type: "zero" },
            { code: "X", type: "exempt" },
          ],
        }),
      ),
    ).toThrow(/both zero and exempt/);
  });

  it("refuses two exemption reasons in one breakdown", () => {
    const base = invoice("MARGIN", 0);
    const first = base.lines[0]!;

    const two = invoice("MARGIN", 0, {
      lines: [
        { ...first, unitAmount: eur(5000) },
        { ...first, unitAmount: eur(5000), taxCode: "NL-EXEMPT" },
      ],
    });

    expect(() => toUbl(two, options())).toThrow(/two exemption reasons/);
    expect(() =>
      toUbl(
        two,
        options({
          exemptions: { E: { code: "VATEX-EU-132", reason: "Medical care" } },
        }),
      ),
    ).toThrow(/two exemption reasons/);
  });
});

describe("peppolBis3Format", () => {
  it("takes the tax codes for each invoice", async () => {
    const format = peppolBis3Format({
      parties: () => ({ seller, buyer }),
      taxCodes: () => [{ code: "RC", type: "reverse_charge" }],
    });

    // SAFETY: toUbl reads only the UblSource fields of the invoice.
    const document = await format.render(invoice("RC", 0) as Invoice, {
      organizationId: "o",
      endpoints: {},
    });

    expect(tags(document.xml, "cbc:TaxExemptionReasonCode")).toEqual([
      "VATEX-EU-AE",
    ]);
  });
});

describe("toUbl Peppol details", () => {
  it("writes each line's unit and refuses a unit it can't read", () => {
    const base = invoice("NL-HIGH", 2100);
    const first = base.lines[0]!;

    const document = toUbl(
      { ...base, lines: [{ ...first, unit: "hours" }] },
      options(),
    );

    expect(document.xml).toContain('unitCode="HUR"');
    expect(() =>
      toUbl({ ...base, lines: [{ ...first, unit: "Stunde" }] }, options()),
    ).toThrow(/Recommendation 20/);
  });

  it("needs a buyer or order reference and writes the order reference", async () => {
    const { buyerReference: _dropped, ...rest } = invoice("NL-HIGH", 2100);

    expect(() => toUbl(rest, options())).toThrow(/R003/);

    const ordered = toUbl({ ...rest, orderReference: "PO-7" }, options());

    expect(tags(ordered.xml, "cbc:BuyerReference")).toEqual([]);
    expect(ordered.xml).toContain("<cac:OrderReference><cbc:ID>PO-7</cbc:ID>");
    expect(await validate(ordered.xml)).toEqual([]);

    const unreferenced = ordered.xml.replace(
      "<cac:OrderReference><cbc:ID>PO-7</cbc:ID></cac:OrderReference>",
      "",
    );

    expect(await validate(unreferenced)).toEqual(["PEPPOL-EN16931-R003"]);
  });

  it("writes the payee, the period and an embedded PDF in UBL order", async () => {
    const document = toUbl(
      invoice("NL-HIGH", 2100),
      options({
        payee: {
          name: "Factor BV",
          id: { id: "5790000435975", scheme: "0088" },
        },
        period: {
          start: Temporal.PlainDate.from("2026-09-01"),
          end: Temporal.PlainDate.from("2026-09-30"),
        },
        attachments: [
          {
            id: "INV-1",
            description: "Invoice as PDF",
            content: new TextEncoder().encode("%PDF-1.7"),
            mimeCode: "application/pdf",
            filename: "INV-1.pdf",
          },
        ],
      }),
    );

    expect(document.xml).toContain(
      '<cbc:EmbeddedDocumentBinaryObject mimeCode="application/pdf" filename="INV-1.pdf">JVBERi0xLjc=</cbc:EmbeddedDocumentBinaryObject>',
    );
    expect(document.xml).toContain(
      '<cac:PayeeParty><cac:PartyIdentification><cbc:ID schemeID="0088">5790000435975</cbc:ID></cac:PartyIdentification><cac:PartyName><cbc:Name>Factor BV</cbc:Name>',
    );

    const order = [
      "cbc:BuyerReference",
      "cac:InvoicePeriod",
      "cac:AdditionalDocumentReference",
      "cac:AccountingSupplierParty",
      "cac:AccountingCustomerParty",
      "cac:PayeeParty",
      "cac:PaymentTerms",
      "cac:TaxTotal",
    ].map((name) => document.xml.indexOf(`<${name}`));

    expect(order).toEqual(order.toSorted((a, b) => a - b));
    expect(order.every((index) => index > 0)).toBe(true);
    expect(await validate(document.xml)).toEqual([]);
    expect(() =>
      toUbl(
        invoice("NL-HIGH", 2100),
        options({
          period: {
            start: Temporal.PlainDate.from("2026-09-30"),
            end: Temporal.PlainDate.from("2026-09-01"),
          },
        }),
      ),
    ).toThrow(/BR-29/);
  });

  it("refuses a currency with three decimals", () => {
    const kwd = (amount: number) => money(BigInt(amount), "KWD");

    expect(() =>
      toUbl(
        invoice("NL-HIGH", 2100, {
          currency: "KWD",
          lines: [
            {
              description: "Goods",
              quantity: 1,
              unitAmount: kwd(10_000),
              discountBps: 0,
              taxRateBps: 2100,
              taxCode: "NL-HIGH",
            },
          ],
          totals: {
            listTotal: kwd(10_000),
            discountTotal: kwd(0),
            subtotal: kwd(10_000),
            taxTotal: kwd(2100),
            total: kwd(12_100),
          },
        }),
        options(),
      ),
    ).toThrow(/at most two decimals/);
  });
});

describe("coreRulesValidator Peppol rules", () => {
  it("reports other currencies, two tax totals, bad dates and long decimals", async () => {
    const { xml } = toUbl(invoice("NL-HIGH", 2100), options());

    expect(
      await validate(
        xml.replace(
          '<cbc:PayableAmount currencyID="EUR">',
          '<cbc:PayableAmount currencyID="USD">',
        ),
      ),
    ).toEqual(["PEPPOL-EN16931-R051"]);

    const taxTotal = /<cac:TaxTotal>.*<\/cac:TaxTotal>/.exec(xml)?.[0] ?? "";

    expect(
      await validate(xml.replace(taxTotal, taxTotal + taxTotal)),
    ).toContain("PEPPOL-EN16931-R053");
    expect(
      await validate(
        xml.replace(
          "<cbc:DueDate>2026-10-31</cbc:DueDate>",
          "<cbc:DueDate>2026-02-30</cbc:DueDate>",
        ),
      ),
    ).toEqual(["PEPPOL-EN16931-F001"]);
    expect(
      await validate(
        xml.replace(
          '<cbc:PayableAmount currencyID="EUR">121.00</cbc:PayableAmount>',
          '<cbc:PayableAmount currencyID="EUR">121.000</cbc:PayableAmount>',
        ),
      ),
    ).toEqual(["BR-DEC-18"]);
  });

  it("reports a reverse charge without the buyer's VAT id and a rated exempt line", async () => {
    const { vatId: _vat, ...noVat } = buyer;
    const reverse = toUbl(invoice("RC", 0), options({ buyer: noVat }));

    expect(await validate(reverse.xml)).toEqual(["BR-AE-02"]);

    const exempt = toUbl(invoice("NL-EXEMPT", 0), options());

    expect(
      await validate(
        exempt.xml
          .replace(
            /<cbc:TaxExemptionReason>[^<]*<\/cbc:TaxExemptionReason>/,
            "",
          )
          .replace(
            "<cac:ClassifiedTaxCategory><cbc:ID>E</cbc:ID><cbc:Percent>0</cbc:Percent>",
            "<cac:ClassifiedTaxCategory><cbc:ID>E</cbc:ID><cbc:Percent>9</cbc:Percent>",
          ),
      ),
    ).toEqual(["BR-E-05", "BR-E-10"]);
  });
});

describe("not subject to VAT (O)", () => {
  const notSubject = (extra: Partial<UblOptions> = {}): UblOptions =>
    options({ taxCategory: () => "O", ...extra });

  it("leaves out the VAT ids on a document with only O lines (BR-O-02)", async () => {
    const document = toUbl(invoice(undefined, 0), notSubject());

    expect(document.xml).not.toContain(seller.vatId);
    expect(document.xml).not.toContain(buyer.vatId);
    expect(await validate(document.xml)).toEqual([]);
  });

  it("refuses a document that mixes O with another category (BR-O-11)", () => {
    const mixed = invoice(undefined, 0, {
      lines: [
        {
          description: "Fee",
          quantity: 1,
          unitAmount: eur(10_000),
          discountBps: 0,
          taxRateBps: 0,
          taxCode: "OUT",
        },
        {
          description: "Goods",
          quantity: 1,
          unitAmount: eur(10_000),
          discountBps: 0,
          taxRateBps: 2100,
          taxCode: "NL-HIGH",
        },
      ],
      totals: {
        listTotal: eur(20_000),
        discountTotal: eur(0),
        subtotal: eur(20_000),
        taxTotal: eur(2100),
        total: eur(22_100),
      },
    });

    expect(() =>
      toUbl(
        mixed,
        options({
          taxCategory: (line) => (line.taxCode === "OUT" ? "O" : "S"),
        }),
      ),
    ).toThrow(/BR-O-11/);
  });

  it("reports VAT ids, a rate and other categories next to O", async () => {
    const { xml } = toUbl(invoice(undefined, 0), notSubject());

    const withVat = xml.replace(
      "<cac:PartyLegalEntity>",
      `<cac:PartyTaxScheme><cbc:CompanyID>${seller.vatId}</cbc:CompanyID><cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:PartyTaxScheme><cac:PartyLegalEntity>`,
    );

    expect(await validate(withVat)).toEqual(["BR-O-02"]);

    // A standard rated line and a zero rated one, the latter relabelled O.
    const { xml: two } = toUbl(
      invoice(undefined, 0, {
        lines: [
          {
            description: "Goods",
            quantity: 1,
            unitAmount: eur(10_000),
            discountBps: 0,
            taxRateBps: 2100,
            taxCode: "NL-HIGH",
          },
          {
            description: "Fee",
            quantity: 1,
            unitAmount: eur(10_000),
            discountBps: 0,
            taxRateBps: 0,
            taxCode: "NL-ZERO",
          },
        ],
        totals: {
          listTotal: eur(20_000),
          discountTotal: eur(0),
          subtotal: eur(20_000),
          taxTotal: eur(2100),
          total: eur(22_100),
        },
      }),
      options(),
    );

    const relabelled = two
      .replace(
        "<cac:ClassifiedTaxCategory><cbc:ID>Z</cbc:ID>",
        "<cac:ClassifiedTaxCategory><cbc:ID>O</cbc:ID>",
      )
      .replace(
        "<cac:TaxCategory><cbc:ID>Z</cbc:ID>",
        "<cac:TaxCategory><cbc:ID>O</cbc:ID>",
      );

    expect(await validate(relabelled)).toEqual(
      expect.arrayContaining(["BR-O-02", "BR-O-05", "BR-O-11", "BR-O-12"]),
    );
  });
});

describe("BR-CO-17 on many lines", () => {
  it("refuses a category tax more than 1.00 from its taxable amount times its rate", () => {
    // 250 lines of 0.05 at 10%: 0.005 tax each, rounded up to 0.01 per line,
    // 2.50 in all; the 12.50 taxable amount at 10% is 1.25.
    const lines = Array.from({ length: 250 }, (_, index) => ({
      description: `Part ${index + 1}`,
      quantity: 1,
      unitAmount: eur(5),
      discountBps: 0,
      taxRateBps: 1000,
      taxCode: "NL-HIGH",
    }));

    const many = (count: number) =>
      invoice("NL-HIGH", 1000, {
        lines: lines.slice(0, count),
        totals: {
          listTotal: eur(5 * count),
          discountTotal: eur(0),
          subtotal: eur(5 * count),
          taxTotal: eur(count),
          total: eur(6 * count),
        },
      });

    // Without the check the document fails BR-CO-17 and BR-S-09 downstream.
    expect(() => toUbl(many(250), options())).toThrow(/BR-CO-17/);
  });

  it("writes and accepts lines whose tax drifts by less than 1.00", async () => {
    // 150 lines: 1.50 counted per line, 0.75 over the 7.50 taxable amount.
    const lines = Array.from({ length: 150 }, (_, index) => ({
      description: `Part ${index + 1}`,
      quantity: 1,
      unitAmount: eur(5),
      discountBps: 0,
      taxRateBps: 1000,
      taxCode: "NL-HIGH",
    }));

    const { xml } = toUbl(
      invoice("NL-HIGH", 1000, {
        lines,
        totals: {
          listTotal: eur(750),
          discountTotal: eur(0),
          subtotal: eur(750),
          taxTotal: eur(150),
          total: eur(900),
        },
      }),
      options(),
    );

    expect(await validate(xml)).toEqual([]);
  });
});
