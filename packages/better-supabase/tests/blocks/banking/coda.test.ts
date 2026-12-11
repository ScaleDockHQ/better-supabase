import { describe, expect, it } from "vitest";

import {
  isOgm,
  ogmReference,
  parseBankStatementFile,
  parseCoda,
  sniffBankFileFormat,
} from "../../../src/blocks/banking/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { codaFile, record } from "./coda-fixture.ts";

const OGM = ogmReference("2026000042");

const FILE = codaFile([
  {
    paper: 275,
    iban: "BE68539007547034",
    openingCents: 100_000,
    openedOn: "011026",
    closingCents: 117_145,
    closedOn: "021026",
    movements: [
      {
        sequence: 1,
        cents: 24_200,
        valueDate: "011026",
        entryDate: "011026",
        structured: { type: "101", message: OGM.replaceAll(/\D/g, "") },
        counterparty: { account: "BE02001234567890", name: "Acme B.V." },
      },
      {
        sequence: 2,
        cents: -7055,
        valueDate: "021026",
        entryDate: "021026",
        free: "Invoice 2026-118 October",
      },
    ],
  },
]);

describe("ogm references", () => {
  it("builds and checks the Belgian structured communication", () => {
    expect(ogmReference("0000000001")).toBe("+++000/0000/00101+++");
    expect(OGM).toMatch(/^\+\+\+\d{3}\/\d{4}\/\d{5}\+\+\+$/);
    expect(isOgm(OGM)).toBe(true);
    expect(isOgm("202600004299")).toBe(false);
    expect(() => ogmReference("123")).toThrow(RangeError);
  });
});

describe("parseCoda", () => {
  it("reads the account, balances and movements", () => {
    const [statement, ...rest] = parseCoda(FILE);

    expect(rest).toHaveLength(0);
    expect(statement?.format).toBe("coda");
    expect(statement?.account).toEqual({
      iban: "BE68539007547034",
      currency: "EUR",
    });
    expect(statement?.openingBalance).toEqual(money(100_000, "EUR"));
    expect(statement?.closingBalance).toEqual(money(117_145, "EUR"));
    expect(statement?.fromOn).toBe("2026-10-01");
    expect(statement?.untilOn).toBe("2026-10-02");
    expect(statement?.transactions).toHaveLength(2);
  });

  it("extracts the OGM into the structured reference and the counterparty", () => {
    const [credit, debit] = parseCoda(FILE)[0]?.transactions ?? [];

    expect(credit?.amount).toEqual(money(24_200, "EUR"));
    expect(credit?.structuredReference).toBe(OGM);
    expect(credit?.counterpartyIban).toBe("BE02001234567890");
    expect(credit?.counterpartyName).toBe("Acme B.V.");
    expect(credit?.bookedOn).toBe("2026-10-01");
    expect(debit?.amount).toEqual(money(-7055, "EUR"));
    expect(debit?.remittance).toBe("Invoice 2026-118 October");
    expect(debit?.structuredReference).toBeUndefined();
  });

  it("names a movement the same way each time it is delivered", () => {
    const first = parseCoda(FILE)[0]?.transactions.map((tx) => tx.externalId);
    const again = parseCoda(FILE)[0]?.transactions.map((tx) => tx.externalId);

    expect(first).toEqual(again);
    expect(new Set(first).size).toBe(2);
  });

  it("derives the IBAN of a Belgian account number", () => {
    const text = codaFile([
      {
        paper: 1,
        iban: "",
        bban: "539007547034",
        openingCents: 0,
        openedOn: "011026",
        closingCents: 0,
        closedOn: "011026",
        movements: [],
      },
    ]);

    expect(parseCoda(text)[0]?.account.iban).toBe("BE68539007547034");
  });

  it("rejects text that is not a CODA file", () => {
    expect(() => parseCoda("hello")).toThrow(TypeError);
    expect(() => parseCoda("0000\n")).toThrow(/No CODA statement/);
  });
});

describe("parseBankStatementFile", () => {
  it("reads the format off the content", async () => {
    expect(sniffBankFileFormat(FILE)).toBe("coda");
    expect(sniffBankFileFormat("<?xml version='1.0'?><Document/>")).toBe(
      "camt053",
    );
    expect(sniffBankFileFormat(":20:REF\n:25:NL91ABNA0417164300")).toBe(
      "mt940",
    );
    expect((await parseBankStatementFile({ content: FILE }))[0]?.format).toBe(
      "coda",
    );
    expect(() => sniffBankFileFormat("nope")).toThrow(TypeError);
  });
});

const HEADER = record([
  [1, "00000"],
  [6, "051026"],
]);

const AMOUNT = (cents: number) => String(cents * 10).padStart(15, "0");

const coda = (...lines: string[]) =>
  [HEADER, ...lines, record([[1, "9"]])].join("\n");

describe("parseCoda edge records", () => {
  it("falls back to the value date and the closing date, and reads other references", () => {
    const [statement] = parseCoda(
      coda(
        record([
          [1, "10"],
          [3, "001"],
          [6, "ABC123"],
          [43, "0"],
          [44, AMOUNT(500)],
          [59, "000000"],
        ]),
        record([
          [1, "21"],
          [3, "0001"],
          [7, "0000"],
          [32, "0"],
          [33, AMOUNT(100)],
          [48, "000000"],
          [62, "1"],
          [63, "102"],
          [66, "123456789012"],
        ]),
        record([
          [1, "22"],
          [11, "Extra info"],
        ]),
        record([
          [1, "23"],
          [11, "539007547034"],
          [83, "More text"],
        ]),
        record([
          [1, "21"],
          [3, "0002"],
          [7, "0000"],
          [32, "1"],
          [33, AMOUNT(40)],
          [48, "021026"],
          [62, "0"],
          [63, "Invoice 12"],
        ]),
        record([
          [1, "23"],
          [11, "NOT-AN-IBAN"],
          [48, "Bob"],
          [83, "tail"],
        ]),
        record([
          [1, "21"],
          [3, "0003"],
          [7, "0000"],
          [32, "0"],
          [33, AMOUNT(1)],
          [48, "031026"],
          [62, "1"],
          [63, "101"],
          [66, "12345"],
        ]),
        record([
          [1, "8"],
          [42, "0"],
          [43, AMOUNT(561)],
          [58, "311026"],
        ]),
      ),
    );

    expect(statement?.account).toEqual({
      identification: "ABC123",
      currency: "EUR",
    });
    expect(statement?.reference).toBe("001@2026-10-31");
    expect(statement).not.toHaveProperty("fromOn");
    expect(statement?.untilOn).toBe("2026-10-31");
    expect(statement?.closingBalance).toEqual(money(561n, "EUR"));

    const [first, second, third] = statement?.transactions ?? [];

    expect(first).toMatchObject({
      bookedOn: "2026-10-31",
      structuredReference: "123456789012",
      remittance: "Extra info",
    });
    expect(first?.counterpartyIban).toMatch(/^BE\d{14}$/);
    expect(first).not.toHaveProperty("counterpartyName");
    expect(first).not.toHaveProperty("valueOn");
    expect(second).toMatchObject({
      bookedOn: "2026-10-02",
      valueOn: "2026-10-02",
      amount: money(-40n, "EUR"),
      counterpartyName: "Bob",
      remittance: "Invoice 12 tail",
    });
    expect(second).not.toHaveProperty("counterpartyIban");
    expect(third).not.toHaveProperty("structuredReference");
    expect(third).not.toHaveProperty("remittance");
  });

  it("reads other account structures and a statement without a new balance", () => {
    const statements = parseCoda(
      coda(
        record([
          [1, "8"],
          [43, AMOUNT(1)],
        ]),
        record([
          [1, "12"],
          [3, "002"],
          [6, "1234567890123456"],
          [40, "USD"],
          [43, "1"],
          [44, AMOUNT(250)],
          [59, "011026"],
        ]),
        record([
          [1, "22"],
          [11, "orphan"],
        ]),
        record([
          [1, "23"],
          [11, "BE68539007547034"],
        ]),
        record([
          [1, "21"],
          [3, "0001"],
          [7, "0000"],
          [32, "0"],
          [33, AMOUNT(5)],
          [48, "000000"],
          [62, "0"],
          [116, "011026"],
        ]),
        record([
          [1, "13"],
          [3, "003"],
          [6, "GB82WEST12345698765432 EXTRA"],
          [40, "GBP"],
          [43, "0"],
          [44, AMOUNT(0)],
        ]),
        record([
          [1, "13"],
          [3, "004"],
          [6, "FOREIGN-ACCOUNT"],
          [43, "0"],
          [44, AMOUNT(0)],
        ]),
      ),
    );

    expect(statements.map((each) => each.account)).toEqual([
      { identification: "1234567890123456", currency: "USD" },
      { iban: "GB82WEST12345698765432", currency: "GBP" },
      { identification: "FOREIGN-ACCOUNT", currency: "EUR" },
    ]);
    expect(statements[0]).toMatchObject({
      reference: "002@2026-10-01",
      fromOn: "2026-10-01",
      openingBalance: money(-250n, "USD"),
    });
    expect(statements[0]).not.toHaveProperty("closingBalance");
    expect(statements[0]?.transactions[0]).toMatchObject({
      bookedOn: "2026-10-01",
    });
    expect(statements[0]?.transactions[0]).not.toHaveProperty("remittance");
    expect(statements[2]?.reference).toBe("004@undated");
  });

  it("rejects movements without a statement, a date or a readable amount", () => {
    const opening = record([
      [1, "12"],
      [3, "001"],
      [6, "BE68539007547034"],
      [43, "0"],
      [44, AMOUNT(1)],
    ]);

    const undated = record([
      [1, "21"],
      [3, "0001"],
      [32, "0"],
      [33, AMOUNT(1)],
    ]);

    expect(() => parseCoda(coda(undated))).toThrow(/before its old balance/);
    expect(() => parseCoda(coda(opening, undated))).toThrow(/no entry date/);
    expect(() =>
      parseCoda(
        coda(
          record([
            [1, "12"],
            [3, "001"],
            [44, "12AB"],
          ]),
        ),
      ),
    ).toThrow(/Not a CODA amount/);
    expect(() => parseCoda(coda())).toThrow(/No CODA statement/);
  });
});
