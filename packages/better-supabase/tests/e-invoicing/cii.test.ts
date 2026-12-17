import { describe, expect, it } from "vitest";

import type { CiiOptions } from "../../src/e-invoicing/index.ts";

import { money } from "../../src/commerce/money.ts";
import { fromCii, fromUbl, toCii, toUbl } from "../../src/e-invoicing/index.ts";
import { invoice } from "./cii-fixtures.ts";
import { buyer, day, seller, tagsOf } from "./trade-fixtures.ts";

const eur = (amount: number) => money(BigInt(amount), "EUR");

/** A party the invoice goes to by mail, so without a participant id. */
const mail = ({ name, address, vatId }: typeof buyer) => ({
  name,
  address,
  ...(vatId === undefined ? {} : { vatId }),
});

const base: CiiOptions = { seller: mail(seller), buyer: mail(buyer) };

describe("toCii", () => {
  it("writes the amounts toUbl writes, without participant ids", async () => {
    const document = await toCii(invoice(), {
      ...base,
      payment: {
        iban: "NL91 ABNA 0417 1643 00",
        bic: "ABNANL2A",
        accountName: "Tools",
      },
    });

    const tags = tagsOf(document.xml);

    expect(document).toMatchObject({
      type: "CrossIndustryInvoice",
      id: "INV-0001",
      profile: "EN16931",
    });
    expect(tags("ram:TypeCode")[0]).toBe("380");
    expect(tags("udt:DateTimeString")).toEqual(["20261001", "20261031"]);
    expect(tags("ram:Content")).toEqual(["Thanks &lt;3"]);
    expect(tags("ram:LineTotalAmount")).toEqual(["200.00", "50.00", "250.00"]);
    expect(tags("ram:CalculatedAmount")).toEqual(["42.00", "4.50"]);
    expect(tags("ram:BasisAmount")).toEqual(["200.00", "50.00"]);
    expect(tags("ram:TaxBasisTotalAmount")).toEqual(["250.00"]);
    expect(tags("ram:TaxTotalAmount")).toEqual(["46.50"]);
    expect(tags("ram:GrandTotalAmount")).toEqual(["296.50"]);
    expect(tags("ram:DuePayableAmount")).toEqual(["296.50"]);
    expect(tags("ram:IBANID")).toEqual(["NL91ABNA0417164300"]);
    expect(tags("ram:AccountName")).toEqual(["Tools"]);
    expect(tags("ram:BICID")).toEqual(["ABNANL2A"]);
    expect(document.xml).not.toContain("URIUniversalCommunication");
  });

  it("keeps the delivery element a CII invoice always has", async () => {
    expect((await toCii(invoice(), base)).xml).toContain(
      "<ram:ApplicableHeaderTradeDelivery/>",
    );
  });

  it("writes a credit note with the invoice it corrects", async () => {
    const { xml } = await toCii(
      invoice({ kind: "credit_note", identifier: "CN-1" }),
      { ...base, billingReference: "INV-0001" },
    );

    expect(tagsOf(xml)("ram:TypeCode")[0]).toBe("381");
    expect(xml).toContain(
      "<ram:InvoiceReferencedDocument><ram:IssuerAssignedID>INV-0001</ram:IssuerAssignedID></ram:InvoiceReferencedDocument>",
    );

    const read = await fromCii(xml);

    expect(read.kind).toBe("credit_note");
    expect(read.billingReference).toBe("INV-0001");
  });

  it("states the exemption reason on the lines in EXTENDED only", async () => {
    const reverse = invoice({
      lines: [{ ...invoice().lines[0]!, taxRateBps: 0, taxCode: "AE" }],
      totals: {
        listTotal: eur(20_000),
        discountTotal: eur(0),
        subtotal: eur(20_000),
        taxTotal: eur(0),
        total: eur(20_000),
      },
    });

    const reasons = async (profile: "EN16931" | "EXTENDED") =>
      tagsOf((await toCii(reverse, { ...base, profile })).xml)(
        "ram:ExemptionReasonCode",
      );

    expect(await reasons("EN16931")).toEqual(["VATEX-EU-AE"]);
    expect(await reasons("EXTENDED")).toEqual(["VATEX-EU-AE", "VATEX-EU-AE"]);
  });

  it("refuses what toUbl refuses, in its own name", async () => {
    const { identifier: _, ...draft } = invoice();

    await expect(toCii(draft, base)).rejects.toThrow(/^toCii: /);
    await expect(
      toCii(invoice({ totals: { ...invoice().totals, total: eur(1) } }), base),
    ).rejects.toThrow(/^toCii: /);
  });
});

describe("fromCii", () => {
  it("reads the same bill as fromUbl reads from the other syntax", async () => {
    const source = invoice({
      buyerReference: "Dept",
      orderReference: "PO-1",
      suppliedOn: day("2026-09-30"),
      totals: {
        listTotal: eur(25_000),
        discountTotal: eur(2500),
        subtotal: eur(22_500),
        taxTotal: eur(4185),
        total: eur(26_685),
      },
    });

    const parties = { seller, buyer };

    const options = {
      ...parties,
      payment: { iban: "NL91ABNA0417164300" },
      period: { start: day("2026-09-01"), end: day("2026-09-30") },
      delivery: { location: buyer.address, name: "Dock" },
      attachments: [
        {
          id: "A",
          description: "Hours",
          content: new TextEncoder().encode("a,b"),
          mimeCode: "text/csv" as const,
          filename: "a.csv",
        },
      ],
    };

    const { xml } = await toCii(source, options);
    const { guideline, ...bill } = await fromCii(xml);

    expect(guideline).toBe("urn:cen.eu:en16931:2017");
    expect(bill).toEqual(await fromUbl(toUbl(source, options).xml));
    expect(xml).toContain(
      '<ram:AttachmentBinaryObject mimeCode="text/csv" filename="a.csv">YSxi<',
    );
    expect(xml).toContain("<ram:ShipToTradeParty><ram:Name>Dock</ram:Name>");
  });

  it("reads parties without a participant id", async () => {
    const read = await fromCii((await toCii(invoice(), base)).xml);

    expect(read.seller).toMatchObject({ name: "Tools & Pots" });
    expect(read.seller).not.toHaveProperty("endpoint");
  });

  it("makes a line of a freight charge and skips grouping lines", async () => {
    const { xml } = await toCii(invoice(), { ...base, profile: "EXTENDED" });

    const [first = ""] =
      /<ram:IncludedSupplyChainTradeLineItem>.*?<\/ram:IncludedSupplyChainTradeLineItem>/.exec(
        xml,
      ) ?? [];

    const extended = xml
      .replace(
        first,
        `${first.replace("</ram:LineID>", "</ram:LineID><ram:LineStatusReasonCode>GROUP</ram:LineStatusReasonCode>")}${first}`,
      )
      .replace(
        "<ram:SpecifiedTradePaymentTerms>",
        "<ram:SpecifiedLogisticsServiceCharge><ram:Description>Freight</ram:Description><ram:AppliedAmount>10.00</ram:AppliedAmount><ram:AppliedTradeTax><ram:TypeCode>VAT</ram:TypeCode><ram:CategoryCode>S</ram:CategoryCode><ram:RateApplicablePercent>21</ram:RateApplicablePercent></ram:AppliedTradeTax></ram:SpecifiedLogisticsServiceCharge><ram:SpecifiedTradePaymentTerms>",
      )
      .replace(
        "<ram:TaxBasisTotalAmount>250.00<",
        "<ram:TaxBasisTotalAmount>260.00<",
      );

    const read = await fromCii(extended);

    expect(
      read.lines.map((entry) => [entry.description, entry.unitAmount]),
    ).toEqual([
      ["Consulting", eur(10_000)],
      ["Book", eur(5000)],
      ["Freight", eur(1000)],
    ]);
  });

  it("takes the VAT in the invoice's currency next to one in another", async () => {
    const { xml } = await toCii(invoice(), base);

    const read = await fromCii(
      xml.replace(
        "<ram:TaxTotalAmount",
        '<ram:TaxTotalAmount currencyID="DKK">347.00</ram:TaxTotalAmount><ram:TaxTotalAmount',
      ),
    );

    expect(read.taxTotal).toEqual(eur(4650));
  });

  const refused = async (change: (xml: string) => string) =>
    fromCii(change((await toCii(invoice(), base)).xml));

  it.each<[string, (xml: string) => string, RegExp]>([
    ["another document", () => "<Invoice/>", /not a Cross Industry Invoice/],
    [
      "a document type declaration",
      (xml) => xml.replace("<rsm:Cross", "<!DOCTYPE x><rsm:Cross"),
      /document type declaration/,
    ],
    [
      "a document without lines",
      (xml) => xml.replace(/<ram:IncludedSupplyChain.*TradeLineItem>/, ""),
      /has no lines; a MINIMUM or BASIC WL/,
    ],
    [
      "lines that don't add up to the total before VAT",
      (xml) =>
        xml.replace(
          "<ram:TaxBasisTotalAmount>250.00<",
          "<ram:TaxBasisTotalAmount>350.00<",
        ),
      /don't add up to the total before VAT \(350.00\)/,
    ],
    [
      "a date in another format",
      (xml) => xml.replace('format="102">20261001<', 'format="616">202640<'),
      /not a date in format 102/,
    ],
  ])("refuses %s", async (_name, change, message) => {
    await expect(refused(change)).rejects.toThrow(message);
  });
});
