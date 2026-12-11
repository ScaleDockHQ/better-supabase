import type { BlockOf } from "../define-block.ts";
import type { DocumentLinksEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { createDocumentLinks } from "./document-links.ts";
import { documentLinksEvents } from "./events.ts";
import { documentLinkListSurface } from "./lists.ts";

/** The `document-links` block's manifest (ADR 0029). */
export const documentLinksBlock: BlockOf<
  "document-links",
  typeof createDocumentLinks,
  DocumentLinksEvents
> = defineBlock({
  name: "document-links",
  sql: ["document-links"],
  events: documentLinksEvents,
  create: createDocumentLinks,
  category: "commerce",
  entities: {
    document_link: {
      ...documentLinkListSurface,
      mutability: "append-only",
      idempotent: ["create"],
      emits: { create: true },
    },
    document_closure: {
      mutability: "state-machine",
      idempotent: ["create"],
      emits: { create: true },
    },
  },
  concerns: ["lifecycle"],
  description:
    "Links between documents with the open quantity of every source line: copy a quote to an order, an order to a delivery or an invoice in parts, refuse a copy that takes more than a line has left, hand the quantity back when the copy is cancelled, refuse to cancel a document while a live copy of it exists, and close a document without a ledger or stock effect instead of cancelling it. A document pending approval can't be copied, closed or cancelled.",
});
