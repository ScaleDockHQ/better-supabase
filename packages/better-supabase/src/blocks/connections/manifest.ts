import type { BlockOf } from "../define-block.ts";
import type { ConnectionsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { createConnections } from "./connections.ts";
import { connectionsEvents } from "./events.ts";

/** The `connections` block's manifest (ADR 0029). */
export const connectionsBlock: BlockOf<
  "connections",
  typeof createConnections,
  ConnectionsEvents
> = defineBlock({
  name: "connections",
  sql: ["connections"],
  events: connectionsEvents,
  create: createConnections,
  category: "automation",
  entities: {
    connection: {
      mutability: "editable",
      emits: { create: true, update: true, delete: true },
      expectedVersion: true,
      idempotent: ["create"],
      permissions: { read: "connections.read", manage: "connections.manage" },
    },
  },
  concerns: ["lifecycle"],
  description:
    "Accounts at external providers per tenant or member with the token behind a credential_ref and a refresh lease, sync state per resource with a cursor, full resync, health and backoff, and a map from external ids to local records; ships an inbound Google Calendar sync for the calendar block.",
});
