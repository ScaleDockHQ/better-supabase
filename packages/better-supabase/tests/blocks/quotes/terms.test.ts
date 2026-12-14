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

function fakeQuotes(results: Record<string, unknown>) {
  const calls: [string, unknown][] = [];

  return {
    calls,
    quotes: createQuotes({
      transport: {
        call(_schema: string, fn: string, args: unknown) {
          calls.push([fn, args]);

          return Promise.resolve(results[fn]);
        },
      },
    }),
  };
}

describe("quote line groups and continuation", () => {
  it("sets groups and reads every line's terms and pricing", async () => {
    const { calls, quotes } = fakeQuotes({
      set_quote_line_groups: [
        { key: "labour", title: "Labour", hideDetail: true },
        { key: "parts", title: "Parts" },
      ],
      get_quote_line_terms: {
        groups: [{ key: "labour", title: "Labour", hideDetail: true }],
        lines: [
          {
            position: 1,
            billingMethod: "fixed",
            continue: true,
            net: "1000",
            group: "labour",
            pricing: { kind: "cost_plus", cost: "800", markupBps: 2500 },
          },
          {
            position: 2,
            billingMethod: "subscription",
            continue: false,
            net: "500",
            pricing: {
              kind: "tiered",
              mode: "graduated",
              tiers: [
                { upTo: 10, unitAmount: "100" },
                { upTo: null, unitAmount: "50" },
              ],
            },
          },
          {
            position: 3,
            billingMethod: "fixed",
            net: "0",
            group: null,
            pricing: { kind: "tiered", tiers: [] },
          },
          { position: 4, billingMethod: "fixed", net: "0", pricing: null },
        ],
      },
    });

    const groups = await quotes
      .setLineGroups({
        quoteId: "q1",
        groups: [
          { key: "labour", title: "Labour", hideDetail: true },
          { key: "parts", title: "Parts", hideDetail: false },
        ],
      })
      .orThrow();

    const terms = await quotes.getLineTerms("q1").orThrow();

    expect(groups).toEqual([
      { key: "labour", title: "Labour", hideDetail: true },
      { key: "parts", title: "Parts", hideDetail: false },
    ]);
    expect(terms.groups).toHaveLength(1);
    expect(terms.lines[0]).toEqual({
      position: 1,
      billingMethod: "fixed",
      continue: true,
      net: "1000",
      group: "labour",
      pricing: { kind: "cost_plus", cost: "800", markupBps: 2500 },
    });
    expect(terms.lines[1]?.continue).toBe(false);
    expect(terms.lines[1]?.pricing).toEqual({
      kind: "tiered",
      mode: "graduated",
      tiers: [
        { upTo: 10, unitAmount: "100" },
        { upTo: null, unitAmount: "50" },
      ],
    });
    expect(terms.lines[2]?.pricing).toEqual({
      kind: "tiered",
      mode: "volume",
      tiers: [],
    });
    expect(terms.lines[2]).not.toHaveProperty("group");
    expect(terms.lines[3]).not.toHaveProperty("pricing");
    expect(calls.map(([fn]) => fn)).toEqual([
      "set_quote_line_groups",
      "get_quote_line_terms",
    ]);
  });

  it("chooses the continuing lines and reads them back", async () => {
    const line = {
      position: 2,
      description: "Monthly support",
      quantity: 1,
      unitAmount: "5000",
      billingMethod: "subscription",
    };

    const { calls, quotes } = fakeQuotes({
      choose_quote_continuation: [line],
      quote_continuing_lines: [line],
    });

    const chosen = await quotes
      .chooseContinuation({ quoteId: "q1", positions: [2] })
      .orThrow();

    const read = await quotes.continuingLines("q1").orThrow();

    expect(chosen).toEqual([line]);
    expect(read).toEqual([line]);
    expect(calls).toEqual([
      ["choose_quote_continuation", { quote: "q1", positions: [2] }],
      ["quote_continuing_lines", { quote: "q1" }],
    ]);
  });

  it("fails on a billing method it does not know", async () => {
    const { quotes } = fakeQuotes({
      quote_continuing_lines: [
        {
          position: 1,
          description: "x",
          quantity: 1,
          unitAmount: "1",
          billingMethod: "barter",
        },
      ],
    });

    const result = await quotes.continuingLines("q1");

    expect(result.ok).toBe(false);
  });
});

describe("quote alternatives", () => {
  it("offers quotes as alternatives and reads a deal without any", async () => {
    const { calls, quotes } = fakeQuotes({
      create_quote_alternatives: {
        id: "s1",
        deal: "d1",
        acceptedQuote: null,
        quotes: [
          { quote: "q1", label: "Basic", status: "sent", total: "100" },
          { quote: "q2", label: null, status: "sent", total: "200" },
        ],
      },
      get_quote_alternatives: null,
    });

    const set = await quotes
      .createAlternatives({
        organizationId: "o",
        dealId: "d1",
        quotes: [{ quoteId: "q1", label: "Basic" }, { quoteId: "q2" }],
      })
      .orThrow();

    const none = await quotes
      .getAlternatives({ organizationId: "o", dealId: "d2" })
      .orThrow();

    expect(set).toEqual({
      id: "s1",
      dealId: "d1",
      quotes: [
        { quoteId: "q1", label: "Basic", status: "sent", total: "100" },
        { quoteId: "q2", status: "sent", total: "200" },
      ],
    });
    expect(none).toBeNull();
    expect(calls).toEqual([
      [
        "create_quote_alternatives",
        {
          tenant: "o",
          deal: "d1",
          quotes: [
            { quote: "q1", label: "Basic" },
            { quote: "q2", label: null },
          ],
        },
      ],
      ["get_quote_alternatives", { tenant: "o", deal: "d2" }],
    ]);
  });
});
