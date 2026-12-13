import type { Result } from "better-supabase";
import type {
  Mandate,
  Payment,
  PaymentDecline,
  PaymentEvent,
  PaymentEventType,
  PaymentMethod,
  PaymentReversal,
  PaymentStatus,
  Refund,
  RefundStatus,
} from "better-supabase/commerce";

import { ok } from "better-supabase";
import { SEPA_PRE_NOTIFICATION_DAYS } from "better-supabase/commerce";

import type { Json } from "./read.ts";

import { list, obj, readAmount, str, zero } from "./read.ts";

/**
 * The metadata key that carries `CreatePaymentInput.reference` to Mollie and
 * back.
 */
export const REFERENCE = "better_supabase_reference";

/** The customer metadata key that remembers the default mandate. */
export const DEFAULT_MANDATE = "better_supabase_default_mandate";

const STATUS: Readonly<Record<string, PaymentStatus>> = {
  open: "requires_action",
  pending: "processing",
  authorized: "authorized",
  paid: "succeeded",
  failed: "failed",
  canceled: "canceled",
  expired: "canceled",
};

const EVENT: Readonly<Record<string, PaymentEventType>> = {
  open: "payment.requires_action",
  pending: "payment.processing",
  authorized: "payment.authorized",
  paid: "payment.succeeded",
  failed: "payment.failed",
  canceled: "payment.canceled",
  expired: "payment.canceled",
};

const REFUND_STATUS: Readonly<Record<string, RefundStatus>> = {
  queued: "pending",
  pending: "pending",
  processing: "pending",
  refunded: "succeeded",
  failed: "failed",
  canceled: "canceled",
};

/**
 * Mollie's `details.failureReason` (cards) or `details.bankReasonCode` (SEPA
 * return codes) as the shared failure. A short balance and a generic issuer
 * refusal can work later; an expired or invalid method, a closed account or a
 * missing mandate can't.
 */
export function mollieFailure(details: Json, message?: string): PaymentDecline {
  const code = str(details["bankReasonCode"]) ?? str(details["failureReason"]);

  const base = {
    ...(code === undefined ? {} : { code }),
    ...(message === undefined ? {} : { message }),
  };

  const known = (
    reason: PaymentDecline["reason"],
    retryable: boolean,
  ): PaymentDecline => ({ reason, ...base, retryable });

  switch (code ?? "") {
    case "insufficient_funds":
    case "AM04": {
      return known("insufficient_funds", true);
    }

    case "card_expired":
    case "inactive_card": {
      return known("expired_method", false);
    }

    case "invalid_card_number":
    case "invalid_cvv":
    case "invalid_card_holder_name":
    case "invalid_card_type":
    case "AC01": {
      return known("invalid_account", false);
    }

    case "AC04":
    case "AC06":
    case "MD07": {
      return known("account_closed", false);
    }

    case "MD01":
    case "MD02": {
      return known("mandate_invalid", false);
    }

    case "refused_by_issuer": {
      return known("card_declined", true);
    }

    case "possible_fraud": {
      return known("card_declined", false);
    }

    default: {
      return known("other", false);
    }
  }
}

/**
 * A chargeback's reason code (`reason.code`) as the shared reversal reason.
 * `MD06` is a refund request, `MD01` a debit with no mandate, `AM04` a short
 * balance, `AC04` a closed account and `MS02` a refusal by the debtor.
 */
export function mollieReversal(
  code: string | undefined,
  message?: string,
): PaymentReversal {
  const reason: PaymentReversal["reason"] =
    code === "MD06"
      ? "refund_requested"
      : code === "MD01"
        ? "no_mandate"
        : code === "AM04"
          ? "insufficient_funds"
          : code === "AC04" || code === "AC01"
            ? "account_closed"
            : code === "MS02"
              ? "debtor_refused"
              : code === undefined
                ? "disputed"
                : "other";

  return {
    reason,
    ...(code === undefined ? {} : { code }),
    ...(message === undefined ? {} : { message }),
  };
}

/** A Mollie payment as the shared `Payment`. */
export function paymentOf(name: string, json: Json): Result<Payment> {
  const amount = readAmount(json["amount"]);

  if (!amount.ok) {
    return amount;
  }

  const status = str(json["status"]) ?? "";
  const currency = amount.data.currency;

  const refunded =
    json["amountRefunded"] === undefined
      ? ok(zero(currency))
      : readAmount(json["amountRefunded"]);

  if (!refunded.ok) {
    return refunded;
  }

  const capturedField = json["amountCaptured"];

  const captured =
    capturedField === undefined
      ? ok(status === "paid" ? amount.data : zero(currency))
      : readAmount(capturedField);

  if (!captured.ok) {
    return captured;
  }

  const { [REFERENCE]: reference = "", ...metadata } = stringsOf(
    json["metadata"],
  );

  const redirect = str(obj(obj(json["_links"])["checkout"])["href"]);

  return ok({
    id: str(json["id"]) ?? "",
    provider: name,
    status: STATUS[status] ?? "failed",
    amount: amount.data,
    captured: captured.data,
    refunded: refunded.data,
    reference,
    ...(redirect === undefined ? {} : { redirectUrl: redirect }),
    metadata,
  });
}

/** The string values of a metadata object; Mollie keeps any JSON there. */
function stringsOf(value: unknown): Record<string, string> {
  const out: Record<string, string> = {};

  for (const [key, item] of Object.entries(obj(value))) {
    if (typeof item === "string") {
      out[key] = item;
    }
  }

  return out;
}

/** A Mollie refund as the shared `Refund`. */
export function refundOf(json: Json, paymentId: string): Result<Refund> {
  const amount = readAmount(json["amount"]);

  if (!amount.ok) {
    return amount;
  }

  return ok({
    id: str(json["id"]) ?? "",
    paymentId,
    amount: amount.data,
    status: REFUND_STATUS[str(json["status"]) ?? ""] ?? "pending",
  });
}

/** The payment's mandate-free failure, read from its `details`. */
export const failureOf = (json: Json): PaymentDecline =>
  mollieFailure(obj(json["details"]));

/** A Mollie mandate as the shared `Mandate`. */
export function mandateOf(
  name: string,
  json: Json,
  customer: string,
  days: number | undefined,
  temporal: typeof Temporal,
): Mandate {
  const status = str(json["status"]);
  const id = str(json["id"]) ?? "";
  const signed = str(json["signatureDate"]) ?? str(json["createdAt"]);

  return {
    id,
    provider: name,
    scheme: "sepa_core",
    status:
      status === "valid"
        ? "active"
        : status === "invalid"
          ? "inactive"
          : "pending",
    reference: str(json["mandateReference"]) ?? id,
    customer,
    paymentMethodId: id,
    signedOn: temporal.PlainDate.from((signed ?? "").slice(0, 10)),
    sequence: "FRST",
    preNotificationDays: days ?? SEPA_PRE_NOTIFICATION_DAYS,
  };
}

/** A saved Mollie mandate as a payment method; PayPal and the like give none. */
export function methodOf(
  name: string,
  json: Json,
  customer: string,
  defaultId: string | undefined,
): PaymentMethod | undefined {
  const id = str(json["id"]);
  const details = obj(json["details"]);

  if (id === undefined || json["status"] === "invalid") {
    return undefined;
  }

  const base = { id, provider: name, customer, isDefault: id === defaultId };

  if (json["method"] === "directdebit") {
    const iban = str(details["consumerAccount"]) ?? "";

    return {
      ...base,
      type: "sepa_debit",
      last4: iban.slice(-4),
      mandateId: id,
      ...(iban.length >= 2 ? { brand: iban.slice(0, 2) } : {}),
    };
  }

  if (json["method"] === "creditcard") {
    const brand = str(details["cardLabel"]);
    const expiry = str(details["cardExpiryDate"]);

    return {
      ...base,
      type: "card",
      last4: str(details["cardNumber"]) ?? "",
      mandateId: id,
      ...(brand === undefined ? {} : { brand }),
      ...(expiry === undefined ? {} : { expires: expiry.slice(0, 7) }),
    };
  }

  return undefined;
}

/**
 * The payment events in a fetched Mollie payment. Mollie webhooks carry no
 * event id, so ids are built from the object and its status, which a redelivery
 * repeats. Pass the payment fetched with `embed=refunds,chargebacks` to get
 * refund and chargeback events too.
 */
export function molliePaymentEvents(
  payment: Json,
  temporal: typeof Temporal,
  now: Temporal.Instant = temporal.Now.instant(),
): readonly PaymentEvent[] {
  const paymentId = str(payment["id"]);
  const status = str(payment["status"]);

  if (paymentId === undefined || status === undefined) {
    return [];
  }

  const at = (...values: unknown[]): Temporal.Instant => {
    for (const value of values) {
      const text = str(value);

      if (text !== undefined) {
        try {
          return temporal.Instant.from(text);
        } catch {
          // Try the next timestamp.
        }
      }
    }

    return now;
  };

  const events: PaymentEvent[] = [];
  const parsed = paymentOf("mollie", payment);
  const mapped = EVENT[status];

  if (mapped !== undefined && parsed.ok) {
    const stamp: Readonly<Record<string, unknown>> = {
      paid: payment["paidAt"],
      failed: payment["failedAt"],
      canceled: payment["canceledAt"],
      expired: payment["expiredAt"],
      authorized: payment["authorizedAt"],
    };

    events.push({
      id: `${paymentId}:${status}`,
      type: mapped,
      paymentId,
      occurredAt: at(stamp[status], payment["createdAt"]),
      amount: parsed.data.amount,
      ...(parsed.data.reference === ""
        ? {}
        : { reference: parsed.data.reference }),
      ...(mapped === "payment.failed" ? { failure: failureOf(payment) } : {}),
    });
  }

  const embedded = obj(payment["_embedded"]);

  for (const refund of list(embedded["refunds"])) {
    const refundId = str(refund["id"]);
    const refundStatus = str(refund["status"]);
    const amount = readAmount(refund["amount"]);

    if (
      refundId === undefined ||
      (refundStatus !== "refunded" && refundStatus !== "failed")
    ) {
      continue;
    }

    events.push({
      id: `${refundId}:${refundStatus}`,
      type: refundStatus === "refunded" ? "refund.succeeded" : "refund.failed",
      paymentId,
      refundId,
      occurredAt: at(refund["createdAt"]),
      ...(amount.ok ? { amount: amount.data } : {}),
    });
  }

  for (const chargeback of list(embedded["chargebacks"])) {
    const chargebackId = str(chargeback["id"]);
    const reason = obj(chargeback["reason"]);
    const amount = readAmount(chargeback["amount"]);

    if (chargebackId === undefined) {
      continue;
    }

    events.push({
      id: chargebackId,
      type: "payment.reversed",
      paymentId,
      occurredAt: at(chargeback["createdAt"]),
      reversal: mollieReversal(str(reason["code"]), str(reason["description"])),
      ...(amount.ok ? { amount: amount.data } : {}),
    });
  }

  return events;
}
