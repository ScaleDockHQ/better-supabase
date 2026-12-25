import type {
  InvoiceEventData,
  StatusChangedEventData,
} from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The events of the `invoices` block: type to data. */
export type InvoicesEvents = {
  readonly "invoice.created": InvoiceEventData;
  readonly "invoice.updated": InvoiceEventData;
  readonly "invoice.deleted": InvoiceEventData;
  readonly "invoice.archived": InvoiceEventData;
  readonly "invoice.restored": InvoiceEventData;
  readonly "invoice.issued": InvoiceEventData;
  readonly "invoice.payment_recorded": InvoiceEventData;
  readonly "invoice.paid": InvoiceEventData;
  readonly "invoice.credited": InvoiceEventData;
  readonly "invoice.voided": InvoiceEventData;
  readonly "invoice.uncollected": InvoiceEventData;
  readonly "invoice.charged": InvoiceEventData;
  readonly "invoice.totals_corrected": InvoiceEventData;
  readonly "invoice.charge_removed": InvoiceEventData;
  readonly "invoice.payment_reversed": InvoiceEventData;
  readonly "invoice.match_checked": InvoiceEventData;
  readonly "invoice.credit_applied": InvoiceEventData;
  readonly "invoice.credit_released": InvoiceEventData;
  readonly "invoice.dunning_escalated": InvoiceEventData;
  readonly "invoice.dunning_paused": InvoiceEventData;
  readonly "invoice.collection_started": InvoiceEventData;
  readonly "invoice.reminder_sent": InvoiceEventData;
  readonly "invoice.allocated": InvoiceEventData;
  readonly "invoice.unallocated": InvoiceEventData;
  readonly "invoice.discount_applied": InvoiceEventData;
  readonly "purchase_invoice.submitted": InvoiceEventData;
  readonly "purchase_invoice.approved": InvoiceEventData;
  readonly "purchase_invoice.rejected": InvoiceEventData;
  readonly "purchase_invoice.withdrawn": InvoiceEventData;
  readonly "invoice.e_invoice_sent": InvoiceEventData;
  readonly "invoice.e_invoice_delivered": InvoiceEventData;
  readonly "invoice.e_invoice_rejected": InvoiceEventData;
  readonly "invoice.e_invoice_received": InvoiceEventData;
  readonly "invoice.e_invoice_approved": InvoiceEventData;
  readonly "invoice.e_invoice_responded": InvoiceEventData;
  readonly "invoice.status_changed": StatusChangedEventData;
};

/** The `invoices` block's event types, for its manifest and `onBlockEvent`. */
export const invoicesEvents: Events<InvoicesEvents> = defineEvents({
  "invoice.created": event<InvoiceEventData>({ public: true }),
  "invoice.updated": event<InvoiceEventData>(),
  "invoice.deleted": event<InvoiceEventData>(),
  "invoice.archived": event<InvoiceEventData>(),
  "invoice.restored": event<InvoiceEventData>(),
  "invoice.issued": event<InvoiceEventData>({ public: true }),
  "invoice.payment_recorded": event<InvoiceEventData>({ public: true }),
  "invoice.paid": event<InvoiceEventData>({ public: true }),
  "invoice.credited": event<InvoiceEventData>({ public: true }),
  "invoice.voided": event<InvoiceEventData>({ public: true }),
  "invoice.uncollected": event<InvoiceEventData>(),
  "invoice.charged": event<InvoiceEventData>(),
  "invoice.totals_corrected": event<InvoiceEventData>(),
  "invoice.charge_removed": event<InvoiceEventData>(),
  "invoice.payment_reversed": event<InvoiceEventData>(),
  "invoice.match_checked": event<InvoiceEventData>(),
  "invoice.credit_applied": event<InvoiceEventData>(),
  "invoice.credit_released": event<InvoiceEventData>(),
  "invoice.dunning_escalated": event<InvoiceEventData>(),
  "invoice.dunning_paused": event<InvoiceEventData>(),
  "invoice.collection_started": event<InvoiceEventData>(),
  "invoice.reminder_sent": event<InvoiceEventData>(),
  "invoice.allocated": event<InvoiceEventData>(),
  "invoice.unallocated": event<InvoiceEventData>(),
  "invoice.discount_applied": event<InvoiceEventData>(),
  "purchase_invoice.submitted": event<InvoiceEventData>(),
  "purchase_invoice.approved": event<InvoiceEventData>(),
  "purchase_invoice.rejected": event<InvoiceEventData>(),
  "purchase_invoice.withdrawn": event<InvoiceEventData>(),
  "invoice.e_invoice_sent": event<InvoiceEventData>(),
  "invoice.e_invoice_delivered": event<InvoiceEventData>(),
  "invoice.e_invoice_rejected": event<InvoiceEventData>(),
  "invoice.e_invoice_received": event<InvoiceEventData>(),
  "invoice.e_invoice_approved": event<InvoiceEventData>(),
  "invoice.e_invoice_responded": event<InvoiceEventData>(),
  "invoice.status_changed": event<StatusChangedEventData>(),
});
