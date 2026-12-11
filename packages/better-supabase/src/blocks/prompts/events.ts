import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The data of `prompt_label.changed`: a label moved to another version. */
export interface PromptLabelChangedData {
  readonly organizationId: string | null;
  /** The prompt name. */
  readonly name: string;
  readonly label: string;
  /** The version the label points at now. */
  readonly version: number;
  /** The version it pointed at before; `null` for a new label. */
  readonly previousVersion: number | null;
  /** The user the call acted for, or `null` when the caller named none. */
  readonly actorId: string | null;
}

/** The events of the `prompts` block: type to data. */
export type PromptsEvents = {
  readonly "prompt_label.changed": PromptLabelChangedData;
};

/** The `prompts` block's event types, for its manifest and `onBlockEvent`. */
export const promptsEvents: Events<PromptsEvents> = defineEvents({
  "prompt_label.changed": event<PromptLabelChangedData>(),
});
