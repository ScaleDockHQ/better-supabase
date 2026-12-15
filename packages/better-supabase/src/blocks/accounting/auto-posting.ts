import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type {
  Accounting,
  AccountingEntryInput,
  AccountingLineInput,
} from "./accounting.ts";

import { dbError } from "../../core/errors.ts";
import { AsyncResult as Async, err, ok } from "../../core/result.ts";
import { optionalText, recordOf, recordsOf, textOf } from "../shared.ts";
import { dateOf } from "./decode.ts";

/**
 * Automatic posting of imported bank transactions by rules, and the report of
 * what was posted and what was skipped. The planner is a pure function: it
 * decides, per transaction, between a ready entry and a skip with a reason
 * code, and `accounting.runAutoPosting` carries the plan out.
 */

/** A transaction an import brought in, such as a bank statement line. */
export interface ImportedTransaction {
  /**
   * Stable across imports: the entry's `sourceId`, so a second run books
   * nothing twice.
   */
  readonly id: string;
  readonly bookedOn: Temporal.PlainDate;
  /** Minor units. Negative means money left the account. */
  readonly amount: bigint;
  readonly currency: string;
  readonly counterpartyName?: string | undefined;
  readonly counterpartyIban?: string | undefined;
  /** The remittance information. */
  readonly description?: string | undefined;
}

/** What a rule needs to be true of a transaction; every set condition must hold. */
export interface AutoPostingMatch {
  /** The description contains any of these, ignoring case. */
  readonly descriptionContains?: readonly string[];
  /** The counterparty's name contains this, ignoring case. */
  readonly counterpartyName?: string;
  /** The counterparty's IBAN, ignoring spaces and case. */
  readonly counterpartyIban?: string;
  readonly direction?: "in" | "out";
  /** The absolute amount is at least this, in minor units. */
  readonly minAmount?: bigint;
  /** The absolute amount is at most this, in minor units. */
  readonly maxAmount?: bigint;
}

export interface AutoPostingRule {
  readonly id: string;
  readonly name: string;
  readonly match: AutoPostingMatch;
  /** The account the other side of the bank line posts to. */
  readonly accountId: string;
  /** Higher wins. Default 0. */
  readonly priority?: number;
  /**
   * The largest absolute amount the rule books on its own. A larger one is
   * skipped as `AMOUNT_ABOVE_RULE_LIMIT` for a person to look at.
   */
  readonly maxAutoAmount?: bigint;
}

/** Why a transaction was not posted. */
export const AUTO_POSTING_SKIP_REASONS = [
  "ALREADY_POSTED",
  "ZERO_AMOUNT",
  "CURRENCY_MISMATCH",
  "PERIOD_LOCKED",
  "PERIOD_CLOSED",
  "NO_RULE_MATCHED",
  "AMBIGUOUS_RULES",
  "RULE_ACCOUNT_MISSING",
  "AMOUNT_ABOVE_RULE_LIMIT",
  "POSTING_FAILED",
] as const;

export type AutoPostingSkipReason = (typeof AUTO_POSTING_SKIP_REASONS)[number];

export interface AutoPostingPlanInput {
  readonly transactions: readonly ImportedTransaction[];
  readonly rules: readonly AutoPostingRule[];
  /** The bank journal the entries go in. */
  readonly journalId: string;
  /** The ledger account of the bank account. */
  readonly bankAccountId: string;
  /** The journal's currency, which transactions must be in. */
  readonly currency: string;
  /** The active accounts of the chart; a rule posting elsewhere is skipped. */
  readonly accountIds: readonly string[];
  /** Transaction ids that already have an entry. */
  readonly alreadyPosted?: readonly string[];
  /** Nothing posts on or before this date. */
  readonly lockDate?: Temporal.PlainDate;
  readonly closedPeriods?: readonly {
    readonly startsOn: Temporal.PlainDate;
    readonly endsOn: Temporal.PlainDate;
  }[];
  /** The entries' `sourceType`. Default `bank_import`. */
  readonly sourceType?: string;
}

export interface PlannedPosting {
  readonly transactionId: string;
  readonly ruleId: string;
  readonly entry: AccountingEntryInput;
}

export interface SkippedTransaction {
  readonly transactionId: string;
  readonly reason: AutoPostingSkipReason;
  /** A sentence for the report, such as the rules that clashed. */
  readonly detail?: string;
}

export interface AutoPostingPlan {
  readonly posted: readonly PlannedPosting[];
  readonly skipped: readonly SkippedTransaction[];
  readonly counts: {
    readonly posted: number;
    readonly skipped: number;
    readonly reasons: Readonly<Partial<Record<AutoPostingSkipReason, number>>>;
  };
}

const lower = (value: string): string => value.trim().toLowerCase();

const iban = (value: string): string =>
  value.replaceAll(/\s/g, "").toUpperCase();

/** ISO dates compare as text. */
const compareDates = (a: Temporal.PlainDate, b: Temporal.PlainDate): number => {
  const [x, y] = [a.toString(), b.toString()];

  return x < y ? -1 : x > y ? 1 : 0;
};

const absolute = (value: bigint): bigint => (value < 0n ? -value : value);

/** Whether a rule's conditions all hold; a rule with none never matches. */
function matches(rule: AutoPostingRule, tx: ImportedTransaction): boolean {
  const { match } = rule;

  const conditions: boolean[] = [];

  if (match.descriptionContains !== undefined) {
    const text = lower(tx.description ?? "");

    conditions.push(
      match.descriptionContains.some(
        (needle) => needle.trim() !== "" && text.includes(lower(needle)),
      ),
    );
  }

  if (match.counterpartyName !== undefined) {
    conditions.push(
      match.counterpartyName.trim() !== "" &&
        lower(tx.counterpartyName ?? "").includes(
          lower(match.counterpartyName),
        ),
    );
  }

  if (match.counterpartyIban !== undefined) {
    conditions.push(
      tx.counterpartyIban !== undefined &&
        iban(tx.counterpartyIban) === iban(match.counterpartyIban),
    );
  }

  if (match.direction !== undefined) {
    conditions.push((tx.amount > 0n ? "in" : "out") === match.direction);
  }

  if (match.minAmount !== undefined) {
    conditions.push(absolute(tx.amount) >= match.minAmount);
  }

  if (match.maxAmount !== undefined) {
    conditions.push(absolute(tx.amount) <= match.maxAmount);
  }

  return conditions.length > 0 && conditions.every(Boolean);
}

function entryOf(
  input: AutoPostingPlanInput,
  tx: ImportedTransaction,
  accountId: string,
): AccountingEntryInput {
  const size = absolute(tx.amount);
  const description = tx.description ? { description: tx.description } : {};
  const memo = tx.description ?? tx.counterpartyName;

  const bank: AccountingLineInput =
    tx.amount > 0n
      ? { accountId: input.bankAccountId, debit: size, ...description }
      : { accountId: input.bankAccountId, credit: size, ...description };

  const contra: AccountingLineInput =
    tx.amount > 0n
      ? { accountId, credit: size, ...description }
      : { accountId, debit: size, ...description };

  return {
    journalId: input.journalId,
    entryDate: tx.bookedOn,
    lines: tx.amount > 0n ? [bank, contra] : [contra, bank],
    reference: tx.id,
    sourceType: input.sourceType ?? "bank_import",
    sourceId: tx.id,
    ...(memo ? { memo } : {}),
  };
}

/**
 * Decides what to do with each imported transaction: a ready entry from the
 * rule that matches it, or a skip with the reason. Money in debits the bank
 * account and credits the rule's account; money out does the opposite. Among
 * the matching rules the highest priority wins, and rules of the same priority
 * that name different accounts are ambiguous and skip the transaction.
 */
export function planAutoPosting(input: AutoPostingPlanInput): AutoPostingPlan {
  const posted: PlannedPosting[] = [];
  const skipped: SkippedTransaction[] = [];
  const seen = new Set(input.alreadyPosted);
  const known = new Set(input.accountIds);

  const skip = (
    tx: ImportedTransaction,
    reason: AutoPostingSkipReason,
    detail?: string,
  ): void => {
    skipped.push({
      transactionId: tx.id,
      reason,
      ...(detail === undefined ? {} : { detail }),
    });
  };

  for (const tx of input.transactions) {
    if (seen.has(tx.id)) {
      skip(tx, "ALREADY_POSTED");
      continue;
    }

    seen.add(tx.id);

    if (tx.amount === 0n) {
      skip(tx, "ZERO_AMOUNT");
      continue;
    }

    if (tx.currency !== input.currency) {
      skip(
        tx,
        "CURRENCY_MISMATCH",
        `the transaction is in ${tx.currency} and the journal in ${input.currency}`,
      );
      continue;
    }

    if (
      input.lockDate !== undefined &&
      compareDates(tx.bookedOn, input.lockDate) <= 0
    ) {
      skip(
        tx,
        "PERIOD_LOCKED",
        `nothing posts on or before ${input.lockDate.toString()}`,
      );
      continue;
    }

    if (
      input.closedPeriods?.some(
        (period) =>
          compareDates(tx.bookedOn, period.startsOn) >= 0 &&
          compareDates(tx.bookedOn, period.endsOn) <= 0,
      )
    ) {
      skip(tx, "PERIOD_CLOSED");
      continue;
    }

    const found = input.rules.filter((rule) => matches(rule, tx));

    if (found.length === 0) {
      skip(tx, "NO_RULE_MATCHED");
      continue;
    }

    const top = Math.max(...found.map((rule) => rule.priority ?? 0));
    const best = found.filter((rule) => (rule.priority ?? 0) === top);
    const accounts = new Set(best.map((rule) => rule.accountId));

    if (accounts.size > 1) {
      skip(
        tx,
        "AMBIGUOUS_RULES",
        `rules ${best.map((rule) => rule.id).join(", ")} match with different accounts`,
      );
      continue;
    }

    const rule = best[0];

    if (rule === undefined) {
      continue;
    }

    if (!known.has(rule.accountId) || rule.accountId === input.bankAccountId) {
      skip(
        tx,
        "RULE_ACCOUNT_MISSING",
        `rule ${rule.id} posts to an account that is not an active account other than the bank account`,
      );
      continue;
    }

    if (
      rule.maxAutoAmount !== undefined &&
      absolute(tx.amount) > rule.maxAutoAmount
    ) {
      skip(
        tx,
        "AMOUNT_ABOVE_RULE_LIMIT",
        `rule ${rule.id} books up to ${rule.maxAutoAmount} on its own`,
      );
      continue;
    }

    posted.push({
      transactionId: tx.id,
      ruleId: rule.id,
      entry: entryOf(input, tx, rule.accountId),
    });
  }

  return { posted, skipped, counts: countsOf(posted.length, skipped) };
}

function countsOf(
  posted: number,
  skipped: readonly { readonly reason: string }[],
): AutoPostingPlan["counts"] {
  const reasons: Partial<Record<AutoPostingSkipReason, number>> = {};

  for (const item of skipped) {
    // SAFETY: the planner only skips with a reason from AUTO_POSTING_SKIP_REASONS.
    const reason = item.reason as AutoPostingSkipReason;

    reasons[reason] = (reasons[reason] ?? 0) + 1;
  }

  return { posted, skipped: skipped.length, reasons };
}

/** One run's report as stored. */
export interface ImportReport {
  readonly id: string;
  readonly reportDate: Temporal.PlainDate;
  /** Where the transactions came from, such as `bank`. */
  readonly source: string;
  readonly posted: readonly {
    readonly transactionId: string;
    readonly entryId?: string;
    readonly ruleId?: string;
  }[];
  readonly skipped: readonly {
    readonly transactionId: string;
    readonly reason: string;
    readonly detail?: string;
  }[];
}

/** The runs of one day added up. */
export interface DailyImportReport {
  readonly reportDate: Temporal.PlainDate;
  readonly runs: number;
  readonly posted: number;
  readonly skipped: number;
  /** Skipped transactions per reason code. */
  readonly reasons: Readonly<Record<string, number>>;
}

/** Adds the runs of each day into one report, the latest day first. */
export function summarizeImportReports(
  reports: readonly Pick<
    ImportReport,
    "id" | "reportDate" | "posted" | "skipped"
  >[],
): readonly DailyImportReport[] {
  const days = new Map<
    string,
    {
      reportDate: Temporal.PlainDate;
      runs: number;
      posted: number;
      skipped: number;
      reasons: Record<string, number>;
    }
  >();

  for (const report of reports) {
    const key = report.reportDate.toString();

    const day = days.get(key) ?? {
      reportDate: report.reportDate,
      runs: 0,
      posted: 0,
      skipped: 0,
      reasons: {},
    };

    day.runs += 1;
    day.posted += report.posted.length;
    day.skipped += report.skipped.length;

    for (const item of report.skipped) {
      day.reasons[item.reason] = (day.reasons[item.reason] ?? 0) + 1;
    }

    days.set(key, day);
  }

  return [...days.values()].toSorted((a, b) =>
    compareDates(b.reportDate, a.reportDate),
  );
}

/** What `runAutoPosting` did with one run of transactions. */
export interface AutoPostingRun {
  /** The saved report; missing when the run saw no transactions. */
  readonly report?: ImportReport;
  readonly posted: ImportReport["posted"];
  readonly skipped: ImportReport["skipped"];
  readonly counts: AutoPostingPlan["counts"];
}

/** Posting imported transactions by rules, and the daily reports of the runs. */
export interface AccountingAutoPosting {
  /**
   * Posts the transactions that a rule matches, skips the rest with a reason
   * code and saves the report of the run. A transaction with an entry already
   * is skipped, so a second run of the same import books nothing twice. An
   * entry that fails to post is skipped as `POSTING_FAILED` and the run goes
   * on. Needs `accounting.post`.
   */
  runAutoPosting(input: {
    organizationId: string;
    transactions: readonly ImportedTransaction[];
    rules: readonly AutoPostingRule[];
    /** The bank journal the entries go in. */
    journalId: string;
    /** The ledger account of the bank account. */
    bankAccountId: string;
    /** Where the transactions came from. Default `bank`. */
    source?: string;
    /** The date of the report. Default today. */
    reportDate?: Temporal.PlainDate;
  }): AsyncResult<AutoPostingRun>;
  /** The reports of the runs between two dates, the latest first. */
  importReports(input: {
    organizationId: string;
    since?: Temporal.PlainDate;
    until?: Temporal.PlainDate;
  }): AsyncResult<readonly ImportReport[]>;
  /** The runs of each day added up, with the skipped counts per reason. */
  dailyImportReports(input: {
    organizationId: string;
    since?: Temporal.PlainDate;
    until?: Temporal.PlainDate;
  }): AsyncResult<readonly DailyImportReport[]>;
}

function reportOf(value: unknown, fn: string): ImportReport {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    reportDate: dateOf(row["reportDate"]),
    source: textOf(row["source"]),
    posted: recordsOf(row["posted"], fn).map((item) => {
      const entryId = optionalText(item["entryId"]);
      const ruleId = optionalText(item["ruleId"]);

      return {
        transactionId: textOf(item["transactionId"]),
        ...(entryId ? { entryId } : {}),
        ...(ruleId ? { ruleId } : {}),
      };
    }),
    skipped: recordsOf(row["skipped"], fn).map((item) => {
      const detail = optionalText(item["detail"]);

      return {
        transactionId: textOf(item["transactionId"]),
        reason: textOf(item["reason"]),
        ...(detail ? { detail } : {}),
      };
    }),
  };
}

const NOT_SET_UP = dbError("not_found", "accounting isn't set up", {
  hint: "ACCOUNTING_NOT_SET_UP",
});

export function accountingAutoPosting(
  call: BlockCall,
  books: () => Pick<
    Accounting,
    | "accountPage"
    | "journals"
    | "periods"
    | "postEntry"
    | "saveEntry"
    | "settings"
  >,
  today: () => Temporal.PlainDate,
): AccountingAutoPosting {
  const reports = (input: {
    organizationId: string;
    since?: Temporal.PlainDate | undefined;
    until?: Temporal.PlainDate | undefined;
  }): AsyncResult<readonly ImportReport[]> =>
    call(
      "list_accounting_import_reports",
      {
        tenant: input.organizationId,
        since: input.since?.toString() ?? null,
        until: input.until?.toString() ?? null,
      },
      (value) =>
        recordsOf(value, "list_accounting_import_reports").map((item) =>
          reportOf(item, "list_accounting_import_reports"),
        ),
    );

  return {
    importReports: reports,
    dailyImportReports: (input) =>
      reports(input).map((rows) => summarizeImportReports(rows)),
    runAutoPosting: (input) =>
      Async.from(async () => {
        const { organizationId } = input;
        const accounting = books();
        const settings = await accounting.settings(organizationId);

        if (!settings.ok) {
          return settings;
        }

        if (settings.data === undefined) {
          return err(NOT_SET_UP);
        }

        const journals = await accounting.journals(organizationId);

        if (!journals.ok) {
          return journals;
        }

        const periods = await accounting.periods({ organizationId });

        if (!periods.ok) {
          return periods;
        }

        const accountIds: string[] = [];
        let after: string | undefined;

        do {
          const page = await accounting.accountPage({
            organizationId,
            filters: { active: ["true"] },
            ...(after === undefined ? {} : { after }),
          });

          if (!page.ok) {
            return page;
          }

          accountIds.push(...page.data.items.map((item) => item.id));
          after = page.data.hasMore
            ? (page.data.nextCursor ?? undefined)
            : undefined;
        } while (after !== undefined);

        const sourceType = "bank_import";

        const existing = await call(
          "accounting_imported_sources",
          {
            tenant: organizationId,
            source_type: sourceType,
            source_ids: input.transactions.map((item) => item.id),
          },
          (value) => (Array.isArray(value) ? value : []).map(String),
        );

        if (!existing.ok) {
          return existing;
        }

        const journal = journals.data.find(
          (item) => item.id === input.journalId,
        );

        const plan = planAutoPosting({
          transactions: input.transactions,
          rules: input.rules,
          journalId: input.journalId,
          bankAccountId: input.bankAccountId,
          currency: journal?.currency ?? settings.data.functionalCurrency,
          accountIds,
          alreadyPosted: existing.data,
          sourceType,
          ...(settings.data.lockDate
            ? { lockDate: settings.data.lockDate }
            : {}),
          closedPeriods: periods.data.filter((item) => item.status !== "open"),
        });

        const posted: ImportReport["posted"][number][] = [];
        const skipped: ImportReport["skipped"][number][] = [...plan.skipped];

        for (const item of plan.posted) {
          const saved = await accounting.saveEntry(item.entry);

          const done = saved.ok
            ? await accounting.postEntry(saved.data.id)
            : saved;

          if (done.ok) {
            posted.push({
              transactionId: item.transactionId,
              entryId: done.data.id,
              ruleId: item.ruleId,
            });
          } else {
            skipped.push({
              transactionId: item.transactionId,
              reason: "POSTING_FAILED",
              detail: done.error.message,
            });
          }
        }

        const counts = countsOf(posted.length, skipped);

        if (posted.length + skipped.length === 0) {
          return ok({ posted, skipped, counts });
        }

        const saved = await call(
          "save_accounting_import_report",
          {
            tenant: organizationId,
            report_date: (input.reportDate ?? today()).toString(),
            source: input.source ?? "bank",
            posted,
            skipped,
          },
          (value) => reportOf(value, "save_accounting_import_report"),
        );

        return saved.ok
          ? ok({ report: saved.data, posted, skipped, counts })
          : saved;
      }),
  };
}
