import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A subscription as its events carry it. */
export interface SubscriptionEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly planId: string;
  readonly partyType: string;
  readonly partyId: string;
  readonly status: "draft" | "active" | "paused" | "closed";
  readonly currency: string;
  /** Whether a failed charge stopped the billing run for it. */
  readonly inException: boolean;
}

/** `subscription.invoiced`: a period billed through the invoices block. */
export interface SubscriptionInvoicedEventData {
  readonly organizationId: string;
  /** The subscription. */
  readonly id: string;
  readonly periodId: string;
  /** ISO dates: the period is `[periodStart, periodEnd)`. */
  readonly periodStart: string;
  readonly periodEnd: string;
  readonly invoiceId: string | null;
  /** Minor units, as text. */
  readonly amount: string;
  readonly currency: string;
}

/** `subscription.charged` and `subscription.charge_failed`. */
export interface SubscriptionChargeEventData {
  readonly organizationId: string;
  /** The subscription. */
  readonly id: string;
  readonly periodId: string;
  readonly invoiceId: string | null;
  readonly amount: string;
  readonly currency: string;
  /** Which try this was, counting from 1. */
  readonly attempt: number;
  /** The shared failure reason; null on a success. */
  readonly reason: string | null;
  /** ISO timestamp of the next try; null when none is left. */
  readonly nextAttemptAt: string | null;
}

/**
 * `subscription.changed`, `subscription.expanded` and
 * `subscription.end_scheduled`.
 */
export interface SubscriptionChangeEventData {
  readonly organizationId: string;
  /** The subscription. */
  readonly id: string;
  readonly changeId: string;
  readonly kind: string;
  /** An ISO date. */
  readonly effectiveOn: string;
  /** Minor units charged at once, as text; zero when nothing was. */
  readonly amount: string;
  readonly currency: string;
}

/** A plan as its events carry it. */
export interface SubscriptionPlanEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly code: string;
  readonly intervalUnit: "week" | "month" | "year";
  readonly intervalCount: number;
  readonly billingMode: "prepaid" | "postpaid";
  readonly currency: string;
  readonly price: string;
  readonly active: boolean;
}

/** The events of the `subscriptions` block: type to data. */
export type SubscriptionsEvents = {
  readonly "subscription.created": SubscriptionEventData;
  readonly "subscription.activated": SubscriptionEventData;
  readonly "subscription.paused": SubscriptionEventData;
  readonly "subscription.resumed": SubscriptionEventData;
  readonly "subscription.renewed": SubscriptionEventData;
  readonly "subscription.closed": SubscriptionEventData;
  readonly "subscription.exception_cleared": SubscriptionEventData;
  readonly "subscription.access_granted": SubscriptionEventData;
  readonly "subscription.access_revoked": SubscriptionEventData;
  readonly "subscription.invoiced": SubscriptionInvoicedEventData;
  readonly "subscription.charged": SubscriptionChargeEventData;
  readonly "subscription.charge_failed": SubscriptionChargeEventData;
  readonly "subscription.changed": SubscriptionChangeEventData;
  readonly "subscription.expanded": SubscriptionChangeEventData;
  readonly "subscription.end_scheduled": SubscriptionChangeEventData;
  readonly "subscription_plan.created": SubscriptionPlanEventData;
  readonly "subscription_plan.updated": SubscriptionPlanEventData;
};

/** The `subscriptions` block's event types, for its manifest and `onBlockEvent`. */
export const subscriptionsEvents: Events<SubscriptionsEvents> = defineEvents({
  "subscription.created": event<SubscriptionEventData>(),
  "subscription.activated": event<SubscriptionEventData>(),
  "subscription.paused": event<SubscriptionEventData>(),
  "subscription.resumed": event<SubscriptionEventData>(),
  "subscription.renewed": event<SubscriptionEventData>(),
  "subscription.closed": event<SubscriptionEventData>(),
  "subscription.exception_cleared": event<SubscriptionEventData>(),
  "subscription.access_granted": event<SubscriptionEventData>(),
  "subscription.access_revoked": event<SubscriptionEventData>(),
  "subscription.invoiced": event<SubscriptionInvoicedEventData>(),
  "subscription.charged": event<SubscriptionChargeEventData>(),
  "subscription.charge_failed": event<SubscriptionChargeEventData>(),
  "subscription.changed": event<SubscriptionChangeEventData>(),
  "subscription.expanded": event<SubscriptionChangeEventData>(),
  "subscription.end_scheduled": event<SubscriptionChangeEventData>(),
  "subscription_plan.created": event<SubscriptionPlanEventData>(),
  "subscription_plan.updated": event<SubscriptionPlanEventData>(),
});
