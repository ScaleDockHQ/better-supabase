import type { SaasEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The data of `saved_view.published` and `saved_view.unpublished`. */
export interface PublishedViewEventData extends SaasEventData {
  readonly toolName?: string;
}

/** The data of `saved_view.queried`: one read of a published view. */
export interface PublishedViewRunEventData extends SaasEventData {
  readonly toolName?: string;
  readonly rows?: number;
  /** `api`, `csv`, `odata` or `mcp`. */
  readonly channel?: string;
}

/** The events of the `saved-views` block: type to data. */
export type SavedViewsEvents = {
  readonly "saved_view.created": SaasEventData;
  readonly "saved_view.updated": SaasEventData;
  readonly "saved_view.deleted": SaasEventData;
  readonly "saved_view.published": PublishedViewEventData;
  readonly "saved_view.unpublished": PublishedViewEventData;
  /** Written to the audit log only, once per read of a published view. */
  readonly "saved_view.queried": PublishedViewRunEventData;
};

/** The `saved-views` block's event types, for its manifest and `onBlockEvent`. */
export const savedViewsEvents: Events<SavedViewsEvents> = defineEvents({
  "saved_view.created": event<SaasEventData>(),
  "saved_view.updated": event<SaasEventData>(),
  "saved_view.deleted": event<SaasEventData>(),
  "saved_view.published": event<PublishedViewEventData>(),
  "saved_view.unpublished": event<PublishedViewEventData>(),
  "saved_view.queried": event<PublishedViewRunEventData>(),
});
