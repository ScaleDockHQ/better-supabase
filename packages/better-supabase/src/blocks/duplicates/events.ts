import type { SubjectEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/**
 * `duplicate_candidate.rejected`: someone decided a candidate pair is not a
 * duplicate. `subjectId` is the pair's first record, `otherId` the second.
 */
export interface DuplicateCandidateRejectedEventData extends SubjectEventData {
  readonly organizationId: string;
  readonly candidateId: string;
  readonly otherId: string;
}

/**
 * `duplicate_merge.created`: the audit row of a merge was written. It carries
 * the same data as `subject.merged`, which names the record that changed.
 */
export interface DuplicateMergeCreatedEventData extends SubjectEventData {
  readonly organizationId: string;
  readonly mergedId: string;
  readonly mergeId: string;
}

/**
 * `subject.merged`: a record was folded into another. `subjectId` is the
 * survivor, `mergedId` the record that no longer stands on its own, and
 * `mergeId` the audit row that redirects it.
 */
export interface SubjectMergedEventData extends SubjectEventData {
  readonly organizationId: string;
  readonly mergedId: string;
  readonly mergeId: string;
}

/** The events of the `duplicates` block: type to data. */
export type DuplicatesEvents = {
  readonly "duplicate_candidate.rejected": DuplicateCandidateRejectedEventData;
  readonly "duplicate_merge.created": DuplicateMergeCreatedEventData;
  readonly "subject.merged": SubjectMergedEventData;
};

/** The `duplicates` block's event types, for its manifest and `onBlockEvent`. */
export const duplicatesEvents: Events<DuplicatesEvents> = defineEvents({
  "duplicate_candidate.rejected": event<DuplicateCandidateRejectedEventData>(),
  "duplicate_merge.created": event<DuplicateMergeCreatedEventData>(),
  "subject.merged": event<SubjectMergedEventData>(),
});
