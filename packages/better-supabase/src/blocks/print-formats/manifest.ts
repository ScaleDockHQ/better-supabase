import type { BlockOf } from "../define-block.ts";
import type { PrintFormatsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { printFormatsEvents } from "./events.ts";
import { createPrintFormats } from "./print-formats.ts";

/** The `print-formats` block's manifest (ADR 0029). */
export const printFormatsBlock: BlockOf<
  "print-formats",
  typeof createPrintFormats,
  PrintFormatsEvents
> = defineBlock({
  name: "print-formats",
  sql: ["print-formats"],
  events: printFormatsEvents,
  create: createPrintFormats,
  category: "commerce",
  entities: {
    letterhead: {
      mutability: "editable",
      expectedVersion: true,
      idempotent: ["create"],
      emits: { create: true, update: true },
    },
    print_format: {
      mutability: "editable",
      expectedVersion: true,
      idempotent: ["create"],
      emits: { create: true, update: true },
    },
    printed_document: {
      mutability: "append-only",
      idempotent: ["create"],
      emits: { create: true },
    },
  },
  concerns: ["lifecycle"],
  description:
    "A letterhead per legal entity, a print format per document type, entity and locale with paper, margins and CSS, and a PDF print engine behind a renderer port (a headless browser, React PDF or a PDF service). Every PDF is recorded with the format and letterhead as they were and the SHA-256 of its HTML and file, so editing a letterhead never changes a document that was already issued.",
});
