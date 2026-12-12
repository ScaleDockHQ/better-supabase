import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A connection as its events carry it. */
export interface ConnectionEventData {
  readonly organizationId: string;
  readonly connectionId: string;
  readonly provider: string;
  readonly accountId: string;
  /** The member who connected their own account; null for a tenant-wide one. */
  readonly userId: string | null;
  readonly status: "active" | "reauthorize" | "disabled";
}

/** The events of the `connections` block: type to data. */
export type ConnectionsEvents = {
  readonly "connection.created": ConnectionEventData;
  readonly "connection.updated": ConnectionEventData;
  readonly "connection.deleted": ConnectionEventData;
};

/** The `connections` block's event types, for its manifest and `onBlockEvent`. */
export const connectionsEvents: Events<ConnectionsEvents> = defineEvents({
  "connection.created": event<ConnectionEventData>(),
  "connection.updated": event<ConnectionEventData>(),
  "connection.deleted": event<ConnectionEventData>(),
});
