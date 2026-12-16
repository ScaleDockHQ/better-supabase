import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A document link as its events carry it. */
export interface DocumentLinkEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly sourceType: string;
  readonly sourceId: string;
  /** The source line; null for a link between headers. */
  readonly sourceLineId: string | null;
  readonly targetType: string;
  readonly targetId: string;
  readonly targetLineId: string | null;
  /** The quantity the link takes from the source line, as text. */
  readonly quantity: string | null;
  /** An amount in minor units, as text. */
  readonly amount: string | null;
  /** `copy` holds the source document, `lineage` only says where it came from. */
  readonly kind: "copy" | "lineage";
}

/** What `document_closure.closed` and `document_closure.reopened` carry. */
export interface DocumentClosureEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly documentType: string;
  readonly documentId: string;
  readonly reason: string | null;
}

/** The events of the `document-links` block: type to data. */
export type DocumentLinksEvents = {
  readonly "document_link.created": DocumentLinkEventData;
  readonly "document_link.released": DocumentLinkEventData;
  readonly "document_closure.closed": DocumentClosureEventData;
  readonly "document_closure.reopened": DocumentClosureEventData;
};

/**
 * The `document-links` block's event types, for its manifest and
 * `onBlockEvent`.
 */
export const documentLinksEvents: Events<DocumentLinksEvents> = defineEvents({
  "document_link.created": event<DocumentLinkEventData>(),
  "document_link.released": event<DocumentLinkEventData>(),
  "document_closure.closed": event<DocumentClosureEventData>(),
  "document_closure.reopened": event<DocumentClosureEventData>(),
});
