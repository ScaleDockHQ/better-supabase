import type { Money } from "../../commerce/money.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { DunningState } from "./dunning-track.ts";

import { allocateMoney } from "../../commerce/money.ts";
import { temporal } from "../../core/temporal-required.ts";

/** Where a payment arrangement stands. */
export type ArrangementStatus =
  | "proposed"
  | "accepted"
  | "rejected"
  | "withdrawn"
  | "defaulted"
  | "completed";

/** One instalment of an arrangement. */
export interface ArrangementInstalment {
  readonly number: number;
  readonly dueOn: Temporal.PlainDate;
  readonly amount: Money;
}

/** A payment arrangement the debtor proposes in the portal. */
export interface PaymentArrangement {
  readonly invoiceIds: readonly string[];
  readonly status: ArrangementStatus;
  readonly proposedOn: Temporal.PlainDate;
  readonly instalments: readonly ArrangementInstalment[];
  readonly total: Money;
  readonly decidedOn?: Temporal.PlainDate;
  readonly decidedBy?: string;
  readonly note?: string;
}

export interface ProposeArrangementInput {
  /** The open invoices the arrangement covers. */
  readonly invoiceIds: readonly string[];
  /** What is open on them together. */
  readonly balance: Money;
  /** How many instalments, 2 or more. */
  readonly instalments: number;
  /** The date of the first instalment. */
  readonly firstDueOn: Temporal.PlainDate | string;
  /** Default 1: one instalment a month. */
  readonly everyMonths?: number | undefined;
  readonly today: Temporal.PlainDate | string;
  readonly note?: string | undefined;
}

export interface ArrangementLimits {
  /** The most instalments a debtor can ask for. Default 12. */
  readonly maxInstalments?: number;
  /** The furthest the first date lies from today, in days. Default 45. */
  readonly maxDaysToFirst?: number;
}

/**
 * A payment arrangement the debtor asks for: the balance split over equal
 * monthly instalments, the leftover cents on the first ones. It starts as
 * `proposed`, and reminders stay blocked until staff decide (see
 * `debtorDunningPause`). Throws a `RangeError` for fewer than 2 or too many
 * instalments, a first date in the past or too far away, no invoices or an
 * empty balance.
 */
export function proposePaymentArrangement(
  input: ProposeArrangementInput,
  limits: ArrangementLimits = {},
): PaymentArrangement {
  const { PlainDate } = temporal();
  const today = PlainDate.from(input.today);
  const first = PlainDate.from(input.firstDueOn);
  const max = limits.maxInstalments ?? 12;
  const maxDays = limits.maxDaysToFirst ?? 45;
  const every = input.everyMonths ?? 1;

  if (input.invoiceIds.length === 0 || input.balance.amount <= 0n) {
    throw new RangeError("An arrangement covers open invoices with a balance");
  }

  if (
    !Number.isInteger(input.instalments) ||
    input.instalments < 2 ||
    input.instalments > max
  ) {
    throw new RangeError(`An arrangement has 2 to ${max} instalments`);
  }

  if (!Number.isInteger(every) || every < 1 || every > 12) {
    throw new RangeError("Instalments are 1 to 12 months apart");
  }

  if (
    PlainDate.compare(first, today) < 0 ||
    first.since(today, { largestUnit: "days" }).days > maxDays
  ) {
    throw new RangeError(
      `The first instalment is today or within ${maxDays} days`,
    );
  }

  const parts = allocateMoney(
    input.balance,
    Array.from({ length: input.instalments }, () => 1),
  );

  return {
    invoiceIds: [...input.invoiceIds],
    status: "proposed",
    proposedOn: today,
    instalments: parts.map((amount, index) => ({
      number: index + 1,
      dueOn: first.add({ months: index * every }),
      amount,
    })),
    total: input.balance,
    ...(input.note === undefined ? {} : { note: input.note }),
  };
}

/**
 * Staff decide a proposal: `accept` as it stands or `reject`. Only a proposed
 * arrangement is decided. A debtor can `withdraw` a proposed or accepted one.
 * Throws a `RangeError` for any other change.
 */
export function decideArrangement(
  arrangement: PaymentArrangement,
  decision: "accept" | "reject" | "withdraw",
  by: string,
  on: Temporal.PlainDate | string,
): PaymentArrangement {
  const { PlainDate } = temporal();

  const allowed =
    decision === "withdraw"
      ? arrangement.status === "proposed" || arrangement.status === "accepted"
      : arrangement.status === "proposed";

  if (!allowed) {
    throw new RangeError(
      `A ${arrangement.status} arrangement can't be ${decision === "accept" ? "accepted" : decision === "reject" ? "rejected" : "withdrawn"}`,
    );
  }

  const status: ArrangementStatus =
    decision === "accept"
      ? "accepted"
      : decision === "reject"
        ? "rejected"
        : "withdrawn";

  return {
    ...arrangement,
    status,
    decidedOn: PlainDate.from(on),
    decidedBy: by,
  };
}

/**
 * The state of an accepted arrangement on a day, given what was paid since it
 * was accepted: `completed` once all is paid, `defaulted` when an instalment is
 * more than `graceDays` late, otherwise unchanged. Other statuses stay.
 */
export function arrangementProgress(
  arrangement: PaymentArrangement,
  paid: Money,
  asOf: Temporal.PlainDate | string,
  graceDays = 5,
): ArrangementStatus {
  const { PlainDate } = temporal();

  if (arrangement.status !== "accepted") {
    return arrangement.status;
  }

  if (paid.amount >= arrangement.total.amount) {
    return "completed";
  }

  const today = PlainDate.from(asOf);
  let due = 0n;

  for (const instalment of arrangement.instalments) {
    if (
      PlainDate.compare(instalment.dueOn.add({ days: graceDays }), today) < 0
    ) {
      due += instalment.amount.amount;
    }
  }

  return paid.amount < due ? "defaulted" : "accepted";
}

/** Why a debtor disputes an invoice. */
export type DisputeReason =
  | "not_received"
  | "incorrect_amount"
  | "already_paid"
  | "not_delivered"
  | "not_ordered"
  | "other";

/** The reasons a dispute can carry. */
export const DISPUTE_REASONS: readonly DisputeReason[] = Object.freeze([
  "not_received",
  "incorrect_amount",
  "already_paid",
  "not_delivered",
  "not_ordered",
  "other",
]);

/** A dispute on one invoice. */
export interface InvoiceDispute {
  readonly invoiceId: string;
  readonly reason: DisputeReason;
  readonly text?: string;
  readonly openedOn: Temporal.PlainDate;
  readonly status: "open" | "upheld" | "rejected" | "withdrawn";
  readonly resolvedOn?: Temporal.PlainDate;
}

/**
 * A debtor disputes one invoice with a reason code. While it is open, the
 * invoice's reminders are paused. `other` needs a text. Throws a `RangeError`
 * for an unknown reason, a text over 2,000 characters or `other` without text.
 */
export function openDispute(input: {
  readonly invoiceId: string;
  readonly reason: DisputeReason;
  readonly text?: string | undefined;
  readonly openedOn: Temporal.PlainDate | string;
}): InvoiceDispute {
  const { PlainDate } = temporal();
  const text = input.text?.trim();

  if (!DISPUTE_REASONS.includes(input.reason)) {
    throw new RangeError("Unknown dispute reason");
  }

  if ((text?.length ?? 0) > 2000) {
    throw new RangeError("A dispute text is at most 2000 characters");
  }

  if (input.reason === "other" && !text) {
    throw new RangeError("A dispute for another reason needs a text");
  }

  return {
    invoiceId: input.invoiceId,
    reason: input.reason,
    ...(text ? { text } : {}),
    openedOn: PlainDate.from(input.openedOn),
    status: "open",
  };
}

/**
 * Staff close an open dispute: `upheld` (the debtor is right), `rejected` or
 * `withdrawn` (the debtor gives it up). Reminders resume after any of them.
 */
export function resolveDispute(
  dispute: InvoiceDispute,
  outcome: "upheld" | "rejected" | "withdrawn",
  on: Temporal.PlainDate | string,
): InvoiceDispute {
  if (dispute.status !== "open") {
    throw new RangeError(`A ${dispute.status} dispute is closed already`);
  }

  return {
    ...dispute,
    status: outcome,
    resolvedOn: temporal().PlainDate.from(on),
  };
}

/**
 * The pause the portal puts on one invoice's reminders, for
 * `DunningState.pause`: an open dispute (`dispute`) or a proposed or accepted
 * arrangement that covers it (`payment_plan`). A dispute wins. It is
 * `undefined` when neither holds, so a rejected, withdrawn or defaulted
 * arrangement lets the reminders run again. The pause has no end date: staff
 * decide, or the arrangement ends.
 */
export function debtorDunningPause(
  invoiceId: string,
  portal: {
    readonly arrangements?: readonly PaymentArrangement[];
    readonly disputes?: readonly InvoiceDispute[];
  },
): DunningState["pause"] {
  if (
    portal.disputes?.some(
      (dispute) => dispute.invoiceId === invoiceId && dispute.status === "open",
    )
  ) {
    return { reason: "dispute" };
  }

  if (
    portal.arrangements?.some(
      (arrangement) =>
        (arrangement.status === "proposed" ||
          arrangement.status === "accepted") &&
        arrangement.invoiceIds.includes(invoiceId),
    )
  ) {
    return { reason: "payment_plan" };
  }

  return undefined;
}

/** An open item as the portal lists it. */
export interface PortalOpenItem {
  readonly invoiceId: string;
  readonly balance: Money;
}

/** What `payments.pay` takes for a "pay now" on one open item. */
export interface PortalPayNow {
  readonly payable: RecordRef<"invoice">;
  readonly amount: Money;
  readonly idempotencyKey: string;
  readonly returnUrl?: string;
  readonly description?: string;
}

/**
 * The `payments.pay` input for "pay now" on one open item: the invoice as the
 * payable and, by default, all that is open. A part payment stays within the
 * balance. The idempotency key follows the invoice, the amount and the balance,
 * so a double click returns the same payment while a payment that changed the
 * balance gets a new one. Throws a `RangeError` for nothing open, an amount
 * above the balance, or another currency.
 */
export function payNowInput(
  item: PortalOpenItem,
  options: {
    readonly amount?: Money | undefined;
    readonly returnUrl?: string | undefined;
    readonly description?: string | undefined;
  } = {},
): PortalPayNow {
  const amount = options.amount ?? item.balance;

  if (item.balance.amount <= 0n) {
    throw new RangeError("Nothing is open on this invoice");
  }

  if (
    amount.currency !== item.balance.currency ||
    amount.amount <= 0n ||
    amount.amount > item.balance.amount
  ) {
    throw new RangeError("Pay more than 0 and at most the open balance");
  }

  return {
    payable: { type: "invoice", id: item.invoiceId },
    amount,
    idempotencyKey: `portal-pay:${item.invoiceId}:${item.balance.amount}:${amount.amount}:${amount.currency}`,
    ...(options.returnUrl === undefined
      ? {}
      : { returnUrl: options.returnUrl }),
    ...(options.description === undefined
      ? {}
      : { description: options.description }),
  };
}
