import { describe, expect, it } from "vitest";

import {
  buildCollectionDossier,
  collectionDossierJson,
} from "../../../src/blocks/invoices/collection-dossier.ts";
import { money } from "../../../src/commerce/money.ts";

const base = {
  agencyPartyId: "agency-1",
  debtor: { id: "c1", name: "Acme" },
  handedOverOn: "2026-06-01",
};

const invoice = (id: string, dueOn: string) => ({
  id,
  dueOn,
  total: money(10_000n, "EUR"),
  balance: money(6000n, "EUR"),
  reminders: [
    { level: 2, sentOn: "2026-05-01", fee: 500n },
    { level: 1, sentOn: "2026-04-10" },
  ],
  proofs: [
    {
      kind: "email_log" as const,
      reference: "m1",
      at: "2026-04-10T08:00:00Z",
      reminderLevel: 1,
    },
  ],
});

describe("buildCollectionDossier", () => {
  it("sorts, totals and lists reminders without proof", () => {
    const dossier = buildCollectionDossier({
      ...base,
      invoices: [invoice("b", "2026-04-01"), invoice("a", "2026-03-01")],
    });

    expect(dossier.invoices.map((entry) => entry.id)).toEqual(["a", "b"]);
    expect(dossier.invoices[0]?.reminders.map((r) => r.level)).toEqual([1, 2]);
    expect(dossier.principal).toEqual([money(12_000n, "EUR")]);
    expect(dossier.reminderFees.get("EUR")).toBe(1000n);
    expect(dossier.gaps).toEqual([
      { invoiceId: "a", level: 2 },
      { invoiceId: "b", level: 2 },
    ]);
    expect(dossier.stopReminders).toEqual({
      invoiceIds: ["a", "b"],
      agencyPartyId: "agency-1",
    });
  });

  it("writes JSON with strings for bigints and dates", () => {
    const json = collectionDossierJson(
      buildCollectionDossier({
        ...base,
        invoices: [invoice("a", "2026-03-01")],
      }),
    );

    expect(() => JSON.stringify(json)).not.toThrow();
    expect(json["handedOverOn"]).toBe("2026-06-01");
  });

  it("refuses empty, duplicate and impossible invoices", () => {
    expect(() => buildCollectionDossier({ ...base, invoices: [] })).toThrow(
      RangeError,
    );
    expect(() =>
      buildCollectionDossier({
        ...base,
        invoices: [invoice("a", "2026-03-01"), invoice("a", "2026-03-02")],
      }),
    ).toThrow(/twice/);
    expect(() =>
      buildCollectionDossier({
        ...base,
        invoices: [
          { ...invoice("a", "2026-03-01"), balance: money(20_000n, "EUR") },
        ],
      }),
    ).toThrow(RangeError);
  });
});
