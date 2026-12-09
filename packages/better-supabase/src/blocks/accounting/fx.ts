import type { BlockCall } from "../../core/block-helpers.ts";
import type { Err } from "../../core/result.ts";
import type { AccountingFxRateInput } from "./accounting.ts";
import type { FxRateProvider, FxRateSnapshot } from "./fx-rates.ts";

import { bigintOf } from "../../core/block-helpers.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { optionalText, recordOf, recordsOf, textOf } from "../shared.ts";
import { dateOf, maybe, optional, settingsOf } from "./decode.ts";
import { fxRateProviderOf, fxRateRows } from "./fx-rates.ts";

/** The rate feed `refreshFxRates` reads. */
export interface AccountingFxFeed {
  readonly provider: FxRateProvider;
  /** Only these currencies are stored. Default: everything the feed has. */
  readonly currencies?: readonly string[];
}

/** One account and currency a revaluation adjusted. */
export interface FxRevaluationAdjustment {
  readonly accountId: string;
  readonly currency: string;
  /** The closing rate, one unit of `currency` in the functional currency. */
  readonly rate: string;
  /** Minor units of the functional currency; positive is a debit. */
  readonly adjustment: bigint;
}

/** What `revalue` posted. */
export interface FxRevaluation {
  readonly organizationId: string;
  readonly asOf: Temporal.PlainDate;
  /** The date the reversal posts, or would post when nothing was adjusted. */
  readonly reverseOn: Temporal.PlainDate;
  /** Missing when no foreign balance needed adjusting. */
  readonly entryId?: string;
  readonly reversalId?: string;
  /** `false` when the date was revalued before: the first entry is returned. */
  readonly created: boolean;
  readonly adjustments: readonly FxRevaluationAdjustment[];
}

/** What one `refreshFxRates` run stored. */
export interface FxRatesRefresh {
  /** The provider's name. */
  readonly provider: string;
  /** Organizations the rates were stored for. */
  readonly organizations: number;
  /** Rates that were new; a rate already stored for its date stays. */
  readonly stored: number;
}

export interface AccountingFx {
  /**
   * Stores rates in one call: one unit of `base` costs `rate` units of `quote`
   * on `onDate`. A rate already stored for the pair and date stays, so a rate
   * set by hand wins over a feed. Returns how many were new. Needs
   * `accounting.manage`.
   */
  setFxRates(input: {
    organizationId: string;
    rates: readonly AccountingFxRateInput[];
  }): AsyncResult<number>;
  /**
   * Fetches rates from `options.fxRates.provider` and stores them in each
   * organization's functional currency: for one organization (`organizationId`,
   * needs `accounting.manage`) or, without it, for every organization with
   * accounting set up (service role). Run it from the `fx-rates` block timer.
   * `history` reads every date the provider keeps, to backfill.
   */
  refreshFxRates(input?: {
    organizationId?: string | undefined;
    currencies?: readonly string[] | undefined;
    history?: boolean | undefined;
  }): AsyncResult<FxRatesRefresh>;
  /**
   * Revalues the open balances of receivable, payable, bank and other
   * reconcilable accounts held in a foreign currency at the rate on `asOf`:
   * posts the adjustment to the exchange gain and loss accounts in a general
   * journal entry dated `asOf`, and its reversal on `reverseOn` (default the
   * first day after the period that holds `asOf`). Revaluing a date again
   * returns the first entry. Needs `accounting.post`.
   */
  revalue(input: {
    organizationId: string;
    asOf: Temporal.PlainDate;
    reverseOn?: Temporal.PlainDate | undefined;
  }): AsyncResult<FxRevaluation>;
}

const feedError = (message: string): Err =>
  err({ kind: "unexpected", message, status: 502, hint: "ACCOUNTING_FX_FEED" });

function revaluationOf(value: unknown): FxRevaluation {
  const row = recordOf(value, "revalue_accounting_currencies");

  return {
    organizationId: textOf(row["organizationId"]),
    asOf: dateOf(row["asOf"]),
    reverseOn: dateOf(row["reverseOn"]),
    ...optional("entryId", optionalText(row["entryId"])),
    ...optional("reversalId", optionalText(row["reversalId"])),
    created: row["created"] === true,
    adjustments: recordsOf(
      row["adjustments"] ?? [],
      "revalue_accounting_currencies",
    ).map((item) => ({
      accountId: textOf(item["accountId"]),
      currency: textOf(item["currency"]),
      rate: textOf(item["rate"]),
      adjustment: bigintOf(item["adjustment"], "adjustment"),
    })),
  };
}

/** The rate feed and revaluation calls over the accounting client's `call`. */
export function accountingFx(
  call: BlockCall,
  feed: AccountingFxFeed | undefined,
): AccountingFx {
  const store = (
    organizationId: string,
    rates: readonly AccountingFxRateInput[],
  ): AsyncResult<number> =>
    call(
      "set_accounting_fx_rates",
      {
        tenant: organizationId,
        rates: rates.map((rate) => ({
          base: rate.base,
          quote: rate.quote,
          onDate: rate.onDate.toString(),
          rate: rate.rate,
        })),
      },
      (value) => (typeof value === "number" ? value : Number(value)),
    );

  return {
    setFxRates: ({ organizationId, rates }) => store(organizationId, rates),
    revalue: ({ organizationId, asOf, reverseOn }) =>
      call(
        "revalue_accounting_currencies",
        {
          tenant: organizationId,
          as_of: asOf.toString(),
          reverse_on: reverseOn?.toString() ?? null,
        },
        revaluationOf,
      ),
    refreshFxRates: (input = {}) =>
      AsyncResult.from(async () => {
        if (feed === undefined) {
          return err({
            kind: "unexpected",
            message:
              "accounting.refreshFxRates needs a rate feed: pass `fxRates` to createAccounting",
            status: 500,
            hint: "ACCOUNTING_FX_FEED_MISSING",
          });
        }

        const provider = fxRateProviderOf(feed.provider);
        const currencies = input.currencies ?? feed.currencies;

        const targets =
          input.organizationId === undefined
            ? await call("list_accounting_fx_targets", {}, (value) =>
                recordsOf(value, "list_accounting_fx_targets").map((item) => ({
                  organizationId: textOf(item["organizationId"]),
                  functionalCurrency: textOf(item["functionalCurrency"]),
                })),
              )
            : await call(
                "get_accounting_settings",
                { tenant: input.organizationId },
                maybe("get_accounting_settings", settingsOf),
              ).then((found) =>
                found.ok
                  ? ok(
                      found.data === undefined
                        ? []
                        : [
                            {
                              organizationId: found.data.organizationId,
                              functionalCurrency: found.data.functionalCurrency,
                            },
                          ],
                    )
                  : found,
              );

        if (!targets.ok) {
          return targets;
        }

        if (targets.data.length === 0) {
          return ok({ provider: provider.name, organizations: 0, stored: 0 });
        }

        // Every currency is fetched: a cross rate needs the functional
        // currency's rate, and `fxRateRows` narrows what is stored.
        const fetched = await provider.fetchRates({
          ...(input.history === true ? { history: true } : {}),
        });

        if (!fetched.ok) {
          return fetched;
        }

        const snapshots: readonly FxRateSnapshot[] = fetched.data;
        let stored = 0;
        let organizations = 0;
        const failures: string[] = [];

        for (const target of targets.data) {
          const rates = fxRateRows(
            snapshots,
            target.functionalCurrency,
            currencies,
          );

          if (rates.length === 0) {
            continue;
          }

          const saved = await store(target.organizationId, rates);

          if (!saved.ok) {
            failures.push(`${target.organizationId}: ${saved.error.message}`);

            continue;
          }

          organizations += 1;
          stored += saved.data;
        }

        // Rates already stored stay, so a retry of the run is safe.
        return failures.length > 0
          ? feedError(
              `the rates couldn't be stored for ${failures.length} organization(s): ${failures.join("; ")}`,
            )
          : ok({ provider: provider.name, organizations, stored });
      }),
  };
}
