import type { DealEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The events of the `deals` block: type to data. */
export type DealsEvents = {
  readonly "deal.created": DealEventData;
  readonly "deal.updated": DealEventData;
  readonly "deal.closed": DealEventData;
  readonly "deal.reopened": DealEventData;
  readonly "deal.archived": DealEventData;
  readonly "deal.restored": DealEventData;
  readonly "deal.purged": DealEventData;
  /** @deprecated Listen for `deal.purged`; the alias records both. */
  readonly "deal.deleted": DealEventData;
};

/** The `deals` block's event types, for its manifest and `onBlockEvent`. */
export const dealsEvents: Events<DealsEvents> = defineEvents({
  "deal.created": event<DealEventData>(),
  "deal.updated": event<DealEventData>(),
  "deal.closed": event<DealEventData>(),
  "deal.reopened": event<DealEventData>(),
  "deal.archived": event<DealEventData>(),
  "deal.restored": event<DealEventData>(),
  "deal.purged": event<DealEventData>(),
  "deal.deleted": event<DealEventData>(),
});
