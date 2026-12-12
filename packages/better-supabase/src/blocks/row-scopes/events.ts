import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** What every `row_scope.*` event carries. */
export interface RowScopeEventData {
  readonly organizationId: string;
  readonly rowScopeId: string;
  readonly userId: string;
  readonly kind: string;
  /** The assigned value, `null` for an owner scope. */
  readonly valueId: string | null;
}

/** The events of the `row-scopes` block: type to data. */
export type RowScopesEvents = {
  readonly "row_scope.created": RowScopeEventData;
  readonly "row_scope.updated": RowScopeEventData;
  readonly "row_scope.deleted": RowScopeEventData;
};

/** The `row-scopes` block's event types, for its manifest and `onBlockEvent`. */
export const rowScopesEvents: Events<RowScopesEvents> = defineEvents({
  "row_scope.created": event<RowScopeEventData>(),
  "row_scope.updated": event<RowScopeEventData>(),
  "row_scope.deleted": event<RowScopeEventData>(),
});
