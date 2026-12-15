import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import type { AuditBooks, AuditRecord } from "../../src/audit-files/index.ts";

import {
  SAFT_NAMESPACE,
  XAF_4_NAMESPACE,
  XAF_NAMESPACE,
  saftAdapter,
  xafAdapter,
} from "../../src/audit-files/index.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import { xsdProblems } from "./xsd.ts";

const ORDER = "0f8fad5b-d9cb-469f-a165-70867728950e";

const books: AuditBooks = {
  header: {
    fiscalYear: 2026,
    startDate: "2026-04-01",
    endDate: "2027-03-31",
    currency: "EUR",
    company: {
      name: "Acme B.V.",
      registrationNumber: "12345678",
      country: "NL",
      taxId: "NL123456789B01",
    },
    rgsVersion: "3.7",
  },
  accounts: [
    { code: "1100", name: "Bank", type: "asset", rgsCode: "BLimBan" },
    { code: "1300", name: "Receivables", type: "asset" },
    { code: "8000", name: "Revenue", type: "income", rgsCode: "WOmz" },
  ],
  parties: [
    { kind: "customer", code: ORDER, name: "C".repeat(60), country: "NL" },
    { kind: "supplier", code: ORDER, name: "C".repeat(60) },
    { kind: "supplier", code: "S1", name: "Vendor" },
  ],
  taxCodes: [
    { code: "H21", description: "High", rateBps: 2100, type: "sales" },
  ],
  journals: [
    { code: "VK", name: "Sales", type: "sales" },
    { code: "MEM", name: "General", type: "general" },
  ],
  openingBalances: [
    { fiscalYear: 2026, accountCode: "1300", partyCode: ORDER, amount: 600n },
    { fiscalYear: 2026, accountCode: "1300", partyCode: "S1", amount: 400n },
    { fiscalYear: 2026, accountCode: "1100", amount: -1000n },
  ],
  entries: [
    {
      journalCode: "VK",
      id: ORDER,
      date: "2027-02-03",
      lines: [
        { accountCode: "1300", debit: 12_100n, credit: 0n, partyCode: ORDER },
        {
          accountCode: "8000",
          debit: 0n,
          credit: 12_100n,
          taxCode: "H21",
          taxAmount: -2100n,
        },
      ],
    },
  ],
};

const fileOf = (value: AuditBooks = books): string =>
  [...xafAdapter({ createdOn: "2027-04-01" }).export(value)].join("");

async function collect(xml: string): Promise<AuditRecord[]> {
  const records: AuditRecord[] = [];

  for await (const record of xafAdapter({}).parse(xml)) {
    records.push(record);
  }

  return records;
}

describe(`SAF-T ${SPEC_PINS.saftOecd} and XAF ${SPEC_PINS.xaf} and ${SPEC_PINS.xaf4}`, () => {
  it("name the pinned releases in their adapters", () => {
    expect(saftAdapter({}).key).toBe(`saft-oecd-${SPEC_PINS.saftOecd}`);
    expect(xafAdapter({}).key).toBe(`xaf-${SPEC_PINS.xaf4}`);
    expect(xafAdapter({ version: "3.2" }).key).toBe(`xaf-${SPEC_PINS.xaf}`);
    expect(SAFT_NAMESPACE).toBe("urn:OECD:StandardAuditFile-Taxation/2.00");
    expect(XAF_NAMESPACE).toBe("http://www.auditfiles.nl/XAF/3.2");
    expect(XAF_4_NAMESPACE).toBe(
      "http://www.odb.belastingdienst.nl/Belastingdienst/BCPP/1.1/structures/XmlauditfileXAF_4.0",
    );
  });

  it("write the pinned namespace on the root element", () => {
    expect([...saftAdapter({}).export(books)].join("")).toContain(
      SAFT_NAMESPACE,
    );
    expect(
      [...xafAdapter({ version: "3.2" }).export(books)].join(""),
    ).toContain(XAF_NAMESPACE);
    expect(fileOf()).toContain(XAF_4_NAMESPACE);
  });
});

describe("XAF 4.0", () => {
  const official = readFileSync(
    new URL("schemas/xaf-4.0-test.xml", import.meta.url),
    "utf-8",
  );

  it("validates the tax authority's own test file and refuses a broken one", () => {
    expect(xsdProblems("xaf-4.0.xsd", official)).toEqual([]);
    expect(
      xsdProblems(
        "xaf-4.0.xsd",
        official
          .replace("<accTp>B</accTp>", "<accTp>M</accTp>")
          .replace("<curCode>EUR</curCode>", ""),
      ),
    ).toEqual([
      "auditfile/header/curCode occurs 0 times",
      'auditfile/company/generalLedger/ledgerAccount/accTp: "M" is not a accTp',
    ]);
  });

  it("writes a file the official schema accepts", () => {
    expect(xsdProblems("xaf-4.0.xsd", fileOf())).toEqual([]);
    expect(
      xsdProblems(
        "xaf-4.0.xsd",
        fileOf({
          ...books,
          accounts: [],
          parties: [],
          taxCodes: [],
          journals: [],
          openingBalances: [],
          entries: [],
        }),
      ),
    ).toEqual([]);
  });

  it("writes the broken year, the RGS codes and the period of each entry", () => {
    const xml = fileOf();

    expect(xml).toContain("<fiscalYear>2026-2027</fiscalYear>");
    expect(xml).toContain("<RGSVersion>3.7</RGSVersion>");
    expect(xml).toContain("<RGScode>BLimBan</RGScode>");
    // February 2027 is the eleventh period of a year that starts in April.
    expect(xml).toContain("<periodNumber>11</periodNumber><trDt>2027-02-03");
  });

  it("keeps a party once and puts its opening amount there", () => {
    const xml = fileOf();
    const id = ORDER.replaceAll("-", "");

    expect(xml.split(`<customerSupplier><custSupID>${id}<`)).toHaveLength(2);
    expect(xml).toContain("<custSupTp>B</custSupTp>");
    expect(xml).toContain("<opBalDesc>6.00</opBalDesc><opBalTp>D</opBalTp>");
    expect(xml).toContain(
      "<linesCount>2</linesCount><totalDebit>10.00</totalDebit><totalCredit>10.00</totalCredit>",
    );
  });

  it("refuses what the schema cannot hold instead of cutting an identifier", () => {
    expect(() =>
      fileOf({
        ...books,
        accounts: [{ code: "1".repeat(36), name: "Bank", type: "asset" }],
      }),
    ).toThrow(/longer than the 35 characters/);
    expect(() =>
      fileOf({
        ...books,
        header: { ...books.header, company: { name: "Acme B.V." } },
      }),
    ).toThrow(/company\.country and company\.taxId/);
    expect(() =>
      fileOf({
        ...books,
        entries: [
          { journalCode: "VK", id: "1", date: "2026-01-01", lines: [] },
        ],
      }),
    ).toThrow(/outside the period/);
  });

  it("reads the tax authority's test file", async () => {
    const records = await collect(official);

    expect(records[0]).toMatchObject({
      kind: "header",
      header: {
        fiscalYear: 2024,
        rgsVersion: "RGS-1",
        company: { registrationNumber: "123456789" },
      },
    });
    expect(records).toContainEqual({
      kind: "account",
      account: {
        code: "1000",
        name: "KAS",
        type: "asset",
        typeAssumed: true,
        rgsCode: "0001",
      },
    });
    expect(
      records.filter((record) => record.kind === "openingBalance"),
    ).toHaveLength(2);
  });

  it("reads a party of type B as a customer and a supplier", async () => {
    const records = await collect(fileOf());

    expect(
      records.flatMap((record) =>
        record.kind === "party" ? [record.party.kind] : [],
      ),
    ).toEqual(["customer", "supplier", "supplier"]);
  });
});
