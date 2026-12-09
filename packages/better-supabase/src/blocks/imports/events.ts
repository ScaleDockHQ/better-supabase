import type { SaasEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The events of the `imports` block: type to data. */
export type ImportsEvents = {
  readonly "import.completed": SaasEventData;
  readonly "import.failed": SaasEventData;
  /** One per entity of a run, with its counts. */
  readonly "import.entity_completed": SaasEventData;
  /**
   * Audit entries of `pulls: "cursor"`: a pull failed, recovered or was
   * deleted. `name` is the source, `id` the connection key and `error` the
   * failure's message.
   */
  readonly "import_pull.failed": SaasEventData;
  readonly "import_pull.recovered": SaasEventData;
  readonly "import_pull.deleted": SaasEventData;
};

/** The `imports` block's event types, for its manifest and `onBlockEvent`. */
export const importsEvents: Events<ImportsEvents> = defineEvents({
  "import.completed": event<SaasEventData>(),
  "import.failed": event<SaasEventData>(),
  "import.entity_completed": event<SaasEventData>(),
  "import_pull.failed": event<SaasEventData>(),
  "import_pull.recovered": event<SaasEventData>(),
  "import_pull.deleted": event<SaasEventData>(),
});
