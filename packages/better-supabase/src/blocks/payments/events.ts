import type { StatusChangedEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A payment as its events carry it. */
export interface PaymentEventData {
  readonly organizationId: string;
  readonly id: string;
  /** The payable record: an invoice, an order, a booking or any subject. */
  readonly subjectType: string;
  readonly subjectId: string;
  readonly provider: string;
  /** The provider's payment id, once the provider made the payment. */
  readonly reference: string | null;
  /** In minor units, as text. */
  readonly amount: string;
  /** What the provider captured, in minor units, as text. */
  readonly captured: string;
  readonly currency: string;
  readonly status:
    | "requires_action"
    | "processing"
    | "authorized"
    | "succeeded"
    | "failed"
    | "cancelled";
}

/** A refund of a payment as its events carry it. */
export interface PaymentRefundEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly paymentId: string;
  readonly amount: string;
  readonly currency: string;
  readonly status: "pending" | "succeeded" | "failed" | "cancelled";
}

/** A dispute (chargeback) of a payment as its events carry it. */
export interface PaymentDisputeEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly paymentId: string;
  readonly amount: string;
  readonly currency: string;
  readonly status: "needs_response" | "under_review" | "won" | "lost";
  readonly reason: string | null;
}

/** A tenant's provider account as its events carry it. */
export interface PaymentAccountEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly provider: string;
  /** The provider's account id, such as a Stripe Connect `acct_` id. */
  readonly reference: string;
  readonly status: "pending" | "active" | "restricted" | "disabled";
}

/** A saved payment method as its events carry it. */
export interface PaymentMethodEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly payerType: string;
  readonly payerId: string;
  readonly provider: string;
  readonly type: string;
}

/** A SEPA mandate as its events carry it. */
export interface PaymentMandateEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly payerType: string;
  readonly payerId: string;
  /** The unique mandate reference (`MndtId`). */
  readonly reference: string;
  readonly status: "pending" | "active" | "revoked" | "completed";
  readonly collections: number;
  /** Retries made since the last regular collection. */
  readonly retryAttempts: number;
  /** The day the next retry is due, as `YYYY-MM-DD`. */
  readonly nextRetryOn: string | null;
  /** The retries are spent: the payer is asked to pay online instead. */
  readonly requestDue: boolean;
}

/** A provider payout to a tenant's bank account as its events carry it. */
export interface PaymentPayoutEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly accountId: string | null;
  readonly provider: string;
  readonly reference: string;
  readonly amount: string;
  readonly currency: string;
  readonly status: "pending" | "in_transit" | "paid" | "failed" | "canceled";
}

/** The events of the `payments` block: type to data. */
export type PaymentsEvents = {
  readonly "payment.created": PaymentEventData;
  readonly "payment.authorized": PaymentEventData;
  readonly "payment.succeeded": PaymentEventData;
  readonly "payment.failed": PaymentEventData;
  readonly "payment.cancelled": PaymentEventData;
  readonly "payment_refund.created": PaymentRefundEventData;
  readonly "payment_refund.succeeded": PaymentRefundEventData;
  readonly "payment_refund.failed": PaymentRefundEventData;
  readonly "payment_dispute.created": PaymentDisputeEventData;
  readonly "payment_dispute.updated": PaymentDisputeEventData;
  readonly "payment_dispute.closed": PaymentDisputeEventData;
  readonly "payment_account.created": PaymentAccountEventData;
  readonly "payment_account.updated": PaymentAccountEventData;
  readonly "payment_method.created": PaymentMethodEventData;
  readonly "payment_method.deleted": PaymentMethodEventData;
  readonly "payment_mandate.created": PaymentMandateEventData;
  readonly "payment_mandate.activated": PaymentMandateEventData;
  readonly "payment_mandate.revoked": PaymentMandateEventData;
  readonly "payment_mandate.collected": PaymentMandateEventData;
  readonly "payment_mandate.reversed": PaymentMandateEventData;
  readonly "payment_payout.created": PaymentPayoutEventData;
  readonly "payment_payout.updated": PaymentPayoutEventData;
  readonly "payment_payout.paid": PaymentPayoutEventData;
  readonly "payment_payout.failed": PaymentPayoutEventData;
  readonly "payment_payout.cancelled": PaymentPayoutEventData;
  readonly "payment.status_changed": StatusChangedEventData;
  readonly "payment_refund.status_changed": StatusChangedEventData;
  readonly "payment_dispute.status_changed": StatusChangedEventData;
  readonly "payment_mandate.status_changed": StatusChangedEventData;
  readonly "payment_payout.status_changed": StatusChangedEventData;
};

/** The `payments` block's event types, for its manifest and `onBlockEvent`. */
export const paymentsEvents: Events<PaymentsEvents> = defineEvents({
  "payment.created": event<PaymentEventData>(),
  "payment.authorized": event<PaymentEventData>(),
  "payment.succeeded": event<PaymentEventData>(),
  "payment.failed": event<PaymentEventData>(),
  "payment.cancelled": event<PaymentEventData>(),
  "payment_refund.created": event<PaymentRefundEventData>(),
  "payment_refund.succeeded": event<PaymentRefundEventData>(),
  "payment_refund.failed": event<PaymentRefundEventData>(),
  "payment_dispute.created": event<PaymentDisputeEventData>(),
  "payment_dispute.updated": event<PaymentDisputeEventData>(),
  "payment_dispute.closed": event<PaymentDisputeEventData>(),
  "payment_account.created": event<PaymentAccountEventData>(),
  "payment_account.updated": event<PaymentAccountEventData>(),
  "payment_method.created": event<PaymentMethodEventData>(),
  "payment_method.deleted": event<PaymentMethodEventData>(),
  "payment_mandate.created": event<PaymentMandateEventData>(),
  "payment_mandate.activated": event<PaymentMandateEventData>(),
  "payment_mandate.revoked": event<PaymentMandateEventData>(),
  "payment_mandate.collected": event<PaymentMandateEventData>(),
  "payment_mandate.reversed": event<PaymentMandateEventData>(),
  "payment_payout.created": event<PaymentPayoutEventData>(),
  "payment_payout.updated": event<PaymentPayoutEventData>(),
  "payment_payout.paid": event<PaymentPayoutEventData>(),
  "payment_payout.failed": event<PaymentPayoutEventData>(),
  "payment_payout.cancelled": event<PaymentPayoutEventData>(),
  "payment.status_changed": event<StatusChangedEventData>(),
  "payment_refund.status_changed": event<StatusChangedEventData>(),
  "payment_dispute.status_changed": event<StatusChangedEventData>(),
  "payment_mandate.status_changed": event<StatusChangedEventData>(),
  "payment_payout.status_changed": event<StatusChangedEventData>(),
});
