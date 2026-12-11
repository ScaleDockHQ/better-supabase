import { describe, expect, it } from "vitest";

import { parseCoda } from "../../src/blocks/banking/coda.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import { codaFile } from "../blocks/banking/coda-fixture.ts";

const FILE = codaFile([
  {
    paper: 12,
    iban: "BE68539007547034",
    openingCents: 50_000,
    openedOn: "011026",
    closingCents: 52_500,
    closedOn: "011026",
    movements: [
      {
        sequence: 1,
        cents: 2500,
        valueDate: "011026",
        entryDate: "011026",
        free: "Invoice 42",
      },
    ],
  },
]);

describe("CODA bank statements", () => {
  it(`writes version ${SPEC_PINS.coda} in the header record the parser reads`, () => {
    const [header] = FILE.split("\r\n");

    expect(header).toHaveLength(128);
    expect(header?.charAt(127)).toBe(SPEC_PINS.coda);
  });

  it(`reads the version ${SPEC_PINS.coda} record layout`, () => {
    const [statement] = parseCoda(FILE);

    expect(statement?.format).toBe("coda");
    expect(statement?.account.iban).toBe("BE68539007547034");
    expect(statement?.openingBalance?.amount).toBe(50_000n);
    expect(statement?.closingBalance?.amount).toBe(52_500n);
    expect(statement?.transactions).toHaveLength(1);
    expect(statement?.transactions[0]?.amount.amount).toBe(2500n);
  });
});
