import { describe, expect, it } from "vitest";

import { createQuotes, priceLine } from "../../../src/blocks/quotes/index.ts";

const TIERS = [
  { upTo: 10, unitAmount: "1000" },
  { upTo: 100, unitAmount: "800" },
  { upTo: null, unitAmount: "600" },
] as const;

describe("priceLine", () => {
  it("prices a volume tier by the quantity it falls in", () => {
    const pricing = { kind: "tiered", mode: "volume", tiers: TIERS } as const;

    expect(priceLine({ pricing, quantity: 1 })).toBe(1000n);
    expect(priceLine({ pricing, quantity: 10 })).toBe(1000n);
    expect(priceLine({ pricing, quantity: 50 })).toBe(800n);
    expect(priceLine({ pricing, quantity: 1000 })).toBe(600n);
  });

  it("averages graduated tiers like the database", () => {
    const pricing = {
      kind: "tiered",
      mode: "graduated",
      tiers: [
        { upTo: 10, unitAmount: "1000" },
        { upTo: null, unitAmount: "500" },
      ],
    } as const;

    expect(priceLine({ pricing, quantity: 20 })).toBe(750n);
    expect(priceLine({ pricing, quantity: 5 })).toBe(1000n);
  });

  it("adds a markup to the cost and rounds half up", () => {
    expect(
      priceLine({
        pricing: { kind: "cost_plus", cost: "2000", markupBps: 2500 },
        quantity: 3,
      }),
    ).toBe(2500n);
    expect(
      priceLine({
        pricing: { kind: "cost_plus", cost: "101", markupBps: 5000 },
        quantity: 1,
      }),
    ).toBe(152n);
  });

  it("refuses tiers that do not go up and a last tier with an end", () => {
    expect(() =>
      priceLine({
        pricing: {
          kind: "tiered",
          mode: "volume",
          tiers: [
            { upTo: 10, unitAmount: "1" },
            { upTo: 5, unitAmount: "1" },
          ],
        },
        quantity: 20,
      }),
    ).toThrow(/go up/u);
    expect(() =>
      priceLine({
        pricing: {
          kind: "tiered",
          mode: "volume",
          tiers: [{ upTo: 10, unitAmount: "1" }],
        },
        quantity: 11,
      }),
    ).toThrow(/last tier/u);
    expect(() =>
      priceLine({
        pricing: { kind: "cost_plus", cost: "-1", markupBps: 0 },
        quantity: 1,
      }),
    ).toThrow(/minor units/u);
  });
});

describe("quote terms client", () => {
  it("sets terms and reads alternatives through the block calls", async () => {
    const calls: [string, unknown][] = [];

    const quotes = createQuotes({
      transport: {
        call(_schema: string, fn: string, args: unknown) {
          calls.push([fn, args]);

          return Promise.resolve(
            fn === "get_quote_alternatives"
              ? {
                  id: "s1",
                  deal: "d1",
                  acceptedQuote: "q2",
                  quotes: [
                    {
                      quote: "q1",
                      label: "Basic",
                      status: "withdrawn",
                      total: "100",
                    },
                    { quote: "q2", status: "accepted", total: "200" },
                  ],
                }
              : { updated: 2 },
          );
        },
      },
    });

    const set = await quotes.setLineTerms({
      quoteId: "q1",
      terms: [{ position: 1, billingMethod: "subscription", continue: false }],
    });

    expect(set.ok && set.data.updated).toBe(2);

    const read = await quotes.getAlternatives({
      organizationId: "o",
      dealId: "d1",
    });

    expect(read.ok && read.data?.acceptedQuoteId).toBe("q2");
    expect(read.ok && read.data?.quotes[0]?.label).toBe("Basic");
    expect(calls.map(([fn]) => fn)).toEqual([
      "set_quote_line_terms",
      "get_quote_alternatives",
    ]);
  });
});
