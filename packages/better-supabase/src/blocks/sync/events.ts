import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A sync connection as its events carry it. */
export interface SyncConnectionEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly provider: string;
  readonly name: string;
  readonly status: "active" | "paused" | "needs_auth" | "disabled";
}

/** The data of `sync_connection.deleted`. */
export interface SyncConnectionDeletedEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly provider: string;
}

/** A record's sync state as its events carry it. */
export interface SyncStateEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly connectionId: string;
  readonly entity: string;
  readonly localId: string;
}

/** The data of `sync_state.synced`. */
export interface SyncStateSyncedEventData extends SyncStateEventData {
  readonly remoteId: string;
}

/** The data of `sync_state.failed` and `sync_state.conflicted`. */
export interface SyncStateFailedEventData extends SyncStateEventData {
  readonly code: string | null;
  readonly error: string | null;
}

/** The events of the `sync` block: type to data. */
export type SyncEvents = {
  readonly "sync_connection.created": SyncConnectionEventData;
  readonly "sync_connection.updated": SyncConnectionEventData;
  readonly "sync_connection.deleted": SyncConnectionDeletedEventData;
  readonly "sync_state.synced": SyncStateSyncedEventData;
  readonly "sync_state.failed": SyncStateFailedEventData;
  readonly "sync_state.conflicted": SyncStateFailedEventData;
};

/** The `sync` block's event types, for its manifest and `onBlockEvent`. */
export const syncEvents: Events<SyncEvents> = defineEvents({
  "sync_connection.created": event<SyncConnectionEventData>(),
  "sync_connection.updated": event<SyncConnectionEventData>(),
  "sync_connection.deleted": event<SyncConnectionDeletedEventData>(),
  "sync_state.synced": event<SyncStateSyncedEventData>(),
  "sync_state.failed": event<SyncStateFailedEventData>(),
  "sync_state.conflicted": event<SyncStateFailedEventData>(),
});
