import type { Err } from "../../core/result.ts";
import type { AccountingFxRateInput } from "./accounting.ts";

import { ISO_4217_MINOR_UNITS } from "../../commerce/iso4217.ts";
import { portOf } from "../../core/block-helpers.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";

/**
 * The rates one provider published for one date: one unit of `base` costs
 * `rates[code]` units of that currency, as a decimal string the provider
 * published (never a float).
 */
export interface FxRateSnapshot {
  readonly base: string;
  readonly onDate: Temporal.PlainDate;
  readonly rates: Readonly<Record<string, string>>;
}

/** What `FxRateProvider.fetchRates` takes. */
export interface FxRateRequest {
  /** Only these currencies (ISO 4217). Default: everything the provider has. */
  readonly currencies?: readonly string[];
  /**
   * Every date the provider keeps, not only the latest. For a backfill after an
   * outage or when an organization starts.
   */
  readonly history?: boolean;
  readonly signal?: AbortSignal;
}

/**
 * Fetches exchange rates from a feed. Versioned: a breaking change ships a new
 * `apiVersion`. `ecbRateProvider` is the one better-supabase bundles; another
 * feed (a bank, a paid API) implements the same method.
 */
export interface FxRateProvider {
  readonly apiVersion: 1;
  /** The feed's name, such as `ecb`. */
  readonly name: string;
  /** One snapshot per date, newest first. */
  fetchRates(request?: FxRateRequest): AsyncResult<readonly FxRateSnapshot[]>;
}

/** Checks the provider's `apiVersion` before fetching from it. */
export function fxRateProviderOf(provider: FxRateProvider): FxRateProvider {
  portOf(
    `exchange rate provider "${provider.name}"`,
    "rate provider",
    provider,
  );

  return provider;
}

const feedError = (message: string, status = 502): Err =>
  err({ kind: "unexpected", message, status, hint: "ACCOUNTING_FX_FEED" });

const ECB_DAILY_URL =
  "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml";

const ECB_HISTORY_URL =
  "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-hist-90d.xml";

const CUBE = /<Cube\b([^>]*?)\/?>/gu;
const ATTRIBUTE = /([A-Za-z:]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/gu;
const DECIMAL = /^\d+(?:\.\d+)?$/u;

function attributes(text: string): Readonly<Record<string, string>> {
  const found: Record<string, string> = {};

  for (const match of text.matchAll(ATTRIBUTE)) {
    const [, name, double, single] = match;

    if (name !== undefined) {
      found[name] = double ?? single ?? "";
    }
  }

  return found;
}

/**
 * Reads the ECB euro foreign exchange reference rates XML (the daily file or
 * the 90 day history): one `Cube time` per date with a `Cube currency, rate`
 * per currency, quoted as units of that currency per euro. The two files quote
 * attributes differently, so both quote styles parse. Throws a `RangeError` on
 * a rate that isn't a positive decimal or a date that isn't ISO 8601. Newest
 * date first.
 */
export function parseEcbRates(xml: string): readonly FxRateSnapshot[] {
  const snapshots: {
    onDate: Temporal.PlainDate;
    rates: Record<string, string>;
  }[] = [];

  for (const match of xml.matchAll(CUBE)) {
    const found = attributes(match[1] ?? "");

    if (found["time"] !== undefined) {
      snapshots.push({
        onDate: temporal().PlainDate.from(found["time"]),
        rates: {},
      });

      continue;
    }

    const code = found["currency"];
    const rate = found["rate"];
    const current = snapshots.at(-1);

    if (code === undefined || rate === undefined || current === undefined) {
      continue;
    }

    if (!DECIMAL.test(rate) || !/[1-9]/u.test(rate)) {
      throw new RangeError(`the ECB rate for ${code} is "${rate}"`);
    }

    current.rates[code] = rate;
  }

  return snapshots
    .map((snapshot) => ({ base: "EUR", ...snapshot }))
    .toSorted((first, second) =>
      temporal().PlainDate.compare(second.onDate, first.onDate),
    );
}

/** Options of `ecbRateProvider`. */
export interface EcbRateProviderOptions {
  /** Default: the global `fetch`. */
  readonly fetch?: typeof fetch;
  /** The daily file. Default: the ECB's `eurofxref-daily.xml`. */
  readonly dailyUrl?: string;
  /** The 90 day history file. Default: the ECB's `eurofxref-hist-90d.xml`. */
  readonly historyUrl?: string;
}

/**
 * The European Central Bank's euro foreign exchange reference rates: about 30
 * currencies against the euro, published on TARGET working days around 16:00
 * CET. They are reference rates for information, not rates to trade at.
 * `history: true` reads the last 90 days.
 */
export function ecbRateProvider(
  options: EcbRateProviderOptions = {},
): FxRateProvider {
  return fxRateProviderOf({
    apiVersion: 1,
    name: "ecb",
    fetchRates: (request = {}) =>
      AsyncResult.from(async () => {
        const url =
          request.history === true
            ? (options.historyUrl ?? ECB_HISTORY_URL)
            : (options.dailyUrl ?? ECB_DAILY_URL);

        let body: string;

        try {
          const response = await (options.fetch ?? fetch)(url, {
            ...(request.signal === undefined ? {} : { signal: request.signal }),
          });

          if (!response.ok) {
            return feedError(`the ECB answered ${response.status}`);
          }

          body = await response.text();
        } catch (error) {
          return feedError(
            `the ECB feed couldn't be read: ${error instanceof Error ? error.message : String(error)}`,
          );
        }

        let snapshots: readonly FxRateSnapshot[];

        try {
          snapshots = parseEcbRates(body);
        } catch (error) {
          return feedError(
            error instanceof Error ? error.message : String(error),
          );
        }

        if (snapshots.length === 0) {
          return feedError("the ECB feed holds no rates");
        }

        const wanted =
          request.currencies === undefined
            ? undefined
            : new Set(request.currencies.map((code) => code.toUpperCase()));

        return ok(
          snapshots.map((snapshot) => ({
            ...snapshot,
            rates:
              wanted === undefined
                ? snapshot.rates
                : Object.fromEntries(
                    Object.entries(snapshot.rates).filter(([code]) =>
                      wanted.has(code),
                    ),
                  ),
          })),
        );
      }),
  });
}

const SCALE = 12;
const TEN = 10n;

/** A decimal as an integer count of 10^-`SCALE` units. */
function scaled(text: string): bigint {
  const [whole = "0", fraction = ""] = text.split(".");

  return BigInt(whole + fraction.padEnd(SCALE, "0").slice(0, SCALE));
}

/** `numerator / denominator` of two scaled decimals, rounded half up, as text. */
function quotient(numerator: bigint, denominator: bigint): string {
  const raw =
    (numerator * TEN ** BigInt(SCALE) * 2n + denominator) / (denominator * 2n);

  const digits = raw.toString().padStart(SCALE + 1, "0");
  const whole = digits.slice(0, digits.length - SCALE);
  const fraction = digits.slice(digits.length - SCALE).replace(/0+$/u, "");

  return fraction === "" ? whole : `${whole}.${fraction}`;
}

/**
 * The rows `setFxRates` stores for the snapshots, in the organization's
 * functional currency. When the feed's base is the functional currency the
 * feed's own pairs are kept, one unit of base in each currency. Otherwise each
 * currency (and the base) is converted to the functional currency through the
 * base, in decimal arithmetic rounded half up at 12 places, as one unit of the
 * currency in the functional currency. Currencies ISO 4217 doesn't list and the
 * functional currency itself are left out; `currencies` narrows the rest.
 */
export function fxRateRows(
  snapshots: readonly FxRateSnapshot[],
  functionalCurrency: string,
  currencies?: readonly string[],
): readonly AccountingFxRateInput[] {
  const functional = functionalCurrency.toUpperCase();

  const wanted =
    currencies === undefined
      ? undefined
      : new Set(currencies.map((code) => code.toUpperCase()));

  const rows: AccountingFxRateInput[] = [];

  for (const snapshot of snapshots) {
    const inFunctional =
      snapshot.base === functional
        ? undefined
        : snapshot.rates[functional] === undefined
          ? null
          : scaled(snapshot.rates[functional]);

    // The functional currency isn't in this snapshot: no way to convert it.
    if (inFunctional === null) {
      continue;
    }

    const quotes: [string, string][] = Object.entries(snapshot.rates);

    if (inFunctional !== undefined) {
      quotes.push([snapshot.base, "1"]);
    }

    for (const [code, rate] of quotes) {
      if (
        code === functional ||
        ISO_4217_MINOR_UNITS[code] === undefined ||
        (wanted !== undefined && !wanted.has(code)) ||
        !DECIMAL.test(rate) ||
        scaled(rate) === 0n
      ) {
        continue;
      }

      rows.push(
        inFunctional === undefined
          ? { base: snapshot.base, quote: code, onDate: snapshot.onDate, rate }
          : {
              base: code,
              quote: functional,
              onDate: snapshot.onDate,
              rate: quotient(inFunctional, scaled(rate)),
            },
      );
    }
  }

  return rows;
}
