import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** `record_share.created` and `record_share.revoked`. */
export interface RecordShareEventData {
  readonly organizationId: string;
  /** The share. */
  readonly id: string;
  /** The shared record's subject type, such as `task`. */
  readonly subjectType: string;
  readonly subjectId: string;
  /** The member the record is shared with. */
  readonly userId: string;
  readonly level: "read" | "write";
  /** ISO timestamp, or `null` for a share that does not expire. */
  readonly expiresAt: string | null;
}

/** The events of the `permissions` block: type to data. */
export type RecordSharesEvents = {
  readonly "record_share.created": RecordShareEventData;
  readonly "record_share.revoked": RecordShareEventData;
};

/** The `permissions` block's event types, for its manifest and `onBlockEvent`. */
export const permissionsEvents: Events<RecordSharesEvents> = defineEvents({
  "record_share.created": event<RecordShareEventData>(),
  "record_share.revoked": event<RecordShareEventData>(),
});
