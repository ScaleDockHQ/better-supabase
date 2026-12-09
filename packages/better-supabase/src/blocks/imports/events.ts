import type { SaasEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The events of the `imports` block: type to data. */
export type ImportsEvents = {
  readonly "import.completed": SaasEventData;
  readonly "import.failed": SaasEventData;
  /** One per entity of a run, with its counts. */
  readonly "import.entity_completed": SaasEventData;
  /** A tenant's stored mapping of a source was saved for the first time. */
  readonly "import_mapping.created": SaasEventData;
  /** A stored mapping was saved again; `version` is the new version. */
  readonly "import_mapping.updated": SaasEventData;
  readonly "import_mapping.deleted": SaasEventData;
};

/** The `imports` block's event types, for its manifest and `onBlockEvent`. */
export const importsEvents: Events<ImportsEvents> = defineEvents({
  "import.completed": event<SaasEventData>(),
  "import.failed": event<SaasEventData>(),
  "import.entity_completed": event<SaasEventData>(),
  "import_mapping.created": event<SaasEventData>(),
  "import_mapping.updated": event<SaasEventData>(),
  "import_mapping.deleted": event<SaasEventData>(),
});
