import type { PartnerEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The events of the `partners` block: type to data. */
export type PartnersEvents = {
  readonly "partner.assigned": PartnerEventData;
  readonly "partner.detached": PartnerEventData;
  readonly "partner.disabled": PartnerEventData;
  readonly "partner.member_added": PartnerEventData;
  readonly "partner.member_role_changed": PartnerEventData;
  readonly "partner.member_removed": PartnerEventData;
  readonly "partner.tenant_created": PartnerEventData;
};

/** The `partners` block's event types, for its manifest and `onBlockEvent`. */
export const partnersEvents: Events<PartnersEvents> = defineEvents({
  "partner.assigned": event<PartnerEventData>(),
  "partner.detached": event<PartnerEventData>(),
  "partner.disabled": event<PartnerEventData>(),
  "partner.member_added": event<PartnerEventData>(),
  "partner.member_role_changed": event<PartnerEventData>(),
  "partner.member_removed": event<PartnerEventData>(),
  "partner.tenant_created": event<PartnerEventData>(),
});
