import type { StatusChangedEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** Outbox events the `usage` block records. */
export type UsageEvents = {
  readonly "usage_lease.status_changed": StatusChangedEventData;
};

/** Outbox events the `usage` block records. */
export const usageEvents: Events<UsageEvents> = defineEvents({
  "usage_lease.status_changed": event<StatusChangedEventData>(),
});
