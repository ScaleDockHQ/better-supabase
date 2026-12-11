import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** What `letterhead.created` and `letterhead.updated` carry. */
export interface LetterheadEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly legalEntityId: string | null;
  readonly name: string;
  readonly version: number;
}

/** What `print_format.created` and `print_format.updated` carry. */
export interface PrintFormatEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly legalEntityId: string | null;
  readonly documentType: string;
  readonly locale: string | null;
  readonly version: number;
}

/** What `printed_document.created` carries. */
export interface PrintedDocumentEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly documentType: string;
  readonly documentId: string;
  readonly formatVersion: number;
  /** The SHA-256 of the PDF, in hex. */
  readonly pdfHash: string;
}

/** The events of the `print-formats` block: type to data. */
export type PrintFormatsEvents = {
  readonly "letterhead.created": LetterheadEventData;
  readonly "letterhead.updated": LetterheadEventData;
  readonly "print_format.created": PrintFormatEventData;
  readonly "print_format.updated": PrintFormatEventData;
  readonly "printed_document.created": PrintedDocumentEventData;
};

/** The `print-formats` block's event types, for its manifest and `onBlockEvent`. */
export const printFormatsEvents: Events<PrintFormatsEvents> = defineEvents({
  "letterhead.created": event<LetterheadEventData>(),
  "letterhead.updated": event<LetterheadEventData>(),
  "print_format.created": event<PrintFormatEventData>(),
  "print_format.updated": event<PrintFormatEventData>(),
  "printed_document.created": event<PrintedDocumentEventData>(),
});
