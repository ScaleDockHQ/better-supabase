import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** Event payload for `owner_statement.created`, `.approved` and `.paid`. */
export interface OwnerStatementEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly ownerType: string;
  readonly ownerId: string;
  readonly periodStart: string;
  readonly periodEnd: string;
  readonly netAmount: string;
  readonly currency: string;
}

/** The events of the `owner-statements` block: type to data. */
export type OwnerStatementsEvents = {
  readonly "owner_statement.created": OwnerStatementEventData;
  readonly "owner_statement.approved": OwnerStatementEventData;
  readonly "owner_statement.paid": OwnerStatementEventData;
};

/**
 * The `owner-statements` block's event types, for its manifest and
 * `onBlockEvent`.
 */
export const ownerStatementsEvents: Events<OwnerStatementsEvents> =
  defineEvents({
    "owner_statement.created": event<OwnerStatementEventData>(),
    "owner_statement.approved": event<OwnerStatementEventData>(),
    "owner_statement.paid": event<OwnerStatementEventData>(),
  });
