import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import {
  createAccounting,
  ecbRateProvider,
  fxRateProviderOf,
  fxRateRows,
  parseEcbRates,
} from "../../../src/blocks/accounting/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const fixture = (name: string): string =>
  readFileSync(new URL(`../../fixtures/ecb/${name}`, import.meta.url), "utf-8");

// Recorded from the ECB on 2026-12-09; no test reaches the live endpoint.
const DAILY = fixture("eurofxref-daily.xml");
const HISTORY = fixture("eurofxref-hist-90d-trimmed.xml");

const answer =
  (body: string, status = 200): typeof fetch =>
  () =>
    Promise.resolve(new Response(body, { status }));

describe("the ECB rate provider", () => {
  it("reads the daily file, keeping each rate as published", () => {
    const [today, ...rest] = parseEcbRates(DAILY);

    expect(rest).toEqual([]);
    expect(today?.base).toBe("EUR");
    expect(today?.onDate.toString()).toBe("2026-12-09");
    expect(today?.rates["USD"]).toBe("1.0880");
    expect(today?.rates["GBP"]).toBe("0.83390");
    expect(Object.keys(today?.rates ?? {})).toHaveLength(29);
  });

  it("reads the history file, which quotes attributes differently, newest date first", () => {
    const snapshots = parseEcbRates(HISTORY);

    expect(snapshots.map((snapshot) => snapshot.onDate.toString())).toEqual([
      "2026-12-09",
      "2026-12-08",
      "2026-12-07",
    ]);

    expect(snapshots.map((snapshot) => snapshot.rates["USD"])).toEqual([
      "1.088",
      "1.0846",
      "1.0865",
    ]);
  });

  it("fetches the daily file, narrowed to the currencies asked for", async () => {
    const urls: string[] = [];

    const provider = ecbRateProvider({
      fetch: ((url: string) => {
        urls.push(url);

        return Promise.resolve(new Response(DAILY));
      }) as typeof fetch,
    });

    const result = await provider.fetchRates({ currencies: ["usd", "GBP"] });

    expect(result.ok && result.data[0]?.rates).toEqual({
      USD: "1.0880",
      GBP: "0.83390",
    });

    expect(urls).toEqual([
      "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml",
    ]);

    await provider.fetchRates({ history: true });

    expect(urls[1]).toBe(
      "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-hist-90d.xml",
    );
  });

  it("fails with a feed error, not a throw, on an HTTP error, a broken body or an empty feed", async () => {
    for (const fetcher of [
      answer("down", 503),
      answer(
        "<Cube time='2026-12-09'><Cube currency='USD' rate='abc'/></Cube>",
      ),
      answer("<html></html>"),
      (() => Promise.reject(new Error("offline"))) as typeof fetch,
    ]) {
      const result = await ecbRateProvider({ fetch: fetcher }).fetchRates();

      expect(result.ok).toBe(false);
      expect(!result.ok && result.error.hint).toBe("ACCOUNTING_FX_FEED");
    }
  });

  it("refuses a provider that targets another API version", () => {
    expect(() =>
      fxRateProviderOf({
        apiVersion: 2,
        name: "later",
        fetchRates: () => {
          throw new Error("unused");
        },
      } as never),
    ).toThrow(/rate provider API 2/u);
  });
});

describe("rates in the functional currency", () => {
  const snapshots = parseEcbRates(DAILY);

  it("keeps the feed's pairs when the books are in euro", () => {
    const rows = fxRateRows(snapshots, "EUR", ["USD"]);

    expect(rows).toEqual([
      {
        base: "EUR",
        quote: "USD",
        onDate: snapshots[0]?.onDate,
        rate: "1.0880",
      },
    ]);
  });

  it("converts through the euro in decimal arithmetic when the books are in another currency", () => {
    const rows = fxRateRows(snapshots, "USD", ["GBP", "EUR"]);

    expect(
      rows.map(({ base, quote, rate }) => ({ base, quote, rate })),
    ).toEqual([
      { base: "GBP", quote: "USD", rate: "1.304712795299" },
      { base: "EUR", quote: "USD", rate: "1.088" },
    ]);
  });

  it("skips the functional currency and a currency the feed doesn't carry", () => {
    expect(
      fxRateRows(snapshots, "EUR").some((row) => row.quote === "EUR"),
    ).toBe(false);

    expect(fxRateRows(snapshots, "XXX")).toEqual([]);
  });
});

describe("refreshFxRates", () => {
  const provider = ecbRateProvider({ fetch: answer(DAILY) });

  it("stores the rates for every organization with accounting set up", async () => {
    const t = fieldsTransport({
      list_accounting_fx_targets: () => [
        { organizationId: "org-eur", functionalCurrency: "EUR" },
        { organizationId: "org-usd", functionalCurrency: "USD" },
      ],
      set_accounting_fx_rates: () => 2,
    });

    const books = createAccounting({
      transport: t,
      fxRates: { provider, currencies: ["GBP"] },
    });

    const result = await books.refreshFxRates().orThrow();

    expect(result).toEqual({ provider: "ecb", organizations: 2, stored: 4 });

    const stored = t.calls
      .filter(([fn]) => fn === "set_accounting_fx_rates")
      .map(([, args]) => args);

    expect(stored).toEqual([
      {
        tenant: "org-eur",
        rates: [
          { base: "EUR", quote: "GBP", onDate: "2026-12-09", rate: "0.83390" },
        ],
      },
      {
        tenant: "org-usd",
        rates: [
          {
            base: "GBP",
            quote: "USD",
            onDate: "2026-12-09",
            rate: "1.304712795299",
          },
        ],
      },
    ]);
  });

  it("reads one organization's settings instead of the service-only target list", async () => {
    const t = fieldsTransport({
      get_accounting_settings: () => ({
        organizationId: "org-1",
        functionalCurrency: "EUR",
        fiscalYearStartMonth: 1,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      }),
      set_accounting_fx_rates: () => 1,
    });

    const books = createAccounting({
      transport: t,
      fxRates: { provider, currencies: ["USD"] },
    });

    await expect(
      books.refreshFxRates({ organizationId: "org-1" }).orThrow(),
    ).resolves.toEqual({ provider: "ecb", organizations: 1, stored: 1 });

    expect(t.calls.map(([fn]) => fn)).toEqual([
      "get_accounting_settings",
      "set_accounting_fx_rates",
    ]);
  });

  it("fails when no feed is configured, and when the feed is down", async () => {
    const none = await createAccounting({
      transport: fieldsTransport({}),
    }).refreshFxRates();

    expect(!none.ok && none.error.hint).toBe("ACCOUNTING_FX_FEED_MISSING");

    const down = await createAccounting({
      transport: fieldsTransport({
        list_accounting_fx_targets: () => [
          { organizationId: "org-1", functionalCurrency: "EUR" },
        ],
      }),
      fxRates: { provider: ecbRateProvider({ fetch: answer("", 500) }) },
    }).refreshFxRates();

    expect(!down.ok && down.error.hint).toBe("ACCOUNTING_FX_FEED");
  });
});

describe("refreshFxRates edge cases", () => {
  const provider = ecbRateProvider({ fetch: answer(DAILY) });
  const fxRates = { provider, currencies: ["GBP"] };

  const refresh = (
    results: Parameters<typeof fieldsTransport>[0],
    input: Parameters<ReturnType<typeof createAccounting>["refreshFxRates"]>[0],
    feed: Parameters<typeof createAccounting>[0]["fxRates"] = fxRates,
  ) => {
    const t = fieldsTransport(results);

    return {
      t,
      run: () =>
        createAccounting({ transport: t, fxRates: feed }).refreshFxRates(input),
    };
  };

  it("fetches history only when asked and reports nothing stored for an organization without accounting", async () => {
    const urls: string[] = [];

    const { run } = refresh(
      { get_accounting_settings: () => null },
      { organizationId: "org-1", history: true },
      {
        provider: ecbRateProvider({
          fetch: ((url: string) => {
            urls.push(url);

            return Promise.resolve(new Response(HISTORY));
          }) as typeof fetch,
        }),
      },
    );

    expect(await run().orThrow()).toEqual({
      provider: "ecb",
      organizations: 0,
      stored: 0,
    });
    // No target means no fetch at all.
    expect(urls).toEqual([]);

    const { run: again } = refresh(
      {
        get_accounting_settings: () => ({
          organizationId: "org-1",
          functionalCurrency: "EUR",
          fiscalYearStartMonth: 1,
          createdAt: "2026-01-01T00:00:00Z",
          updatedAt: "2026-01-01T00:00:00Z",
        }),
        set_accounting_fx_rates: () => "3",
      },
      { organizationId: "org-1", history: true, currencies: ["USD"] },
      {
        provider: ecbRateProvider({
          fetch: ((url: string) => {
            urls.push(url);

            return Promise.resolve(new Response(HISTORY));
          }) as typeof fetch,
        }),
      },
    );

    // The numeric string from the database becomes a number.
    expect(await again().orThrow()).toEqual({
      provider: "ecb",
      organizations: 1,
      stored: 3,
    });
    expect(urls[0]).toContain("hist-90d");
  });

  it("passes on a failed settings or target read", async () => {
    const read = (fn: string, input: { organizationId?: string }) =>
      refresh(
        {
          [fn]: () => {
            throw new Error("denied");
          },
        },
        input,
      ).run();

    for (const [fn, input] of [
      ["get_accounting_settings", { organizationId: "org-1" }],
      ["list_accounting_fx_targets", {}],
    ] as const) {
      const result = await read(fn, input);

      expect(result.ok).toBe(false);
      expect(!result.ok && result.error.message).toContain("denied");
    }
  });

  it("skips an organization the feed has no rates for and reports the ones that failed to store", async () => {
    let stores = 0;

    const { t, run } = refresh(
      {
        list_accounting_fx_targets: () => [
          { organizationId: "org-none", functionalCurrency: "XXX" },
          { organizationId: "org-bad", functionalCurrency: "EUR" },
          { organizationId: "org-ok", functionalCurrency: "EUR" },
        ],
        set_accounting_fx_rates: (args) => {
          stores += 1;

          if (args["tenant"] === "org-bad") {
            throw new Error("rls");
          }

          return 1;
        },
      },
      {},
    );

    const result = await run();

    expect(stores).toBe(2);
    expect(t.calls.map(([, args]) => args["tenant"])).toEqual([
      undefined,
      "org-bad",
      "org-ok",
    ]);
    expect(!result.ok && result.error).toMatchObject({
      status: 502,
      hint: "ACCOUNTING_FX_FEED",
    });
    expect(!result.ok && result.error.message).toContain(
      "couldn't be stored for 1 organization(s): org-bad: ",
    );
  });
});

describe("setFxRates and revalue", () => {
  it("stores the rates as text and returns how many were new", async () => {
    const t = fieldsTransport({ set_accounting_fx_rates: () => 1 });

    const count = await createAccounting({ transport: t })
      .setFxRates({
        organizationId: "org-1",
        rates: [
          {
            base: "EUR",
            quote: "USD",
            onDate: Temporal.PlainDate.from("2026-12-09"),
            rate: "1.0880",
          },
        ],
      })
      .orThrow();

    expect(count).toBe(1);
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      rates: [
        { base: "EUR", quote: "USD", onDate: "2026-12-09", rate: "1.0880" },
      ],
    });
  });

  it("sends a reversal date, and reads a revaluation with nothing adjusted", async () => {
    const t = fieldsTransport({
      revalue_accounting_currencies: () => ({
        organizationId: "org-1",
        asOf: "2026-03-31",
        reverseOn: "2026-05-01",
      }),
    });

    const result = await createAccounting({ transport: t })
      .revalue({
        organizationId: "org-1",
        asOf: Temporal.PlainDate.from("2026-03-31"),
        reverseOn: Temporal.PlainDate.from("2026-05-01"),
      })
      .orThrow();

    expect(t.calls[0]?.[1]["reverse_on"]).toBe("2026-05-01");
    expect(result).toEqual({
      organizationId: "org-1",
      asOf: Temporal.PlainDate.from("2026-03-31"),
      reverseOn: Temporal.PlainDate.from("2026-05-01"),
      created: false,
      adjustments: [],
    });
  });
});

describe("revalue", () => {
  it("reads the entry, its reversal and the adjustments", async () => {
    const t = fieldsTransport({
      revalue_accounting_currencies: () => ({
        organizationId: "org-1",
        asOf: "2026-03-31",
        reverseOn: "2026-04-01",
        entryId: "e1",
        reversalId: "e2",
        created: true,
        adjustments: [
          { accountId: "a1", currency: "USD", rate: "0.97", adjustment: "500" },
        ],
      }),
    });

    const result = await createAccounting({ transport: t })
      .revalue({
        organizationId: "org-1",
        asOf: Temporal.PlainDate.from("2026-03-31"),
      })
      .orThrow();

    expect(result.reverseOn.toString()).toBe("2026-04-01");
    expect(result.adjustments).toEqual([
      { accountId: "a1", currency: "USD", rate: "0.97", adjustment: 500n },
    ]);
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      as_of: "2026-03-31",
      reverse_on: null,
    });
  });
});
