import type { MandateScheme, SequenceType } from "./payments.ts";

/** The days of pre-notification SEPA expects before a collection, by default. */
export const SEPA_PRE_NOTIFICATION_DAYS = 14;

/**
 * The sequence type of a collection under a mandate: `FRST` for the first one,
 * `RCUR` for the ones after it, `OOFF` for a one-off mandate and `FNAL` for the
 * last one. `collected` counts the collections that already settled.
 */
export function sepaSequenceType(options: {
  readonly collected: number;
  readonly oneOff?: boolean;
  readonly final?: boolean;
}): SequenceType {
  if (options.oneOff === true) {
    return "OOFF";
  }

  if (options.final === true && options.collected > 0) {
    return "FNAL";
  }

  return options.collected === 0 ? "FRST" : "RCUR";
}

/**
 * The last day to tell the debtor about a collection on `collectionOn` (a
 * `Temporal.PlainDate`): `days` before it, 14 by default.
 */
export function sepaPreNotificationDate(
  collectionOn: Temporal.PlainDate,
  days: number = SEPA_PRE_NOTIFICATION_DAYS,
): Temporal.PlainDate {
  return collectionOn.subtract({ days });
}

/**
 * How long after a collection the debtor can have it refunded: 8 weeks for an
 * authorized Core debit, 13 months for an unauthorized one, never for B2B.
 */
export interface SepaRefundRights {
  readonly authorizedWeeks: number | undefined;
  readonly unauthorizedMonths: number | undefined;
}

export function sepaRefundRights(scheme: MandateScheme): SepaRefundRights {
  return scheme === "sepa_core"
    ? { authorizedWeeks: 8, unauthorizedMonths: 13 }
    : { authorizedWeeks: undefined, unauthorizedMonths: undefined };
}

/**
 * The last day a Core debit collected on `collectedOn` can be refunded as
 * authorized or unauthorized, or `undefined` for B2B.
 */
export function sepaRefundDeadline(
  scheme: MandateScheme,
  collectedOn: Temporal.PlainDate,
  kind: "authorized" | "unauthorized",
): Temporal.PlainDate | undefined {
  const rights = sepaRefundRights(scheme);

  if (kind === "authorized") {
    return rights.authorizedWeeks === undefined
      ? undefined
      : collectedOn.add({ weeks: rights.authorizedWeeks });
  }

  return rights.unauthorizedMonths === undefined
    ? undefined
    : collectedOn.add({ months: rights.unauthorizedMonths });
}
