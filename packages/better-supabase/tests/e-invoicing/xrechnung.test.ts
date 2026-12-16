import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";

import type { UblOptions, UblSource } from "../../src/e-invoicing/index.ts";

import { money } from "../../src/commerce/money.ts";
import {
  coreRulesValidator,
  PEPPOL_BIS_CUSTOMIZATION,
  peppolBis3Format,
  toUbl,
  XRECHNUNG_CUSTOMIZATION,
  XRECHNUNG_FORMAT,
  xrechnungFormat,
  xrechnungValidator,
} from "../../src/e-invoicing/index.ts";

const eur = (amount: number) => money(BigInt(amount), "EUR");
const LEITWEG_ID = "04011000-12345-03";

const line = (
  description: string,
  amount: number,
  taxRateBps: number,
  taxCode?: string,
) => ({
  description,
  quantity: 1,
  unitAmount: eur(amount),
  discountBps: 0,
  taxRateBps,
  ...(taxCode === undefined ? {} : { taxCode }),
});

const invoice = (overrides: Partial<UblSource> = {}): UblSource => ({
  kind: "invoice",
  identifier: "RE-2027-1",
  issuedOn: Temporal.PlainDate.from("2027-01-05"),
  dueOn: Temporal.PlainDate.from("2027-01-19"),
  currency: "EUR",
  termsDays: 14,
  pricesIncludeTax: false,
  buyerReference: LEITWEG_ID,
  lines: [line("Beratung", 100_000, 1900)],
  totals: {
    listTotal: eur(100_000),
    discountTotal: eur(0),
    subtotal: eur(100_000),
    taxTotal: eur(19_000),
    total: eur(119_000),
  },
  ...overrides,
});

const parties = {
  seller: {
    name: "Beispiel GmbH",
    endpoint: { scheme: "9930", id: "DE123456789" },
    address: { city: "Berlin", postalCode: "10115", country: "DE" },
    vatId: "DE123456789",
    legalId: { id: "HRB 1234" },
    contact: {
      name: "Erika Muster",
      phone: "+49 30 123456",
      email: "rechnung@example.de",
    },
  },
  buyer: {
    name: "Stadt Musterstadt",
    endpoint: { scheme: "0204", id: LEITWEG_ID },
    address: { city: "Bremen", postalCode: "28195", country: "DE" },
  },
};

const options = (overrides: Partial<UblOptions> = {}): UblOptions => ({
  profile: "xrechnung-3.0",
  ...parties,
  payment: { iban: "DE89 3704 0044 0532 0130 00" },
  ...overrides,
});

const validate = async (xml: string, validator = xrechnungValidator()) =>
  (await validator.validate({ type: "Invoice", id: "x", xml })).assertions.map(
    ({ rule, flag }) => `${flag} ${rule}`,
  );

const { xml: VALID } = toUbl(
  invoice(),
  options({
    delivery: {
      location: { city: "Bremen", postalCode: "28195", country: "DE" },
    },
  }),
);

describe("toUbl with the XRechnung profile", () => {
  it("names XRechnung and passes its rules", async () => {
    expect(VALID).toContain(
      `<cbc:CustomizationID>${XRECHNUNG_CUSTOMIZATION}</cbc:CustomizationID>`,
    );
    expect(await validate(VALID)).toEqual([]);
  });

  // The digest of the same document written before the profile option existed.
  it("leaves the Peppol document byte for byte the same", () => {
    const peppol = toUbl(invoice(), { ...options(), profile: "peppol-bis-3" });
    const { profile: _profile, ...rest } = options();

    expect(peppol.xml).toContain(PEPPOL_BIS_CUSTOMIZATION);
    expect(toUbl(invoice(), rest).xml).toBe(peppol.xml);
    expect(createHash("sha256").update(peppol.xml).digest("hex")).toBe(
      "3d388cc9ba7e9ba0d5542e5c47bc25f9b44c5be5f323eba4b0e78033dfdf1932",
    );
  });

  it("refuses a document without the terms XRechnung requires", () => {
    const write = () =>
      toUbl(invoice({ orderReference: "PO-1" }), {
        profile: "xrechnung-3.0",
        seller: { ...parties.seller, address: { country: "DE" }, contact: {} },
        buyer: { ...parties.buyer, address: { country: "DE" } },
        buyerReference: " ",
        payment: { code: "30" },
        delivery: { location: { country: "DE" } },
        attachments: [1, 2].map((id) => ({
          id: String(id),
          content: new Uint8Array([1]),
          mimeCode: "application/pdf" as const,
          filename: "same.pdf",
        })),
      });

    expect(write).toThrow(/^toUbl: XRechnung needs /);

    for (const rule of [
      "3",
      "4",
      "5",
      "6",
      "7",
      "8",
      "9",
      "10",
      "11",
      "15",
      "22",
      "23-a",
    ]) {
      expect(write).toThrow(`(BR-DE-${rule})`);
    }

    const { payment: _payment, ...unpaid } = options();

    expect(() => toUbl(invoice(), unpaid)).toThrow("(BR-DE-1)");
  });

  it("states a 0 rate for a breakdown not subject to VAT (BR-DE-14)", async () => {
    const source = invoice({
      lines: [line("Schadenersatz", 100_000, 0, "O")],
      totals: {
        listTotal: eur(100_000),
        discountTotal: eur(0),
        subtotal: eur(100_000),
        taxTotal: eur(0),
        total: eur(100_000),
      },
    });

    const { xml } = toUbl(source, options());

    expect(xml.match(/<cbc:Percent>/g)).toHaveLength(1);
    expect(await validate(xml)).toEqual([]);
    expect(
      toUbl(source, options({ profile: "peppol-bis-3" })).xml,
    ).not.toContain("<cbc:Percent>");
  });

  it("ends a cash discount line with a line break (BR-DE-18)", async () => {
    const note = (paymentTerms: string) =>
      /<cbc:Note>([^<]*)<\/cbc:Note>/.exec(
        toUbl(invoice(), options({ paymentTerms })).xml,
      )?.[1];

    expect(note("#SKONTO#TAGE=7#PROZENT=2.00#")).toBe(
      "#SKONTO#TAGE=7#PROZENT=2.00#\n",
    );
    expect(note("Zahlbar sofort")).toBe("Zahlbar sofort");
  });
});

describe("xrechnungFormat", () => {
  it("renders the XRechnung profile under its own key", async () => {
    const config = {
      parties: () => parties,
      options: () => ({ payment: { iban: "DE89370400440532013000" } }),
    };

    // SAFETY: the formats read only the fields of UblSource.
    const source = invoice() as Parameters<
      ReturnType<typeof xrechnungFormat>["render"]
    >[0];

    const context = { organizationId: "o" };
    const german = xrechnungFormat(config);
    const peppol = await peppolBis3Format(config).render(source, context);

    expect(german.key).toBe(XRECHNUNG_FORMAT);
    expect((await german.render(source, context)).xml).toContain(
      XRECHNUNG_CUSTOMIZATION,
    );
    expect(peppol.xml).toContain(PEPPOL_BIS_CUSTOMIZATION);
  });
});

const swap = (from: RegExp | string, to: string) => (xml: string) => {
  const changed = xml.replace(from, to);

  expect(changed).not.toBe(xml);

  return changed;
};

const MEANS = /<cac:PaymentMeans>.*<\/cac:PaymentMeans>/;
const ACCOUNT = /<cac:PayeeFinancialAccount>.*<\/cac:PayeeFinancialAccount>/;

const MANDATE =
  "<cac:PaymentMandate><cbc:ID>M-1</cbc:ID><cac:PayerFinancialAccount><cbc:ID>DE89370400440532013000</cbc:ID></cac:PayerFinancialAccount></cac:PaymentMandate>";

const CARD =
  "<cac:CardAccount><cbc:PrimaryAccountNumberID>1234</cbc:PrimaryAccountNumberID><cbc:NetworkID>VISA</cbc:NetworkID></cac:CardAccount>";

const means = (code: string, body: string) =>
  swap(
    MEANS,
    `<cac:PaymentMeans><cbc:PaymentMeansCode>${code}</cbc:PaymentMeansCode>${body}</cac:PaymentMeans>`,
  );

const attachment = (body: string) =>
  swap(
    "<cac:AccountingSupplierParty>",
    `<cac:AdditionalDocumentReference><cbc:ID>A</cbc:ID><cac:Attachment>${body}</cac:Attachment></cac:AdditionalDocumentReference><cac:AccountingSupplierParty>`,
  );

const FILE =
  '<cbc:EmbeddedDocumentBinaryObject mimeCode="application/pdf" filename="a.pdf">AA==</cbc:EmbeddedDocumentBinaryObject>';

/** One change per rule; each was also checked against KoSIT's validator. */
const BROKEN: readonly (readonly [
  readonly string[],
  (xml: string) => string,
])[] = [
  [["fatal BR-DE-1"], swap(MEANS, "")],
  [["fatal BR-DE-2"], swap(/<cac:Contact>.*<\/cac:Contact>/, "")],
  [["fatal BR-DE-3"], swap("<cbc:CityName>Berlin</cbc:CityName>", "")],
  [["fatal BR-DE-4"], swap("<cbc:PostalZone>10115</cbc:PostalZone>", "")],
  [["fatal BR-DE-5"], swap("<cbc:Name>Erika Muster</cbc:Name>", "")],
  [["fatal BR-DE-6"], swap(/<cbc:Telephone>.*<\/cbc:Telephone>/, "")],
  [["fatal BR-DE-7"], swap(/<cbc:ElectronicMail>.*<\/cbc:ElectronicMail>/, "")],
  [
    ["fatal BR-DE-8"],
    swap(
      "<cbc:CityName>Bremen</cbc:CityName><cbc:PostalZone>",
      "<cbc:PostalZone>",
    ),
  ],
  [["fatal BR-DE-9"], swap("<cbc:PostalZone>28195</cbc:PostalZone>", "")],
  [
    ["fatal BR-DE-10"],
    swap("<cac:Address><cbc:CityName>Bremen</cbc:CityName>", "<cac:Address>"),
  ],
  [
    ["fatal BR-DE-11"],
    swap(
      "<cac:Address><cbc:CityName>Bremen</cbc:CityName><cbc:PostalZone>28195</cbc:PostalZone>",
      "<cac:Address><cbc:CityName>Bremen</cbc:CityName>",
    ),
  ],
  [
    ["fatal BR-DE-15"],
    swap(/<cbc:BuyerReference>.*<\/cbc:BuyerReference>/, ""),
  ],
  [["warning BR-DE-17"], swap(">380<", ">383<")],
  [["fatal BR-DE-18"], swap("Payment within 14 days", "#SKONTO#TAGE=7#")],
  [
    ["warning BR-DE-19"],
    swap("DE89370400440532013000", "DE00370400440532013000"),
  ],
  [
    ["fatal BR-DE-25-a", "warning BR-DE-20"],
    means("59", "<cbc:PaymentID>x</cbc:PaymentID>"),
  ],
  [["warning BR-DE-21"], swap("xrechnung_3.0<", "xrechnung_2.3<")],
  [["fatal BR-DE-22"], (xml) => attachment(FILE)(attachment(FILE)(xml))],
  [["fatal BR-DE-23-a", "warning BR-DE-19"], swap(ACCOUNT, "")],
  [["fatal BR-DE-24-a"], means("54", "")],
  [
    ["fatal BR-DE-24-b"],
    means(
      "54",
      `${CARD}<cac:PayeeFinancialAccount><cbc:ID>DE89370400440532013000</cbc:ID></cac:PayeeFinancialAccount>`,
    ),
  ],
  [["fatal BR-DE-30"], means("59", MANDATE)],
  [["fatal BR-DE-25-b", "fatal BR-DE-30"], means("59", `${CARD}${MANDATE}`)],
  [["warning BR-DE-26"], swap(">380<", ">384<")],
  [["warning BR-DE-27"], swap("+49 30 123456", "12")],
  [["warning BR-DE-28"], swap("rechnung@example.de", "rechnung@example")],
  [
    ["fatal BR-TMP-2"],
    attachment(
      "<cac:ExternalReference><cbc:URI>a.pdf</cbc:URI></cac:ExternalReference>",
    ),
  ],
  [
    ["fatal PEPPOL-EN16931-R001"],
    swap(/<cbc:ProfileID>.*<\/cbc:ProfileID>/, ""),
  ],
];

describe("xrechnungValidator", () => {
  it.each(BROKEN)("reports %j", async (expected, breakIt) => {
    expect((await validate(breakIt(VALID))).toSorted()).toEqual(
      [...expected].toSorted(),
    );
  });

  it("asks for a seller tax registration and a rate per breakdown", async () => {
    const untaxed = VALID.replace(
      /<cac:PartyTaxScheme>.*?<\/cac:PartyTaxScheme>/,
      "",
    );

    expect(await validate(untaxed)).toContain("fatal BR-DE-16");

    const unrated = VALID.replace(
      /(<cac:TaxSubtotal>.*?)<cbc:Percent>19<\/cbc:Percent>/,
      "$1",
    );

    expect(await validate(unrated)).toContain("fatal BR-DE-14");
  });

  it("asks a direct debit for the debited account", async () => {
    const xml = means(
      "59",
      "<cac:PaymentMandate><cbc:ID>M-1</cbc:ID></cac:PaymentMandate>",
    )(VALID);

    expect(await validate(xml)).toEqual([
      "warning BR-DE-20",
      "fatal BR-DE-30",
      "fatal BR-DE-31",
    ]);
  });

  it("reports a credit transfer with a card next to the account", async () => {
    const xml = swap(
      "<cac:PayeeFinancialAccount>",
      `${CARD}<cac:PayeeFinancialAccount>`,
    )(VALID);

    expect(await validate(xml)).toEqual(["fatal BR-DE-23-b"]);
  });

  it("flags a line amount that differs as KoSIT does, as a warning", async () => {
    const xml = swap(
      /(<cac:Price><cbc:PriceAmount currencyID="EUR">)[\d.]+/,
      "$11",
    )(VALID);

    expect(await validate(xml)).toEqual(["warning PEPPOL-EN16931-R120"]);
  });

  it("adds a third party's payment in an extension document (BR-DEX-09)", async () => {
    const paid = VALID.replace(
      "<cac:PaymentTerms>",
      '<cac:PrepaidPayment><cbc:ID>x</cbc:ID><cbc:PaidAmount currencyID="EUR">10.00</cbc:PaidAmount></cac:PrepaidPayment><cac:PaymentTerms>',
    ).replace(
      '<cbc:PayableAmount currencyID="EUR">1190.00',
      '<cbc:PayableAmount currencyID="EUR">1200.00',
    );

    expect(await validate(paid)).toEqual(["fatal BR-CO-16"]);
    expect(
      await validate(
        paid.replace(
          XRECHNUNG_CUSTOMIZATION,
          `${XRECHNUNG_CUSTOMIZATION}#conformant#urn:xeinkauf.de:kosit:extension:xrechnung_3.0`,
        ),
      ),
    ).toEqual([]);
  });

  it("leaves the Peppol rule sets refusing the XRechnung identifier", async () => {
    expect(await validate(VALID, coreRulesValidator())).toEqual([
      "fatal PEPPOL-EN16931-R004",
    ]);
    expect(
      await validate(
        VALID,
        coreRulesValidator({
          ruleSets: ["en16931", "peppol-bis-3", "xrechnung"],
        }),
      ),
    ).toEqual([]);
  });
});
