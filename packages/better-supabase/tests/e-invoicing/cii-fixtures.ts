import type { Money } from "../../src/commerce/money.ts";
import type { UblSource } from "../../src/e-invoicing/index.ts";

import { money } from "../../src/commerce/money.ts";

const eur = (amount: number): Money => money(BigInt(amount), "EUR");

const line = (
  description: string,
  quantity: number,
  unitAmount: number,
  taxRateBps: number,
): UblSource["lines"][number] => ({
  description,
  quantity,
  unitAmount: eur(unitAmount),
  discountBps: 0,
  taxRateBps,
});

/** 2 x 100.00 at 21% and 1 x 50.00 at 9%: 250.00, VAT 46.50, 296.50. */
export const invoice = (over: Partial<UblSource> = {}): UblSource => ({
  kind: "invoice",
  identifier: "INV-0001",
  issuedOn: Temporal.PlainDate.from("2026-10-01"),
  dueOn: Temporal.PlainDate.from("2026-10-31"),
  currency: "EUR",
  termsDays: 30,
  pricesIncludeTax: false,
  note: "Thanks <3",
  lines: [line("Consulting", 2, 10_000, 2100), line("Book", 1, 5000, 900)],
  totals: {
    listTotal: eur(25_000),
    discountTotal: eur(0),
    subtotal: eur(25_000),
    taxTotal: eur(4650),
    total: eur(29_650),
  },
  ...over,
});
