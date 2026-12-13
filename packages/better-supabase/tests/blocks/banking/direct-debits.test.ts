import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  directDebitBatch,
  mandateSequence,
  revokeMandate,
} from "../../../src/blocks/banking/direct-debits.ts";
import { money } from "../../../src/commerce/money.ts";

const mandate = {
  reference: "MNDT-0001",
  signedOn: "2026-01-15",
  debtorName: "Bakker",
  debtorIban: "NL02ABNA0123456789",
  collections: 0,
};

const file = {
  messageId: "DD-2026-11-02",
  createdAt: Temporal.Instant.from("2026-10-20T09:30:00Z"),
  collectionOn: "2026-11-03",
  creditorName: "Acme B.V.",
  creditorIban: "NL91ABNA0417164300",
  creditorId: "NL98ZZZ123456780000",
};

describe("mandateSequence", () => {
  it("picks FRST, RCUR, FNAL and OOFF", () => {
    expect(mandateSequence(mandate)).toBe("FRST");
    expect(mandateSequence({ ...mandate, collections: 3 })).toBe("RCUR");
    expect(
      mandateSequence({ ...mandate, collections: 3 }, { last: true }),
    ).toBe("FNAL");
    expect(mandateSequence({ ...mandate, oneOff: true })).toBe("OOFF");
  });

  it("refuses a revoked or completed mandate", () => {
    expect(() =>
      mandateSequence(revokeMandate(mandate, "2026-10-01"), {
        on: "2026-11-03",
      }),
    ).toThrow(/revoked/);
    expect(
      mandateSequence(revokeMandate(mandate, "2026-12-01"), {
        on: "2026-11-03",
      }),
    ).toBe("FRST");
    expect(() => mandateSequence({ ...mandate, final: true })).toThrow(
      /completed/,
    );
    expect(() =>
      mandateSequence({ ...mandate, oneOff: true, collections: 1 }),
    ).toThrow(/completed/);
  });
});

describe("directDebitBatch", () => {
  it("writes pain.008 with each mandate's sequence and moves the mandates on", () => {
    const batch = directDebitBatch({
      file,
      collections: [
        {
          mandate,
          endToEndId: "INV-1",
          amount: money(5050n, "EUR"),
          remittance: "Invoice 1",
        },
        {
          mandate: { ...mandate, reference: "MNDT-0002", collections: 4 },
          endToEndId: "INV-2",
          amount: money(2000n, "EUR"),
          last: true,
        },
      ],
    });

    expect(batch.debits.map((debit) => debit.sequence)).toEqual([
      "FRST",
      "FNAL",
    ]);
    expect(batch.xml).toContain("<SeqTp>FRST</SeqTp>");
    expect(batch.xml).toContain("<SeqTp>FNAL</SeqTp>");
    expect(batch.xml).toContain("<MndtId>MNDT-0001</MndtId>");
    expect(batch.mandates).toEqual([
      { ...mandate, collections: 1, lastCollectedOn: "2026-11-03" },
      {
        ...mandate,
        reference: "MNDT-0002",
        collections: 5,
        final: true,
        lastCollectedOn: "2026-11-03",
      },
    ]);
  });

  it("refuses a mandate twice in one batch and a revoked mandate", () => {
    const collection = {
      mandate,
      endToEndId: "INV-1",
      amount: money(5050n, "EUR"),
    };

    expect(() =>
      directDebitBatch({
        file,
        collections: [collection, { ...collection, endToEndId: "INV-2" }],
      }),
    ).toThrow(RangeError);
    expect(() =>
      directDebitBatch({
        file,
        collections: [
          { ...collection, mandate: revokeMandate(mandate, "2026-11-01") },
        ],
      }),
    ).toThrow(/revoked/);
  });
});
