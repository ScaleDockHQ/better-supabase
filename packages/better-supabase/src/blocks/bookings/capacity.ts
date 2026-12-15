import type { Money } from "../../commerce/money.ts";

import { moneyOf } from "../money-codec.ts";
import {
  bigintOf,
  intervalOf,
  oneOf,
  optionalInstant,
  optionalText,
  recordOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

/** How a service's bookings are confirmed. */
export type BookingConfirmation = "auto" | "manual";

/** What a late cancel by the customer does. */
export type BookingLateCancel = "refuse" | "fee";

/** What a hold waits for before it can be confirmed. */
export type BookingAwaiting = "approval" | "deposit" | "offer";

/** The policy of a service: confirmation, deposit, cancellation and waitlist. */
export interface BookingPolicy {
  readonly serviceId: string;
  /** `manual`: every booking waits for a manager's approval. */
  readonly confirmation: BookingConfirmation;
  /**
   * With `auto`, a booking that fills the slot past this share of its seats
   * (basis points) waits for approval and holds its seats meanwhile. 10000
   * confirms them all.
   */
  readonly autoConfirmBps: number;
  /** In minor units of `currency`; 0 asks for none. */
  readonly depositAmount: bigint;
  readonly currency?: string;
  /** How long a hold waits for its deposit: 1 to 72 hours. */
  readonly unpaidHoldFor: Temporal.Duration;
  /** A customer cancel this close to the start is late. 0 means never. */
  readonly cancelWindow: Temporal.Duration;
  readonly lateCancel: BookingLateCancel;
  /** In minor units, added as a due charge on a late cancel. */
  readonly lateCancelFee: bigint;
  /** In minor units, added as a due charge when a no-show is marked. */
  readonly noShowFee: bigint;
  /** Whether customers can wait for a full slot. */
  readonly waitlist: boolean;
  /** How long a waitlist offer holds a freed slot. */
  readonly offerFor: Temporal.Duration;
  /** No offers this close to the start. */
  readonly waitlistLock: Temporal.Duration;
}

/** A policy change: keys left out keep their value. */
export interface BookingPolicyInput {
  readonly confirmation?: BookingConfirmation;
  readonly autoConfirmBps?: number;
  /** In minor units of `currency`. */
  readonly depositAmount?: bigint;
  /** ISO 4217, such as `EUR`; needed once any amount is above 0. */
  readonly currency?: string | null;
  readonly unpaidHoldFor?: Temporal.Duration | string;
  readonly cancelWindow?: Temporal.Duration | string;
  readonly lateCancel?: BookingLateCancel;
  readonly lateCancelFee?: bigint;
  readonly noShowFee?: bigint;
  readonly waitlist?: boolean;
  readonly offerFor?: Temporal.Duration | string;
  readonly waitlistLock?: Temporal.Duration | string;
}

export type BookingChargeKind = "deposit" | "late_cancel" | "no_show";

export type BookingChargeStatus = "due" | "paid" | "waived" | "void";

/**
 * What a booking owes. The block records it and its events; the app charges it
 * through its payments and settles it with `settleCharge`.
 */
export interface BookingCharge {
  readonly id: string;
  readonly bookingId: string;
  readonly kind: BookingChargeKind;
  readonly amount: Money;
  /** `void`: a deposit whose hold expired or was cancelled unpaid. */
  readonly status: BookingChargeStatus;
  /** The app's payment id. */
  readonly reference?: string;
  readonly createdAt: Temporal.Instant;
  readonly settledAt?: Temporal.Instant;
}

export type BookingWaitlistStatus =
  | "waiting"
  | "offered"
  | "claimed"
  | "expired"
  | "withdrawn";

/** A customer waiting for a full slot. */
export interface BookingWaitlistEntry {
  readonly id: string;
  readonly serviceId: string;
  /** Only this resource will do; unset takes any of the service's. */
  readonly resourceId?: string;
  readonly startsAt: Temporal.Instant;
  readonly partySize: number;
  readonly customerName?: string;
  readonly customerEmail?: string;
  readonly customerUserId?: string;
  readonly status: BookingWaitlistStatus;
  /** Until when an open offer holds the slot. */
  readonly offerExpiresAt?: Temporal.Instant;
  /** The hold an offer placed. */
  readonly bookingId?: string;
  readonly createdAt: Temporal.Instant;
}

const CONFIRMATIONS: readonly BookingConfirmation[] = ["auto", "manual"];
const LATE_CANCELS: readonly BookingLateCancel[] = ["refuse", "fee"];
const AWAITING: readonly BookingAwaiting[] = ["approval", "deposit", "offer"];

const KINDS: readonly BookingChargeKind[] = [
  "deposit",
  "late_cancel",
  "no_show",
];

const CHARGE_STATUSES: readonly BookingChargeStatus[] = [
  "due",
  "paid",
  "waived",
  "void",
];

const ENTRY_STATUSES: readonly BookingWaitlistStatus[] = [
  "waiting",
  "offered",
  "claimed",
  "expired",
  "withdrawn",
];

/** What a booking row's `awaiting` holds, or undefined. */
export function awaitingOf(value: unknown): BookingAwaiting | undefined {
  return AWAITING.find((each) => each === value);
}

export function bookingPolicyOf(value: unknown): BookingPolicy {
  const row = recordOf(value, "booking policy");
  const currency = optionalText(row["currency"]);

  return {
    serviceId: textOf(row["serviceId"]),
    confirmation: oneOf(row["confirmation"], CONFIRMATIONS, "auto"),
    autoConfirmBps: Number(row["autoConfirmBps"] ?? 10_000),
    depositAmount: bigintOf(row["depositAmount"] ?? "0", "depositAmount"),
    ...(currency === undefined ? {} : { currency }),
    unpaidHoldFor: intervalOf(row["unpaidHoldFor"]),
    cancelWindow: intervalOf(row["cancelWindow"]),
    lateCancel: oneOf(row["lateCancel"], LATE_CANCELS, "fee"),
    lateCancelFee: bigintOf(row["lateCancelFee"] ?? "0", "lateCancelFee"),
    noShowFee: bigintOf(row["noShowFee"] ?? "0", "noShowFee"),
    waitlist: row["waitlist"] === true,
    offerFor: intervalOf(row["offerFor"]),
    waitlistLock: intervalOf(row["waitlistLock"]),
  };
}

/** The jsonb a policy change sends: durations as strings, unset keys left out. */
export function policyItem(input: BookingPolicyInput): Record<string, unknown> {
  const item: Record<string, unknown> = {};

  for (const [key, value] of Object.entries(input)) {
    if (value === undefined) {
      continue;
    }

    item[key] =
      typeof value === "bigint" || (value !== null && typeof value === "object")
        ? String(value)
        : value;
  }

  return item;
}

export function bookingChargeOf(value: unknown): BookingCharge {
  const row = recordOf(value, "booking charge");
  const reference = optionalText(row["reference"]);
  const settledAt = optionalInstant(row["settledAt"]);

  return {
    id: textOf(row["id"]),
    bookingId: textOf(row["bookingId"]),
    kind: oneOf(row["kind"], KINDS, "deposit"),
    amount: moneyOf(row["amount"], row["currency"], "amount"),
    status: oneOf(row["status"], CHARGE_STATUSES, "due"),
    ...(reference === undefined ? {} : { reference }),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(settledAt === undefined ? {} : { settledAt }),
  };
}

export function waitlistEntryOf(value: unknown): BookingWaitlistEntry {
  const row = recordOf(value, "waitlist entry");

  const text = (key: string) => {
    const found = optionalText(row[key]);

    return found === undefined ? {} : { [key]: found };
  };

  const offerExpiresAt = optionalInstant(row["offerExpiresAt"]);

  return {
    id: textOf(row["id"]),
    serviceId: textOf(row["serviceId"]),
    ...text("resourceId"),
    startsAt: requiredInstant(row["startsAt"], "startsAt"),
    partySize: Number(row["partySize"] ?? 1),
    ...text("customerName"),
    ...text("customerEmail"),
    ...text("customerUserId"),
    status: oneOf(row["status"], ENTRY_STATUSES, "waiting"),
    ...(offerExpiresAt === undefined ? {} : { offerExpiresAt }),
    ...text("bookingId"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
  };
}
