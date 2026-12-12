import type { BlockOf } from "../define-block.ts";
import type { DocumentLifecycleEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { createDocumentLifecycle } from "./document-lifecycle.ts";
import { documentLifecycleEvents } from "./events.ts";
import { lifecycleDocumentListSurface } from "./lists.ts";

/** The `document-lifecycle` block's manifest (ADR 0029). */
export const documentLifecycleBlock: BlockOf<
  "document-lifecycle",
  typeof createDocumentLifecycle,
  DocumentLifecycleEvents
> = defineBlock({
  name: "document-lifecycle",
  sql: ["document-lifecycle"],
  events: documentLifecycleEvents,
  create: createDocumentLifecycle,
  category: "commerce",
  entities: {
    lifecycle_document: {
      ...lifecycleDocumentListSurface,
      mutability: "state-machine",
      idempotent: ["create"],
      emits: { create: true },
    },
  },
  concerns: ["lifecycle"],
  description:
    "Submit, cancel and amend for any record type: a submitted record is read-only for every role, a cancelled record is final, and an amended copy is a new draft linked to the original and named with -1, -2 after it. Invoices, quotes, timesheets and payroll runs have presets; app tables name their own frozen columns. Cancel fails while a live document was copied from the record.",
});
