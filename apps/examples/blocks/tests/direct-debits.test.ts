import "temporal-polyfill/global";
import { money } from "better-supabase/commerce";
import { describe, expect, it } from "vitest";

import { monthlyDirectDebits } from "../src/direct-debits.ts";

describe("monthlyDirectDebits", () => {
  it("collects the first debit as FRST and counts the mandate on", () => {
    const batch = monthlyDirectDebits(
      [
        {
          invoiceNumber: "INV-1001",
          balance: money(5050n, "EUR"),
          mandate: {
            reference: "MNDT-0001",
            signedOn: "2026-01-15",
            debtorName: "Bakker",
            debtorIban: "NL02ABNA0123456789",
            collections: 0,
          },
        },
      ],
      "2026-11-03",
    );

    expect(batch.xml).toContain("<SeqTp>FRST</SeqTp>");
    expect(batch.mandates[0]?.collections).toBe(1);
  });
});
