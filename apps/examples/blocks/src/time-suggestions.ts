import type { ApprovedEntry } from "better-supabase/blocks/time-entries";

import {
  createTimeSuggestions,
  planningSource,
} from "better-supabase/blocks/time-entries";

/** Suggests planned work and hands approved entries to `save`. */
export function planningSuggestions(
  planned: Parameters<typeof planningSource>[0],
  save: (entry: ApprovedEntry) => Promise<void>,
) {
  return createTimeSuggestions({
    sources: [planningSource(planned)],
    write: save,
  });
}
