import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** `time_entry.invoiced`: unbilled time became a draft invoice. */
export interface TimeInvoicedEventData {
  readonly organizationId: string;
  readonly invoiceId: string;
  /** The time entries the invoice billed. */
  readonly entryIds: readonly string[];
  readonly currency: string;
  /** The invoice's lines before discounts and tax, in minor units as text. */
  readonly total: string;
}

/** `billing_charge.approved` and `billing_charge.invoiced`: a charge moved on. */
export interface BillingChargeEventData {
  readonly organizationId: string;
  readonly chargeId: string;
  readonly ruleId: string;
  readonly subjectType?: string;
  readonly subjectId?: string;
  /** Minor units as text. */
  readonly amount: string;
  readonly currency: string;
  /** Set on `billing_charge.invoiced`. */
  readonly invoiceId?: string;
}

/** The events of the `billable-time` block: type to data. */
export type BillableTimeEvents = {
  readonly "time_entry.invoiced": TimeInvoicedEventData;
  readonly "billing_charge.approved": BillingChargeEventData;
  readonly "billing_charge.invoiced": BillingChargeEventData;
};

/** The `billable-time` block's event types, for its manifest and `onBlockEvent`. */
export const billableTimeEvents: Events<BillableTimeEvents> = defineEvents({
  "time_entry.invoiced": event<TimeInvoicedEventData>(),
  "billing_charge.approved": event<BillingChargeEventData>(),
  "billing_charge.invoiced": event<BillingChargeEventData>(),
});
