import type { StatusChangedEventData } from "../../core/block-events.ts";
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

/** `hours_card.debited` and `hours_card.credited`: entries moved on a card. */
export interface HoursCardEventData {
  readonly organizationId: string;
  readonly cardId: string;
  /** How many entries were debited or credited. */
  readonly entries: number;
}

/** `hours_approval.*`: a customer was asked for, or gave, an answer on hours. */
export interface HoursApprovalEventData {
  readonly organizationId: string;
  readonly approvalId: string;
  readonly subjectType?: string;
  readonly subjectId?: string;
}

/** The events of the `billable-time` block: type to data. */
export type BillableTimeEvents = {
  readonly "time_entry.invoiced": TimeInvoicedEventData;
  readonly "hours_card.debited": HoursCardEventData;
  readonly "hours_card.credited": HoursCardEventData;
  readonly "hours_approval.requested": HoursApprovalEventData;
  readonly "hours_approval.approved": HoursApprovalEventData;
  readonly "hours_approval.rejected": HoursApprovalEventData;
  readonly "billing_charge.approved": BillingChargeEventData;
  readonly "billing_charge.invoiced": BillingChargeEventData;
  readonly "billing_charge.status_changed": StatusChangedEventData;
  readonly "hours_approval.status_changed": StatusChangedEventData;
};

/** The `billable-time` block's event types, for its manifest and `onBlockEvent`. */
export const billableTimeEvents: Events<BillableTimeEvents> = defineEvents({
  "time_entry.invoiced": event<TimeInvoicedEventData>(),
  "hours_card.debited": event<HoursCardEventData>(),
  "hours_card.credited": event<HoursCardEventData>(),
  "hours_approval.requested": event<HoursApprovalEventData>(),
  "hours_approval.approved": event<HoursApprovalEventData>(),
  "hours_approval.rejected": event<HoursApprovalEventData>(),
  "billing_charge.approved": event<BillingChargeEventData>(),
  "billing_charge.invoiced": event<BillingChargeEventData>(),
  "billing_charge.status_changed": event<StatusChangedEventData>(),
  "hours_approval.status_changed": event<StatusChangedEventData>(),
});
