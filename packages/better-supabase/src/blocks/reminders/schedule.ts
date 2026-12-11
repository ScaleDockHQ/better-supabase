import type { ExpandInput } from "../../core/recurrence.ts";
import type { RecordRef } from "../../schema/types.ts";

import { expandRule } from "../../core/recurrence.ts";
import { temporal } from "../../core/temporal-required.ts";

export interface ReminderPlanInput {
  readonly id: string;
  readonly dtstart: Temporal.ZonedDateTime;
  readonly rrule?: string;
  readonly columns?: ExpandInput["columns"];
  readonly offsetMinutes: number;
}

export interface PlannedDelivery {
  readonly reminderId: string;
  readonly occurrenceAt: Temporal.Instant;
  readonly runAt: Temporal.Instant;
  /** One job per reminder and occurrence. Pass this to `enqueueOnce`. */
  readonly dedupeKey: string;
}

export interface DeliveryPayload {
  readonly reminderId: string;
  /**
   * Sent through a queue it travels as ISO text, which `reminders.job` reads
   * back.
   */
  readonly occurrenceAt: Temporal.Instant;
  readonly organizationId: string;
  /** Who set the reminder; `createBlocks` notifies them. */
  readonly userId?: string;
  /**
   * The reminded subject, from `list_reminder_schedule`; its watchers are
   * notified too.
   */
  readonly subject?: RecordRef;
}

/** A reminder whose rule `planReminderDeliveries` couldn't expand. */
export interface InvalidReminderRule {
  readonly reminderId: string;
  /** Why, such as `Invalid RRULE: BYHOUR is not supported`. */
  readonly problem: string;
}

export interface PlanReminderOptions {
  /**
   * Receives each reminder whose rule can't be expanded. The other reminders
   * are still planned, so one bad rule never stops the batch.
   */
  readonly onInvalid?: (invalid: InvalidReminderRule) => void;
}

/**
 * Expands each rule between `from` and `until` and returns one delivery per
 * occurrence, shifted earlier by `offsetMinutes`. The caller enqueues each row
 * as a delayed `reminders.deliver` job with `dedupeKey`. A rule that can't be
 * expanded plans nothing for its reminder and goes to `onInvalid`.
 */
export function planReminderDeliveries(
  items: readonly ReminderPlanInput[],
  window: {
    readonly from: Temporal.ZonedDateTime;
    readonly until: Temporal.ZonedDateTime;
  },
  options: PlanReminderOptions = {},
): readonly PlannedDelivery[] {
  const time = temporal();
  const planned: PlannedDelivery[] = [];

  for (const item of items) {
    let occurrences: Temporal.ZonedDateTime[];

    try {
      occurrences = expandRule({
        dtstart: item.dtstart,
        ...(item.rrule === undefined ? {} : { rrule: item.rrule }),
        ...(item.columns === undefined ? {} : { columns: item.columns }),
        // The occurrences whose run time falls in the window; `until` is
        // exclusive there, so one more minute keeps an occurrence at the edge.
        window: {
          from: window.from.toInstant().add({ minutes: item.offsetMinutes }),
          until: window.until
            .toInstant()
            .add({ minutes: item.offsetMinutes + 1 }),
        },
      });
    } catch (error) {
      if (!(error instanceof TypeError || error instanceof RangeError)) {
        throw error;
      }

      options.onInvalid?.({ reminderId: item.id, problem: error.message });
      continue;
    }

    for (const occurrence of occurrences) {
      const runAt = occurrence.subtract({ minutes: item.offsetMinutes });

      if (time.ZonedDateTime.compare(runAt, window.from) < 0) {
        continue;
      }

      if (time.ZonedDateTime.compare(runAt, window.until) > 0) {
        continue;
      }

      const occurrenceAt = occurrence.toInstant();
      planned.push({
        reminderId: item.id,
        occurrenceAt,
        runAt: runAt.toInstant(),
        dedupeKey: `${item.id}:${occurrenceAt.toString()}`,
      });
    }
  }

  return planned;
}

/**
 * Records the delivery, then notifies. A second run of the same occurrence is a
 * no-op in SQL.
 */
export async function deliverReminder(
  payload: DeliveryPayload,
  effects: {
    readonly markSent: (
      reminderId: string,
      occurrenceAt: Temporal.Instant,
    ) => Promise<void>;
    readonly notify: (payload: DeliveryPayload) => Promise<void>;
  },
): Promise<void> {
  await effects.markSent(payload.reminderId, payload.occurrenceAt);
  await effects.notify(payload);
}
