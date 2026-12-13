import type { Money } from "../../commerce/money.ts";
import type {
  InvoiceDunningLevel,
  InvoiceDunningLevelInput,
} from "./collections.ts";
import type { WikDebtor } from "./wik.ts";

import { temporal } from "../../core/temporal-required.ts";
import { WIK_CONSUMER_NOTICE_DAYS, wikCollectionCostCharge } from "./wik.ts";

/** How a reminder reaches the customer. */
export type DunningChannel =
  | "email"
  | "sms"
  | "letter"
  | "registered_email"
  | "voice";

/** The channels a step can use. */
export const DUNNING_CHANNELS: readonly DunningChannel[] = Object.freeze([
  "email",
  "sms",
  "letter",
  "registered_email",
  "voice",
]);

/** The tone a reminder's wording takes. */
export type DunningTone = "friendly" | "neutral" | "firm" | "final";

/** The tones a step can take. */
export const DUNNING_TONES: readonly DunningTone[] = Object.freeze([
  "friendly",
  "neutral",
  "firm",
  "final",
]);

/** Why an invoice's dunning is paused. */
export type DunningPauseReason =
  | "dispute"
  | "payment_plan"
  | "promise_to_pay"
  | "debt_counselling"
  | "bankruptcy"
  | "deceased"
  | "other";

/** The reason codes a pause can carry. */
export const DUNNING_PAUSE_REASONS: readonly DunningPauseReason[] =
  Object.freeze([
    "dispute",
    "payment_plan",
    "promise_to_pay",
    "debt_counselling",
    "bankruptcy",
    "deceased",
    "other",
  ]);

/** One step of a dunning track as `defineDunningTrack` takes it. */
export interface DunningStepInput {
  /** Days past the due date the step is reached. */
  readonly daysAfterDue: number;
  /** Default `email`. */
  readonly channel?: DunningChannel | undefined;
  /** Days the reminder gives the customer to pay. Default 14. */
  readonly paymentTermDays?: number | undefined;
  /** Default `neutral`. */
  readonly tone?: DunningTone | undefined;
  /** The locale the reminder is written in; the track's when unset. */
  readonly locale?: string | undefined;
  readonly templateKey: string;
  readonly textKey?: string | undefined;
  /** A reminder fee in minor units of the invoice's currency. Default `0n`. */
  readonly fee?: bigint | undefined;
  /** The last step. Only the last step can be final. */
  readonly final?: boolean | undefined;
  /**
   * This step is the 14-day letter a consumer must receive before collection
   * costs. A step that is a notice is never skipped.
   */
  readonly notice?: boolean | undefined;
  /** This step charges WIK collection costs, when the 14-day rule allows it. */
  readonly collectionCosts?: boolean | undefined;
}

/** One step of a dunning track, with its defaults filled in. */
export interface DunningStep {
  /** 1 for the first step, as the invoice's dunning level counts. */
  readonly level: number;
  readonly daysAfterDue: number;
  readonly channel: DunningChannel;
  readonly paymentTermDays: number;
  readonly tone: DunningTone;
  readonly locale?: string;
  readonly templateKey: string;
  readonly textKey?: string;
  readonly fee: bigint;
  readonly final: boolean;
  readonly notice: boolean;
  readonly collectionCosts: boolean;
}

/** A dunning track as `defineDunningTrack` takes it. */
export interface DunningTrackInput {
  readonly steps: readonly DunningStepInput[];
  /** The fewest days between two reminders to one invoice. Default 0. */
  readonly minIntervalDays?: number | undefined;
  /** The locale of steps that name none. */
  readonly locale?: string | undefined;
}

/** An organization's dunning track: its steps and the spacing between them. */
export interface DunningTrack {
  readonly steps: readonly DunningStep[];
  readonly minIntervalDays: number;
  readonly locale?: string;
}

const MAX_STEPS = 20;

const wholeDays = (value: number, name: string, max = 99_999): number => {
  if (!Number.isInteger(value) || value < 0 || value > max) {
    throw new RangeError(`${name} is a whole number of days from 0 to ${max}`);
  }

  return value;
};

const key = (value: string, name: string): string => {
  const trimmed = value.trim();

  if (trimmed.length === 0 || trimmed.length > 200) {
    throw new RangeError(`${name} is 1 to 200 characters`);
  }

  return trimmed;
};

/**
 * Checks and fills a dunning track. Throws a `RangeError` when the steps are
 * empty or more than 20, when their days do not rise, when a step before the
 * last is final, for an unknown channel or tone, or when a step charges
 * collection costs without a notice step at least 15 days before it (the 14-day
 * letter plus the day it arrives).
 */
export function defineDunningTrack(input: DunningTrackInput): DunningTrack {
  if (input.steps.length === 0 || input.steps.length > MAX_STEPS) {
    throw new RangeError(`A track has 1 to ${MAX_STEPS} steps`);
  }

  const steps = input.steps.map((step, index): DunningStep => {
    const channel = step.channel ?? "email";
    const tone = step.tone ?? "neutral";

    if (!DUNNING_CHANNELS.includes(channel)) {
      throw new RangeError(`Step ${index + 1} has an unknown channel`);
    }

    if (!DUNNING_TONES.includes(tone)) {
      throw new RangeError(`Step ${index + 1} has an unknown tone`);
    }

    const fee = step.fee ?? 0n;

    if (fee < 0n) {
      throw new RangeError(`Step ${index + 1} has a negative fee`);
    }

    const final = step.final ?? false;

    if (final && index < input.steps.length - 1) {
      throw new RangeError("Only the last step can be final");
    }

    return {
      level: index + 1,
      daysAfterDue: wholeDays(step.daysAfterDue, "daysAfterDue"),
      channel,
      paymentTermDays: wholeDays(
        step.paymentTermDays ?? 14,
        "paymentTermDays",
        365,
      ),
      tone,
      ...(step.locale === undefined ? {} : { locale: step.locale }),
      templateKey: key(step.templateKey, "templateKey"),
      ...(step.textKey === undefined
        ? {}
        : { textKey: key(step.textKey, "textKey") }),
      fee,
      final,
      notice: step.notice ?? false,
      collectionCosts: step.collectionCosts ?? false,
    };
  });

  for (const [index, step] of steps.entries()) {
    const before = steps[index - 1];

    if (before && step.daysAfterDue <= before.daysAfterDue) {
      throw new RangeError(
        "Each step comes more days after the due date than the one before",
      );
    }

    if (step.collectionCosts) {
      const notice = steps
        .slice(0, index)
        .findLast((candidate) => candidate.notice);

      if (!notice) {
        throw new RangeError(
          `Step ${step.level} charges collection costs, so a notice step must come before it`,
        );
      }

      if (
        step.daysAfterDue - notice.daysAfterDue <
        WIK_CONSUMER_NOTICE_DAYS + 1
      ) {
        throw new RangeError(
          `Step ${step.level} charges collection costs, so it comes at least ${WIK_CONSUMER_NOTICE_DAYS + 1} days after the notice step`,
        );
      }
    }
  }

  return {
    steps,
    minIntervalDays: wholeDays(
      input.minIntervalDays ?? 0,
      "minIntervalDays",
      365,
    ),
    ...(input.locale === undefined ? {} : { locale: input.locale }),
  };
}

/**
 * The levels `setDunningLevels` stores for a track. The stored levels keep the
 * days, template, text, fee and final flag; keep the channel, payment term,
 * tone, locale and the notice and cost flags with the track in the app.
 */
export function dunningLevelsOf(
  track: DunningTrack,
): readonly InvoiceDunningLevelInput[] {
  return track.steps.map((step) => ({
    daysAfterDue: step.daysAfterDue,
    templateKey: step.templateKey,
    ...(step.textKey === undefined ? {} : { textKey: step.textKey }),
    fee: step.fee,
    final: step.final,
  }));
}

/**
 * A track from the levels `dunningLevels` returns, so existing levels keep
 * working: each becomes an email step with the default term and tone.
 */
export function dunningTrackFromLevels(
  levels: readonly InvoiceDunningLevel[],
  options: Omit<DunningTrackInput, "steps"> = {},
): DunningTrack {
  return defineDunningTrack({
    ...options,
    steps: levels
      .toSorted((a, b) => a.level - b.level)
      .map((level) => ({
        daysAfterDue: level.daysAfterDue,
        templateKey: level.templateKey,
        textKey: level.textKey,
        fee: level.fee,
        final: level.final,
      })),
  });
}

/** Where one invoice stands, as `nextDunningStep` reads it. */
export interface DunningState {
  readonly dueOn: Temporal.PlainDate | string;
  /** The step reached so far; 0 before the first reminder. */
  readonly level: number;
  /** The day the last reminder went out. */
  readonly lastReminderOn?: Temporal.PlainDate | string | undefined;
  /** A pause: no reminder before `resumeOn`, or none at all without it. */
  readonly pause?:
    | {
        readonly reason: DunningPauseReason;
        readonly resumeOn?: Temporal.PlainDate | string | undefined;
      }
    | undefined;
  /** The customer is excluded from dunning altogether. */
  readonly customerExcluded?: boolean | undefined;
  /** What is open, the principal of collection costs. */
  readonly balance?: Money | undefined;
  /** Default `consumer`, the stricter rule for collection costs. */
  readonly debtor?: WikDebtor | undefined;
  /** The day the customer received the notice step's letter. */
  readonly noticeReceivedOn?: Temporal.PlainDate | string | undefined;
  /** The customer's locale, used before the track's. */
  readonly locale?: string | undefined;
}

/** What to do for one invoice today. */
export type DunningDecision =
  | {
      readonly action: "send";
      readonly step: DunningStep;
      readonly level: number;
      readonly channel: DunningChannel;
      readonly tone: DunningTone;
      readonly locale?: string;
      /** The pay-by date the reminder names: today plus the step's term. */
      readonly payBy: Temporal.PlainDate;
      /** The WIK charge to add, when the step charges costs and may. */
      readonly collectionCosts?: {
        readonly amount: Money;
        readonly description: string;
      };
    }
  | {
      readonly action: "wait";
      readonly reason: "not_due" | "min_interval" | "paused";
      readonly until?: Temporal.PlainDate;
      readonly pauseReason?: DunningPauseReason;
    }
  | { readonly action: "wait"; readonly reason: "excluded" | "done" };

/**
 * The next reminder for one invoice on `asOf`, or why it waits. An excluded
 * customer, a pause until after `asOf` and the minimum interval since the last
 * reminder hold it. Otherwise it moves to the highest step it reached, but
 * never past a notice step it has not had.
 */
export function nextDunningStep(
  track: DunningTrack,
  state: DunningState,
  asOf: Temporal.PlainDate | string,
): DunningDecision {
  const { PlainDate } = temporal();
  const today = PlainDate.from(asOf);

  if (state.customerExcluded) {
    return { action: "wait", reason: "excluded" };
  }

  const remaining = track.steps.filter((step) => step.level > state.level);

  if (remaining.length === 0) {
    return { action: "wait", reason: "done" };
  }

  if (state.pause) {
    const resumeOn =
      state.pause.resumeOn === undefined
        ? undefined
        : PlainDate.from(state.pause.resumeOn);

    if (!resumeOn || PlainDate.compare(today, resumeOn) < 0) {
      return {
        action: "wait",
        reason: "paused",
        pauseReason: state.pause.reason,
        ...(resumeOn ? { until: resumeOn } : {}),
      };
    }
  }

  const dueOn = PlainDate.from(state.dueOn);

  const reachedOn = (step: DunningStep): Temporal.PlainDate =>
    dueOn.add({ days: step.daysAfterDue });

  const reached = remaining.filter(
    (step) => PlainDate.compare(reachedOn(step), today) <= 0,
  );

  const [next] = remaining;

  if (reached.length === 0 && next) {
    return { action: "wait", reason: "not_due", until: reachedOn(next) };
  }

  if (state.lastReminderOn !== undefined) {
    const allowed = PlainDate.from(state.lastReminderOn).add({
      days: track.minIntervalDays,
    });

    if (PlainDate.compare(today, allowed) < 0) {
      return { action: "wait", reason: "min_interval", until: allowed };
    }
  }

  const step = reached.find((candidate) => candidate.notice) ?? reached.at(-1);

  if (!step) {
    return { action: "wait", reason: "done" };
  }

  const locale = step.locale ?? state.locale ?? track.locale;

  const costs =
    step.collectionCosts &&
    state.balance?.currency === "EUR" &&
    state.balance.amount > 0n
      ? wikCollectionCostCharge({
          balance: state.balance,
          debtor: state.debtor ?? "consumer",
          noticeReceivedOn: state.noticeReceivedOn,
          asOf: today,
        })
      : undefined;

  return {
    action: "send",
    step,
    level: step.level,
    channel: step.channel,
    tone: step.tone,
    ...(locale === undefined ? {} : { locale }),
    payBy: today.add({ days: step.paymentTermDays }),
    ...(costs ? { collectionCosts: costs } : {}),
  };
}
