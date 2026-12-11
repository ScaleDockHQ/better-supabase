import type { BlockOf } from "../define-block.ts";
import type { DuplicatesEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { createDuplicates } from "./duplicates.ts";
import { duplicatesEvents } from "./events.ts";

/** The `duplicates` block's manifest (ADR 0029). */
export const duplicatesBlock: BlockOf<
  "duplicates",
  typeof createDuplicates,
  DuplicatesEvents
> = defineBlock({
  name: "duplicates",
  sql: ["duplicates"],
  events: duplicatesEvents,
  create: createDuplicates,
  category: "database",
  entities: {
    duplicate_candidate: {
      mutability: "state-machine",
      emits: { update: true },
    },
    duplicate_merge: { mutability: "read-only" },
  },
  concerns: ["lifecycle"],
  description:
    "Duplicate detection and merge across record types: matching rules per type on normalized email, phone, identifier and name, a queue of candidate pairs, and a merge that moves every reference to the survivor, keeps an audit record and leaves a redirect from the merged id.",
});
