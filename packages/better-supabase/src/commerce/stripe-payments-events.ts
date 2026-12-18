import type { Money } from "./money.ts";
import type {
  PaymentDecline,
  PaymentEvent,
  PaymentEventType,
  PaymentReversal,
} from "./payments.ts";
import type {
  StripePaymentError,
  StripePaymentsClient,
} from "./stripe-payments.ts";

import { temporal } from "../core/temporal-required.ts";
import { fromStripeAmount } from "./stripe-shared.ts";

const EVENTS: Readonly<Record<string, PaymentEventType>> = {
  "payment_intent.requires_action": "payment.requires_action",
  "payment_intent.processing": "payment.processing",
  "payment_intent.amount_capturable_updated": "payment.authorized",
  "payment_intent.succeeded": "payment.succeeded",
  "payment_intent.payment_failed": "payment.failed",
  "payment_intent.canceled": "payment.canceled",
};

export const REFERENCE = "better_supabase_reference";

const HARD_DECLINES = new Set([
  "stolen_card",
  "lost_card",
  "pickup_card",
  "fraudulent",
  "restricted_card",
  "invalid_account",
  "card_not_supported",
]);

/**
 * A Stripe payment error as the shared failure: `insufficient_funds` and
 * generic declines can work later; an expired card, a closed account, a revoked
 * mandate, a lost card or a 3-D Secure request can't without the customer.
 */
export function stripeFailure(error: StripePaymentError): PaymentDecline {
  const code = error.decline_code ?? error.code ?? undefined;

  const base = {
    ...(code === undefined ? {} : { code }),
    ...(error.message ? { message: error.message } : {}),
  };

  const known = (
    reason: PaymentDecline["reason"],
    retryable: boolean,
  ): PaymentDecline => ({ reason, ...base, retryable });

  if (code === "insufficient_funds") {
    return known("insufficient_funds", true);
  }

  if (code === "expired_card") {
    return known("expired_method", false);
  }

  if (
    code === "authentication_required" ||
    code === "authentication_not_supported" ||
    code === "payment_intent_authentication_failure"
  ) {
    return known("authentication_required", false);
  }

  if (code === "account_closed" || code === "bank_account_closed") {
    return known("account_closed", false);
  }

  if (
    code === "debit_not_authorized" ||
    code === "mandate_not_found" ||
    code === "payment_method_not_available"
  ) {
    return known("mandate_invalid", false);
  }

  if (
    code === "invalid_account_number" ||
    code === "invalid_iban" ||
    code === "incorrect_number" ||
    code === "invalid_number" ||
    code === "bank_account_unusable"
  ) {
    return known("invalid_account", false);
  }

  if (code === "processing_error" || code === "try_again_later") {
    return known("processing_error", true);
  }

  if (code === undefined) {
    return known("other", false);
  }

  return known("card_declined", !HARD_DECLINES.has(code));
}

/**
 * A Stripe dispute reason as the shared reversal reason: `debit_not_authorized`
 * and `fraudulent` are unauthorized debits (SEPA MD01 and MD06 land here as a
 * refund request).
 */
export function stripeReversal(
  reason: string | undefined,
  message?: string,
): PaymentReversal {
  const code = reason ?? undefined;

  const shared: PaymentReversal["reason"] =
    code === "debit_not_authorized" || code === "fraudulent"
      ? "unauthorized"
      : code === "insufficient_funds"
        ? "insufficient_funds"
        : code === "bank_cannot_process"
          ? "account_closed"
          : code === "customer_initiated"
            ? "refund_requested"
            : code === undefined
              ? "other"
              : "disputed";

  return {
    reason: shared,
    ...(code === undefined ? {} : { code }),
    ...(message === undefined ? {} : { message }),
  };
}

const objectOf = (value: unknown): Readonly<Record<string, unknown>> =>
  typeof value === "object" && value !== null ? { ...value } : {};

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value.length > 0 ? value : undefined;

function refundEventType(status: unknown): PaymentEventType | undefined {
  if (status === "succeeded") {
    return "refund.succeeded";
  }

  if (status === "failed") {
    return "refund.failed";
  }

  if (status === "canceled") {
    return "refund.canceled";
  }

  if (status === "pending" || status === "requires_action") {
    return "refund.pending";
  }

  return undefined;
}

function refundObjectEvent(
  eventId: string,
  object: Readonly<Record<string, unknown>>,
  occurredAt: Temporal.Instant,
  accountId: string | undefined,
  fallbackPaymentId?: string,
): PaymentEvent | undefined {
  const mappedType = refundEventType(object["status"]);
  const intent = object["payment_intent"];

  const paymentId =
    text(intent) ?? text(objectOf(intent)["id"]) ?? fallbackPaymentId;

  const refundId = text(object["id"]);
  const currency = text(object["currency"]);
  const value = object["amount"];

  const parsed =
    currency === undefined || typeof value !== "number"
      ? undefined
      : fromStripeAmount(value, currency);

  const amount = parsed?.ok ? parsed.data : undefined;

  if (
    mappedType === undefined ||
    paymentId === undefined ||
    refundId === undefined
  ) {
    return undefined;
  }

  return {
    id: eventId,
    type: mappedType,
    paymentId,
    refundId,
    occurredAt,
    ...(accountId === undefined ? {} : { accountId }),
    ...(amount === undefined ? {} : { amount }),
  };
}

/**
 * Paginates `charge.refunded` when `charge.refunds.has_more` is true, returning
 * one `PaymentEvent` per refund on the charge so each refund is deduplicated
 * without double settlement.
 */
export async function stripeChargeRefundEvents(
  stripe: Pick<StripePaymentsClient, "refunds">,
  event: unknown,
  options?: { readonly stripeAccount?: string },
): Promise<readonly PaymentEvent[]> {
  const envelope = objectOf(event);
  const id = text(envelope["id"]);
  const type = text(envelope["type"]);
  const accountId = text(envelope["account"]) ?? options?.stripeAccount;
  const object = objectOf(objectOf(envelope["data"])["object"]);

  if (id === undefined || type !== "charge.refunded") {
    return stripePaymentEvents(event);
  }

  const refunds = objectOf(object["refunds"]);

  if (refunds["has_more"] !== true || stripe.refunds.list === undefined) {
    return stripePaymentEvents(event);
  }

  const chargeId = text(object["id"]);
  const intent = object["payment_intent"];
  const paymentId = text(intent) ?? text(objectOf(intent)["id"]);

  if (chargeId === undefined || paymentId === undefined) {
    return [];
  }

  const created = envelope["created"];

  const occurredAt =
    typeof created === "number"
      ? temporal().Instant.fromEpochMilliseconds(created * 1000)
      : temporal().Now.instant();

  const out: PaymentEvent[] = [];
  let cursor: string | undefined;

  for (;;) {
    const page = await stripe.refunds.list(
      {
        charge: chargeId,
        limit: 100,
        ...(cursor === undefined ? {} : { starting_after: cursor }),
      },
      accountId === undefined ? undefined : { stripeAccount: accountId },
    );

    for (const refund of page.data) {
      const mapped = refundObjectEvent(
        `${id}:${refund.id}`,
        {
          id: refund.id,
          amount: refund.amount,
          currency: refund.currency,
          status: refund.status,
          payment_intent: refund.payment_intent,
        },
        occurredAt,
        accountId,
        paymentId,
      );

      if (mapped !== undefined) {
        out.push(mapped);
      }
    }

    const last = page.data.at(-1);

    if (page.has_more !== true || last === undefined) {
      break;
    }

    cursor = last.id;
  }

  return out;
}

/**
 * The payment events in a verified Stripe event, such as one the webhook inbox
 * stored with `stripeInboxVerify`. Event types the contract doesn't cover give
 * none. Needs `Temporal`.
 */
export function stripePaymentEvents(event: unknown): readonly PaymentEvent[] {
  const envelope = objectOf(event);
  const id = text(envelope["id"]);
  const type = text(envelope["type"]);
  const accountId = text(envelope["account"]);
  const object = objectOf(objectOf(envelope["data"])["object"]);
  const created = envelope["created"];

  if (id === undefined || type === undefined || typeof created !== "number") {
    return [];
  }

  // Partial funding (e.g. bank transfer underpayment) is never settlement.
  if (type === "payment_intent.partially_funded") {
    return [];
  }

  const occurredAt = temporal().Instant.fromEpochMilliseconds(created * 1000);
  const currency = text(object["currency"]);

  const amountOf = (key: string): Money | undefined => {
    const value = object[key];

    if (currency === undefined || typeof value !== "number") {
      return undefined;
    }

    const parsed = fromStripeAmount(value, currency);

    return parsed.ok ? parsed.data : undefined;
  };

  const mapped = EVENTS[type];

  if (mapped !== undefined) {
    const paymentId = text(object["id"]);

    if (paymentId === undefined) {
      return [];
    }

    const reference = text(objectOf(object["metadata"])[REFERENCE]);

    const amount = amountOf(
      mapped === "payment.succeeded" ? "amount_received" : "amount",
    );

    const error = objectOf(object["last_payment_error"]);

    const failure =
      mapped === "payment.failed"
        ? stripeFailure({
            code: text(error["code"]) ?? null,
            decline_code: text(error["decline_code"]) ?? null,
            message: text(error["message"]) ?? null,
          })
        : undefined;

    return [
      {
        id,
        type: mapped,
        paymentId,
        occurredAt,
        ...(accountId === undefined ? {} : { accountId }),
        ...(reference === undefined ? {} : { reference }),
        ...(amount === undefined ? {} : { amount }),
        ...(failure === undefined ? {} : { failure }),
      },
    ];
  }

  if (type === "charge.dispute.created") {
    const paymentId = text(object["payment_intent"]);

    if (paymentId === undefined) {
      return [];
    }

    const amount = amountOf("amount");

    return [
      {
        id,
        type: "payment.reversed",
        paymentId,
        occurredAt,
        reversal: stripeReversal(text(object["reason"])),
        ...(accountId === undefined ? {} : { accountId }),
        ...(amount === undefined ? {} : { amount }),
      },
    ];
  }

  if (type.startsWith("refund.") || type === "charge.refund.updated") {
    const mappedRefund = refundObjectEvent(id, object, occurredAt, accountId);

    return mappedRefund === undefined ? [] : [mappedRefund];
  }

  if (type === "charge.refunded") {
    const intent = object["payment_intent"];
    const paymentId = text(intent) ?? text(objectOf(intent)["id"]);
    const refunds = objectOf(object["refunds"])["data"];

    if (paymentId === undefined || !Array.isArray(refunds)) {
      return [];
    }

    const out: PaymentEvent[] = [];

    for (const item of refunds) {
      const record = objectOf(item);
      const refundId = text(record["id"]);

      if (refundId === undefined) {
        continue;
      }

      const mappedRefund = refundObjectEvent(
        `${id}:${refundId}`,
        record,
        occurredAt,
        accountId,
        paymentId,
      );

      if (mappedRefund !== undefined) {
        out.push(mappedRefund);
      }
    }

    return out;
  }

  return [];
}
