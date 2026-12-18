import type { Money } from "../../commerce/money.ts";
import type { Result } from "../../core/result.ts";
import type { WebhookInput } from "../../core/signatures.ts";
import type {
  PaymentAccountStatus,
  PaymentDisputeStatus,
  PaymentPayoutStatus,
  PaymentsWebhookEvent,
} from "./payments.ts";

import { stripePaymentEvents } from "../../commerce/stripe-payments.ts";
import { fromStripeAmount } from "../../commerce/stripe-shared.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";
import { verifyStripeWebhook } from "../webhooks/verify.ts";

const objectOf = (value: unknown): Readonly<Record<string, unknown>> =>
  isRecord(value) ? value : {};

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value.length > 0 ? value : undefined;

/** The Accounts v2 thin event types retrieved via `v2.core.accounts.retrieve`. */
export const STRIPE_ACCOUNTS_V2_THIN_EVENTS: readonly string[] = [
  "v2.core.account[configuration.merchant].capability_status_updated",
  "v2.core.account[configuration.customer].capability_status_updated",
  "v2.core.account[requirements].updated",
];

/** A verified Stripe v2 thin event notification payload. */
export interface StripeThinEvent {
  readonly id: string;
  readonly type: string;
  readonly related_object?: {
    readonly id?: string;
    readonly type?: string;
    readonly url?: string;
  };
}

/** Minimal Stripe v2 client surface for retrieving Accounts v2 state. */
export interface StripeAccountsV2Client {
  readonly v2: {
    readonly core: {
      readonly accounts: {
        retrieve(
          id: string,
          params?: { readonly include?: readonly string[] },
        ): Promise<Readonly<Record<string, unknown>>>;
      };
    };
  };
}

/**
 * Verifies a Stripe thin webhook destination with its own `whsec_` secret (kept
 * separate from snapshot webhook secrets) and returns the thin notification.
 */
export async function verifyStripeThinWebhook(
  input: WebhookInput,
  thinWebhookSecret: string | readonly string[],
  options?: { readonly tolerance?: number },
): Promise<Result<StripeThinEvent>> {
  const verified = await verifyStripeWebhook(
    input,
    thinWebhookSecret,
    options ?? {},
  );

  if (!verified.ok) {
    return verified;
  }

  const envelope = objectOf(verified.data.payload);
  const id = text(envelope["id"]);
  const type = text(envelope["type"]);

  if (id === undefined || type === undefined) {
    return err(
      dbError("invalid_input", "Thin webhook payload is missing id or type", {
        hint: "PAYMENT_WEBHOOK_PAYLOAD_INVALID",
      }),
    );
  }

  const related = objectOf(envelope["related_object"]);
  const relatedId = text(related["id"]);
  const relatedType = text(related["type"]);
  const relatedUrl = text(related["url"]);

  return ok({
    id,
    type,
    ...(relatedId === undefined &&
    relatedType === undefined &&
    relatedUrl === undefined
      ? {}
      : {
          related_object: {
            ...(relatedId === undefined ? {} : { id: relatedId }),
            ...(relatedType === undefined ? {} : { type: relatedType }),
            ...(relatedUrl === undefined ? {} : { url: relatedUrl }),
          },
        }),
  });
}

function accountsV2Status(
  account: Readonly<Record<string, unknown>>,
): PaymentAccountStatus {
  // Accounts v2: never read v1 charges_enabled / payouts_enabled flags.
  const config = objectOf(account["configuration"]);
  const merchant = objectOf(config["merchant"]);
  const capabilities = objectOf(merchant["capabilities"]);
  const cardPayments = objectOf(capabilities["card_payments"]);
  const cardStatus = text(cardPayments["status"]);

  if (cardStatus === "active") {
    return "active";
  }

  if (cardStatus === "pending") {
    return "pending";
  }

  const requirements = objectOf(account["requirements"]);
  const summary = objectOf(requirements["summary"]);
  const minimumDeadline = objectOf(summary["minimum_deadline"]);

  if (
    cardStatus === "inactive" ||
    cardStatus === "unrequested" ||
    text(minimumDeadline["status"]) === "past_due"
  ) {
    return "restricted";
  }

  return "pending";
}

/**
 * Handles an Accounts v2 thin event by retrieving the current account with
 * `configuration.merchant`, `configuration.customer` and `requirements`
 * included, then mapping its status to a `PaymentsWebhookEvent`. Returns
 * `undefined` for non-account thin events.
 */
export async function stripeAccountsV2Event(
  stripe: StripeAccountsV2Client,
  thinEvent: StripeThinEvent,
): Promise<PaymentsWebhookEvent | undefined> {
  if (!STRIPE_ACCOUNTS_V2_THIN_EVENTS.includes(thinEvent.type)) {
    return undefined;
  }

  const accountId = text(thinEvent.related_object?.id);

  if (accountId === undefined) {
    return undefined;
  }

  const account = await stripe.v2.core.accounts.retrieve(accountId, {
    include: [
      "configuration.merchant",
      "configuration.customer",
      "requirements",
    ],
  });

  const config = objectOf(account["configuration"]);
  const merchant = objectOf(config["merchant"]);
  const customer = objectOf(config["customer"]);
  const requirements = objectOf(account["requirements"]);

  return {
    kind: "account",
    id: thinEvent.id,
    accountId,
    status: accountsV2Status(account),
    capabilities: {
      merchant: objectOf(merchant["capabilities"]),
      customer: objectOf(customer["capabilities"]),
      requirements,
    },
  };
}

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

const PAYOUT_STATUS: Readonly<Record<string, PaymentPayoutStatus>> = {
  pending: "pending",
  in_transit: "in_transit",
  paid: "paid",
  failed: "failed",
  canceled: "cancelled",
  cancelled: "cancelled",
};

const PAYOUT_EVENTS = new Set([
  "payout.created",
  "payout.updated",
  "payout.paid",
  "payout.failed",
  "payout.canceled",
]);

function disputeEvent(
  id: string,
  type: string,
  object: Readonly<Record<string, unknown>>,
  accountId: string | undefined,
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
    ...(accountId === undefined ? {} : { accountId }),
    ...(reason === undefined ? {} : { reason }),
    ...(amount === undefined ? {} : { amount }),
    ...(typeof due === "number"
      ? { evidenceDueAt: temporal().Instant.fromEpochMilliseconds(due * 1000) }
      : {}),
  };
}

function payoutEvent(
  id: string,
  type: string,
  object: Readonly<Record<string, unknown>>,
  accountId: string | undefined,
): PaymentsWebhookEvent | undefined {
  const payoutId = text(object["id"]);
  const currency = text(object["currency"]);
  const value = object["amount"];

  if (
    payoutId === undefined ||
    currency === undefined ||
    typeof value !== "number"
  ) {
    return undefined;
  }

  const parsed = fromStripeAmount(value, currency);

  if (!parsed.ok) {
    return undefined;
  }

  const arrival = object["arrival_date"];

  const arrivalDate =
    typeof arrival === "number"
      ? temporal()
          .Instant.fromEpochMilliseconds(arrival * 1000)
          .toZonedDateTimeISO("UTC")
          .toPlainDate()
      : undefined;

  const failureCode = text(object["failure_code"]);
  const failureMessage = text(object["failure_message"]);

  return {
    kind: "payout",
    id,
    type:
      type === "payout.created" ||
      type === "payout.updated" ||
      type === "payout.paid" ||
      type === "payout.failed" ||
      type === "payout.canceled"
        ? type
        : "payout.updated",
    payoutId,
    status: PAYOUT_STATUS[text(object["status"]) ?? ""] ?? "pending",
    amount: parsed.data,
    ...(accountId === undefined ? {} : { accountId }),
    ...(arrivalDate === undefined ? {} : { arrivalDate }),
    ...(failureCode === undefined ? {} : { failureCode }),
    ...(failureMessage === undefined ? {} : { failureMessage }),
  };
}

function mandateEvent(
  id: string,
  object: Readonly<Record<string, unknown>>,
  accountId: string | undefined,
): PaymentsWebhookEvent | undefined {
  const mandateId = text(object["id"]);
  const rawStatus = text(object["status"]);

  if (mandateId === undefined || rawStatus === undefined) {
    return undefined;
  }

  const status =
    rawStatus === "active" || rawStatus === "inactive" ? rawStatus : "pending";

  const pm = object["payment_method"];
  const paymentMethodId = text(pm) ?? text(objectOf(pm)["id"]);

  const reference =
    text(
      objectOf(objectOf(object["payment_method_details"])["sepa_debit"])[
        "reference"
      ],
    ) ?? mandateId;

  return {
    kind: "mandate",
    id,
    mandateId,
    reference,
    status,
    ...(accountId === undefined ? {} : { accountId }),
    ...(paymentMethodId === undefined ? {} : { paymentMethodId }),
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
 * snapshot event, such as one the webhook inbox stored with
 * `stripeInboxVerify`: PaymentIntent and refund events through
 * `stripePaymentEvents`, disputes (`charge.dispute.*`), v1 Connect account
 * updates (`account.updated`), mandates (`mandate.updated`) and payouts
 * (`payout.*`). For Accounts v2 thin events, verify with
 * `verifyStripeThinWebhook` and resolve with `stripeAccountsV2Event`. Needs
 * `Temporal`.
 */
export function stripePaymentsEvents(
  event: unknown,
): readonly PaymentsWebhookEvent[] {
  const envelope = objectOf(event);
  const id = text(envelope["id"]);
  const type = text(envelope["type"]);
  const accountId = text(envelope["account"]);
  const object = objectOf(objectOf(envelope["data"])["object"]);

  if (id === undefined || type === undefined) {
    return [];
  }

  if (type.startsWith("charge.dispute.")) {
    const found = disputeEvent(id, type, object, accountId);

    return found === undefined ? [] : [found];
  }

  if (type === "account.updated") {
    const resolvedAccountId = text(object["id"]);

    return resolvedAccountId === undefined
      ? []
      : [
          {
            kind: "account",
            id,
            accountId: resolvedAccountId,
            status: accountStatus(object),
            capabilities: objectOf(object["capabilities"]),
          },
        ];
  }

  if (type === "mandate.updated") {
    const found = mandateEvent(id, object, accountId);

    return found === undefined ? [] : [found];
  }

  if (PAYOUT_EVENTS.has(type)) {
    const found = payoutEvent(id, type, object, accountId);

    return found === undefined ? [] : [found];
  }

  return stripePaymentEvents(event).map((shared) => ({
    kind: "payment",
    event: shared,
  }));
}
