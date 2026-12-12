export {
  createDuplicates,
  type DuplicateCandidate,
  type DuplicateCandidatesOptions,
  type DuplicateCandidateStatus,
  type DuplicateMerge,
  type DuplicateMergesOptions,
  type Duplicates,
  type DuplicatesOptions,
  type DuplicatesPage,
  type ResolvedRecord,
  type ScanDuplicatesOptions,
} from "./duplicates.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
} from "../../core/block-transport.ts";

export type { BlockTransport } from "../../core/block-transport.ts";

export { duplicatesBlock } from "./manifest.ts";

export { duplicatesEvents } from "./events.ts";

export type {
  DuplicateCandidateRejectedEventData,
  DuplicateMergeCreatedEventData,
  DuplicatesEvents,
  SubjectMergedEventData,
} from "./events.ts";
