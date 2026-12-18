import type {
  CommerceEventData,
  CommerceSubjectEventData,
  StatusChangedEventData,
} from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The events of the `inventory` block: type to data. */
export type InventoryEvents = {
  readonly "stock.adjusted": CommerceEventData;
  readonly "stock.reorder_point_reached": CommerceSubjectEventData;
  readonly "reservation.created": CommerceEventData;
  readonly "reservation.committed": CommerceEventData;
  readonly "reservation.released": CommerceEventData;
  readonly "allocation.created": CommerceEventData;
  readonly "allocation.filled": CommerceEventData;
  readonly "allocation.released": CommerceEventData;
  readonly "allocation.transferred": CommerceEventData;
  readonly "transfer.shipped": CommerceEventData;
  readonly "transfer.received": CommerceEventData;
  readonly "transfer.cancelled": CommerceEventData;
  readonly "purchase_order.created": CommerceEventData;
  readonly "purchase_order.updated": CommerceEventData;
  readonly "purchase_order.placed": CommerceEventData;
  readonly "purchase_order.received": CommerceEventData;
  readonly "purchase_order.returned": CommerceEventData;
  readonly "purchase_order.cancelled": CommerceEventData;
  readonly "purchase_order.closed": CommerceEventData;
  readonly "purchase_order.line_cancelled": CommerceEventData;
  readonly "purchase_requisition.created": CommerceEventData;
  readonly "purchase_requisition.approved": CommerceEventData;
  readonly "inventory_receipt.created": CommerceEventData;
  readonly "purchase_order.status_changed": StatusChangedEventData;
  readonly "purchase_requisition.status_changed": StatusChangedEventData;
  readonly "transfer.status_changed": StatusChangedEventData;
  readonly "stock_count.status_changed": StatusChangedEventData;
};

/** The `inventory` block's event types, for its manifest and `onBlockEvent`. */
export const inventoryEvents: Events<InventoryEvents> = defineEvents({
  "stock.adjusted": event<CommerceEventData>(),
  "stock.reorder_point_reached": event<CommerceSubjectEventData>(),
  "reservation.created": event<CommerceEventData>(),
  "reservation.committed": event<CommerceEventData>(),
  "reservation.released": event<CommerceEventData>(),
  "allocation.created": event<CommerceEventData>(),
  "allocation.filled": event<CommerceEventData>(),
  "allocation.released": event<CommerceEventData>(),
  "allocation.transferred": event<CommerceEventData>(),
  "transfer.shipped": event<CommerceEventData>(),
  "transfer.received": event<CommerceEventData>(),
  "transfer.cancelled": event<CommerceEventData>(),
  "purchase_order.created": event<CommerceEventData>(),
  "purchase_order.updated": event<CommerceEventData>(),
  "purchase_order.placed": event<CommerceEventData>(),
  "purchase_order.received": event<CommerceEventData>(),
  "purchase_order.returned": event<CommerceEventData>(),
  "purchase_order.cancelled": event<CommerceEventData>(),
  "purchase_order.closed": event<CommerceEventData>(),
  "purchase_order.line_cancelled": event<CommerceEventData>(),
  "purchase_requisition.created": event<CommerceEventData>(),
  "purchase_requisition.approved": event<CommerceEventData>(),
  "inventory_receipt.created": event<CommerceEventData>(),
  "purchase_order.status_changed": event<StatusChangedEventData>(),
  "purchase_requisition.status_changed": event<StatusChangedEventData>(),
  "transfer.status_changed": event<StatusChangedEventData>(),
  "stock_count.status_changed": event<StatusChangedEventData>(),
});
