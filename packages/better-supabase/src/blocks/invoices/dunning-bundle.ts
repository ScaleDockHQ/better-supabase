import type { Money } from "../../commerce/money.ts";
import type {
  DunningChannel,
  DunningDecision,
  DunningPauseReason,
  DunningState,
  DunningStep,
  DunningTone,
  DunningTrack,
} from "./dunning-track.ts";

import { addMoney } from "../../commerce/money.ts";
import { temporal } from "../../core/temporal-required.ts";
import { nextDunningStep } from "./dunning-track.ts";

/** One overdue invoice as `planDunningBundles` reads it. */
export interface DunningBundleInvoice extends Omit<
  DunningState,
  "customerExcluded"
> {
  readonly id: string;
  /**
   * The customer the invoice belongs to; an invoice without one is its own
   * bundle.
   */
  readonly customerId?: string | undefined;
  /** What is open on the invoice. Needed to total a bundle. */
  readonly balance: Money;
}

/** What is true of a customer, for every invoice it owes. */
export interface DunningBundleCustomer {
  /** No reminders to this customer at all. */
  readonly excluded?: boolean | undefined;
  /** A pause on the whole customer; an invoice's own pause wins when it has one. */
  readonly pause?: DunningState["pause"];
  /** The day any reminder last went to this customer. */
  readonly lastReminderOn?: Temporal.PlainDate | string | undefined;
  readonly locale?: string | undefined;
}

/** One invoice inside a bundle, at the step it reached on its own. */
export interface DunningBundleLine {
  readonly invoiceId: string;
  readonly level: number;
  readonly step: DunningStep;
  readonly balance: Money;
  /** The WIK charge for this invoice, when its own step charges costs. */
  readonly collectionCosts?: {
    readonly amount: Money;
    readonly description: string;
  };
}

/** One reminder to one customer, covering several overdue invoices. */
export interface DunningBundle {
  readonly customerId?: string;
  /** The step whose channel, tone, term and wording the reminder takes. */
  readonly step: DunningStep;
  readonly channel: DunningChannel;
  readonly tone: DunningTone;
  readonly locale?: string;
  readonly payBy: Temporal.PlainDate;
  readonly lines: readonly DunningBundleLine[];
  /** What is open, per currency. */
  readonly totals: readonly Money[];
  /** The reminder fee: the lead step's fee once, not once per invoice. */
  readonly fee: bigint;
}

/** An invoice that gets no reminder today, and why. */
export interface DunningBundleWait {
  readonly invoiceId: string;
  readonly reason: "excluded" | "done" | "not_due" | "min_interval" | "paused";
  readonly until?: Temporal.PlainDate;
  readonly pauseReason?: DunningPauseReason;
}

export interface DunningBundlePlan {
  readonly bundles: readonly DunningBundle[];
  readonly waiting: readonly DunningBundleWait[];
}

export interface DunningBundleOptions {
  /** Customer facts by customer id. */
  readonly customers?: Readonly<Record<string, DunningBundleCustomer>>;
  /** Send one reminder per invoice instead. Default `true` bundles. */
  readonly bundle?: boolean;
}

type SendDecision = Extract<DunningDecision, { action: "send" }>;

const later = (
  a: Temporal.PlainDate | string | undefined,
  b: Temporal.PlainDate | string | undefined,
): Temporal.PlainDate | string | undefined => {
  if (a === undefined || b === undefined) {
    return a ?? b;
  }

  const { PlainDate } = temporal();

  return PlainDate.compare(PlainDate.from(a), PlainDate.from(b)) >= 0 ? a : b;
};

/**
 * The decision that leads a bundle: a notice step first, then the highest
 * level.
 */
const leads = (a: SendDecision, b: SendDecision): SendDecision => {
  if (a.step.notice !== b.step.notice) {
    return a.step.notice ? a : b;
  }

  return b.level > a.level ? b : a;
};

const totalsOf = (lines: readonly DunningBundleLine[]): Money[] => {
  const byCurrency = new Map<string, Money>();

  for (const line of lines) {
    const seen = byCurrency.get(line.balance.currency);

    byCurrency.set(
      line.balance.currency,
      seen ? addMoney(seen, line.balance) : line.balance,
    );
  }

  return [...byCurrency.values()];
};

/**
 * Plans today's reminders for many invoices and folds those of one customer
 * into one reminder. Each invoice is decided on its own with `nextDunningStep`,
 * so its pause, the minimum interval and the 14-day letter all hold. A
 * customer's `excluded` flag, `pause` and `lastReminderOn` apply to each of its
 * invoices. The invoices that send go to one bundle per customer, which takes
 * the channel, tone, term and wording of the leading step: a notice step first,
 * else the highest level. The reminder fee counts once per bundle.
 */
export function planDunningBundles(
  track: DunningTrack,
  invoices: readonly DunningBundleInvoice[],
  asOf: Temporal.PlainDate | string,
  options: DunningBundleOptions = {},
): DunningBundlePlan {
  const waiting: DunningBundleWait[] = [];
  const groups = new Map<string, { id?: string; sends: SendDecisionLine[] }>();

  interface SendDecisionLine {
    readonly decision: SendDecision;
    readonly invoice: DunningBundleInvoice;
  }

  for (const invoice of invoices) {
    const customer =
      invoice.customerId === undefined
        ? undefined
        : options.customers?.[invoice.customerId];

    const { id, customerId, balance: _balance, ...rest } = invoice;

    const decision = nextDunningStep(
      track,
      {
        ...rest,
        balance: invoice.balance,
        customerExcluded: customer?.excluded ?? false,
        pause: invoice.pause ?? customer?.pause,
        lastReminderOn: later(invoice.lastReminderOn, customer?.lastReminderOn),
        locale: invoice.locale ?? customer?.locale,
      },
      asOf,
    );

    if (decision.action === "wait") {
      const until: Temporal.PlainDate | undefined =
        "until" in decision ? decision.until : undefined;

      const pauseReason: DunningPauseReason | undefined =
        "pauseReason" in decision ? decision.pauseReason : undefined;

      waiting.push({
        invoiceId: id,
        reason: decision.reason,
        ...(until ? { until } : {}),
        ...(pauseReason ? { pauseReason } : {}),
      });
      continue;
    }

    const groupKey =
      options.bundle === false || customerId === undefined
        ? `invoice:${id}`
        : `customer:${customerId}`;

    const group = groups.get(groupKey) ?? {
      ...(customerId === undefined ? {} : { id: customerId }),
      sends: [],
    };

    group.sends.push({ decision, invoice });
    groups.set(groupKey, group);
  }

  const bundles = [...groups.values()].map((group): DunningBundle => {
    const [first, ...others] = group.sends;
    let lead = first?.decision;

    for (const other of others) {
      lead = lead ? leads(lead, other.decision) : other.decision;
    }

    if (!lead) {
      throw new RangeError("A bundle has at least one invoice");
    }

    const lines = group.sends.map(
      ({ decision, invoice }): DunningBundleLine => ({
        invoiceId: invoice.id,
        level: decision.level,
        step: decision.step,
        balance: invoice.balance,
        ...(decision.collectionCosts
          ? { collectionCosts: decision.collectionCosts }
          : {}),
      }),
    );

    return {
      ...(group.id === undefined ? {} : { customerId: group.id }),
      step: lead.step,
      channel: lead.channel,
      tone: lead.tone,
      ...(lead.locale === undefined ? {} : { locale: lead.locale }),
      payBy: lead.payBy,
      lines,
      totals: totalsOf(lines),
      fee: lead.step.fee,
    };
  });

  return { bundles, waiting };
}
