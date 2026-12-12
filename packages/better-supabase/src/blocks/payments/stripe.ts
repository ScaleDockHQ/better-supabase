import type { Money } from "../../commerce/money.ts";
import type {
  PaymentAccountStatus,
  PaymentDisputeStatus,
  PaymentsWebhookEvent,
} from "./payments.ts";

import { stripePaymentEvents } from "../../commerce/stripe-payments.ts";
import { fromStripeAmount } from "../../commerce/stripe-shared.ts";
import { isRecord } from "../../core/guards.ts";
import { temporal } from "../../core/temporal-required.ts";

const objectOf = (value: unknown): Readonly<Record<string, unknown>> =>
  isRecord(value) ? value : {};

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value.length > 0 ? value : undefined;

/** Stripe's dispute statuses in the block's four. */
const DISPUTE_STATUS: Readonly<Record<string, PaymentDisputeStatus>> = {
  warning_needs_response: "needs_response",
  needs_response: "needs_response",
  warning_under_review: "under_review",
  under_review: "under_review",
  warning_closed: "won",
  won: "won",
  // The charge was refunded while the dispute was open: the money went back.
  charge_refunded: "lost",
  lost: "lost",
};

function disputeEvent(
  id: string,
  type: string,
  object: Readonly<Record<string, unknown>>,
): PaymentsWebhookEvent | undefined {
  const intent = object["payment_intent"];
  const paymentId = text(intent) ?? text(objectOf(intent)["id"]);
  const disputeId = text(object["id"]);

  if (paymentId === undefined || disputeId === undefined) {
    return undefined;
  }

  const currency = text(object["currency"]);
  const value = object["amount"];

  const parsed =
    currency === undefined || typeof value !== "number"
      ? undefined
      : fromStripeAmount(value, currency);

  const amount: Money | undefined = parsed?.ok ? parsed.data : undefined;

  const due = objectOf(object["evidence_details"])["due_by"];
  const reason = text(object["reason"]);

  return {
    kind: "dispute",
    id,
    type:
      type === "charge.dispute.created"
        ? "dispute.created"
        : type === "charge.dispute.closed"
          ? "dispute.closed"
          : "dispute.updated",
    paymentId,
    disputeId,
    status: DISPUTE_STATUS[text(object["status"]) ?? ""] ?? "needs_response",
    ...(reason === undefined ? {} : { reason }),
    ...(amount === undefined ? {} : { amount }),
    ...(typeof due === "number"
      ? { evidenceDueAt: temporal().Instant.fromEpochMilliseconds(due * 1000) }
      : {}),
  };
}

function accountStatus(
  object: Readonly<Record<string, unknown>>,
): PaymentAccountStatus {
  if (object["charges_enabled"] === true) {
    return "active";
  }

  return text(objectOf(object["requirements"])["disabled_reason"]) === undefined
    ? "pending"
    : "restricted";
}

/**
 * The events `createPayments().handleWebhook` applies from a verified Stripe
 * event, such as one the webhook inbox stored with `stripeInboxVerify`:
 * PaymentIntent and refund events through `stripePaymentEvents`, disputes
 * (`charge.dispute.*`) and Connect account updates (`account.updated`). Other
 * types give none. Needs `Temporal`.
 */
export function stripePaymentsEvents(
  event: unknown,
): readonly PaymentsWebhookEvent[] {
  const envelope = objectOf(event);
  const id = text(envelope["id"]);
  const type = text(envelope["type"]);
  const object = objectOf(objectOf(envelope["data"])["object"]);

  if (id === undefined || type === undefined) {
    return [];
  }

  if (type.startsWith("charge.dispute.")) {
    const found = disputeEvent(id, type, object);

    return found === undefined ? [] : [found];
  }

  if (type === "account.updated") {
    const accountId = text(object["id"]);

    return accountId === undefined
      ? []
      : [
          {
            kind: "account",
            id,
            accountId,
            status: accountStatus(object),
            capabilities: objectOf(object["capabilities"]),
          },
        ];
  }

  return stripePaymentEvents(event).map((shared) => ({
    kind: "payment",
    event: shared,
  }));
}
