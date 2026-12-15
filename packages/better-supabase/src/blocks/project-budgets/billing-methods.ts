import { temporal } from "../../core/temporal-required.ts";

/** How a project is billed, linked to its budget (ADR 0037 money: minor units). */
export type BillingMethodKind =
  | "fixed_price"
  | "time_and_materials"
  | "hours_card"
  | "subscription"
  | "per_phase";

/** How often a subscription bills. */
export type SubscriptionInterval = "monthly" | "quarterly" | "yearly";

/** A time entry waiting to be billed or debited. */
export interface BillableEntry {
  readonly id: string;
  readonly seconds: number;
}

/** A project phase as the planner sees it. */
export interface BillablePhase {
  readonly id: string;
  readonly label: string;
  /** The fee for the phase, in minor units. */
  readonly amount: bigint;
  /** The phase is finished and can be billed. */
  readonly complete: boolean;
  /** Already invoiced. */
  readonly billed?: boolean | undefined;
}

/** A line the plan would put on an invoice. */
export interface PlannedBillingLine {
  readonly description: string;
  /** Minor units. */
  readonly amount: bigint;
  /** Set on lines that bill a phase. */
  readonly phaseId?: string;
  /** Set on lines that bill entries; the entries they cover. */
  readonly entryIds?: readonly string[];
  /** Set on subscription lines: the first day of the period. */
  readonly periodStart?: string;
}

/** What `planBilling` returns. Nothing is written. */
export interface BillingPlan {
  readonly method: BillingMethodKind;
  readonly lines: readonly PlannedBillingLine[];
  /** The sum of `lines`. */
  readonly total: bigint;
  /** Entries to debit from the hours card, in order. */
  readonly debitEntryIds: readonly string[];
  /** Entries the card could not cover. They are not debited. */
  readonly overageEntryIds: readonly string[];
  /** The card's seconds left after the debits. */
  readonly balanceSeconds?: number;
  /** Plain-language notes a person should read before invoicing. */
  readonly warnings: readonly string[];
}

/** The input of `planBilling`, one shape per method. */
export type BillingInput =
  | {
      readonly method: "fixed_price";
      /** The agreed price. */
      readonly amount: bigint;
      /** Already invoiced against it. */
      readonly billed?: bigint | undefined;
      /** Percent complete in basis points; without it the rest is billed. */
      readonly completeBps?: number | undefined;
    }
  | {
      readonly method: "time_and_materials";
      /** The lines `unbilled` would return, one per rate. */
      readonly lines: readonly {
        readonly description: string;
        readonly amount: bigint;
        readonly entryIds?: readonly string[] | undefined;
      }[];
    }
  | {
      readonly method: "hours_card";
      readonly entries: readonly BillableEntry[];
      readonly balanceSeconds: number;
      /** Bill the entries the card cannot cover on top. Default: warn only. */
      readonly overage?:
        | { readonly ratePerHour: bigint; readonly description?: string }
        | undefined;
    }
  | {
      readonly method: "subscription";
      /** The fee per period. */
      readonly fee: bigint;
      readonly interval: SubscriptionInterval;
      /** The first day of the first period. */
      readonly startsOn: Temporal.PlainDate | string;
      /** The first day of the last period already billed. */
      readonly lastBilledPeriod?: Temporal.PlainDate | string | undefined;
      /** Bill periods that started on or before this day. */
      readonly asOf: Temporal.PlainDate | string;
      /** The last day the subscription runs. */
      readonly endsOn?: Temporal.PlainDate | string | undefined;
    }
  | { readonly method: "per_phase"; readonly phases: readonly BillablePhase[] };

const sum = (lines: readonly PlannedBillingLine[]): bigint =>
  lines.reduce((total, line) => total + line.amount, 0n);

const MONTHS: Readonly<Record<SubscriptionInterval, number>> = {
  monthly: 1,
  quarterly: 3,
  yearly: 12,
};

function plain(value: Temporal.PlainDate | string): Temporal.PlainDate {
  return typeof value === "string" ? temporal().PlainDate.from(value) : value;
}

function fixedPrice(
  input: Extract<BillingInput, { method: "fixed_price" }>,
): BillingPlan {
  const billed = input.billed ?? 0n;
  const warnings: string[] = [];

  const share =
    input.completeBps === undefined
      ? input.amount
      : (input.amount *
          BigInt(Math.min(Math.max(input.completeBps, 0), 10_000))) /
        10_000n;

  const due = share - billed;

  if (billed > input.amount) {
    warnings.push("More than the fixed price was invoiced.");
  }

  const lines: PlannedBillingLine[] =
    due > 0n
      ? [
          {
            description:
              input.completeBps === undefined
                ? "Fixed price"
                : `Fixed price, ${input.completeBps / 100}% complete`,
            amount: due,
          },
        ]
      : [];

  return plan("fixed_price", lines, warnings);
}

function plan(
  method: BillingMethodKind,
  lines: readonly PlannedBillingLine[],
  warnings: readonly string[],
  extra: Partial<
    Pick<BillingPlan, "debitEntryIds" | "overageEntryIds" | "balanceSeconds">
  > = {},
): BillingPlan {
  return {
    method,
    lines,
    total: sum(lines),
    debitEntryIds: extra.debitEntryIds ?? [],
    overageEntryIds: extra.overageEntryIds ?? [],
    ...(extra.balanceSeconds === undefined
      ? {}
      : { balanceSeconds: extra.balanceSeconds }),
    warnings,
  };
}

function hoursCard(
  input: Extract<BillingInput, { method: "hours_card" }>,
): BillingPlan {
  let balance = Math.max(input.balanceSeconds, 0);
  const debit: string[] = [];
  const over: BillableEntry[] = [];

  // An entry is debited whole or not at all, so the balance is never negative.
  for (const entry of input.entries) {
    if (over.length === 0 && entry.seconds <= balance) {
      debit.push(entry.id);
      balance -= entry.seconds;
    } else {
      over.push(entry);
    }
  }

  const warnings: string[] = [];
  const lines: PlannedBillingLine[] = [];

  if (over.length > 0) {
    const seconds = over.reduce((total, entry) => total + entry.seconds, 0);

    if (input.overage === undefined) {
      warnings.push(
        `The hours card is short by ${Math.round(seconds / 36) / 100} hours; the entries stay unbilled.`,
      );
    } else {
      lines.push({
        description: input.overage.description ?? "Hours beyond the hours card",
        amount: (BigInt(seconds) * input.overage.ratePerHour + 1800n) / 3600n,
        entryIds: over.map((entry) => entry.id),
      });
    }
  }

  if (balance === 0 && debit.length > 0) {
    warnings.push("The hours card is used up.");
  }

  return plan("hours_card", lines, warnings, {
    debitEntryIds: debit,
    overageEntryIds: over.map((entry) => entry.id),
    balanceSeconds: balance,
  });
}

function subscription(
  input: Extract<BillingInput, { method: "subscription" }>,
): BillingPlan {
  const step = MONTHS[input.interval];
  const asOf = plain(input.asOf);
  const ends = input.endsOn === undefined ? undefined : plain(input.endsOn);

  const last =
    input.lastBilledPeriod === undefined
      ? undefined
      : plain(input.lastBilledPeriod);

  const start = plain(input.startsOn);
  const lines: PlannedBillingLine[] = [];

  // Periods count from the start so a 31st never drifts to the 28th.
  for (let index = 0; index < 1200; index += 1) {
    const period = start.add({ months: index * step });

    if (temporal().PlainDate.compare(period, asOf) > 0) {
      break;
    }

    if (ends !== undefined && temporal().PlainDate.compare(period, ends) > 0) {
      break;
    }

    if (last === undefined || temporal().PlainDate.compare(period, last) > 0) {
      lines.push({
        description: `Subscription from ${period.toString()}`,
        amount: input.fee,
        periodStart: period.toString(),
      });
    }
  }

  return plan("subscription", lines, []);
}

function perPhase(
  input: Extract<BillingInput, { method: "per_phase" }>,
): BillingPlan {
  const lines: PlannedBillingLine[] = [];
  const warnings: string[] = [];

  for (const phase of input.phases) {
    if (phase.billed === true) {
      continue;
    }

    if (phase.complete) {
      lines.push({
        description: phase.label,
        amount: phase.amount,
        phaseId: phase.id,
      });
    }
  }

  const waiting = input.phases.filter(
    (phase) => !phase.complete && phase.billed !== true,
  );

  if (waiting.length > 0) {
    warnings.push(`${waiting.length} phase(s) are not complete yet.`);
  }

  return plan("per_phase", lines, warnings);
}

/**
 * What to invoice next under a project's billing method. It reads nothing and
 * writes nothing: the caller passes what is unbilled and creates the invoice
 * and the hours card debits from the plan.
 */
export function planBilling(input: BillingInput): BillingPlan {
  switch (input.method) {
    case "fixed_price": {
      return fixedPrice(input);
    }

    case "time_and_materials": {
      return plan(
        "time_and_materials",
        input.lines.map((line) => ({
          description: line.description,
          amount: line.amount,
          ...(line.entryIds === undefined ? {} : { entryIds: line.entryIds }),
        })),
        [],
      );
    }

    case "hours_card": {
      return hoursCard(input);
    }

    case "subscription": {
      return subscription(input);
    }

    case "per_phase": {
      return perPhase(input);
    }

    default: {
      const never: never = input;

      return never;
    }
  }
}
