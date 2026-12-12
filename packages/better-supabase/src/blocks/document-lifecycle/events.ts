import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A document's lifecycle row as its events carry it. */
export interface LifecycleDocumentEventData {
  readonly organizationId: string;
  /** The lifecycle row's id. */
  readonly id: string;
  /** The record type, such as `invoice`. */
  readonly documentType: string;
  /** The id of the record itself. */
  readonly documentId: string;
  /** The record's number, or the original's with `-1`, `-2` and so on. */
  readonly name: string | null;
  /** 0 draft, 1 submitted, 2 cancelled. */
  readonly docstatus: 0 | 1 | 2;
  /** The cancelled document this one amends; null for an original. */
  readonly amendedFrom: string | null;
}

/** The events of the `document-lifecycle` block: type to data. */
export type DocumentLifecycleEvents = {
  readonly "lifecycle_document.submitted": LifecycleDocumentEventData;
  readonly "lifecycle_document.cancelled": LifecycleDocumentEventData;
  readonly "lifecycle_document.amended": LifecycleDocumentEventData;
};

/**
 * The `document-lifecycle` block's event types, for its manifest and
 * `onBlockEvent`.
 */
export const documentLifecycleEvents: Events<DocumentLifecycleEvents> =
  defineEvents({
    "lifecycle_document.submitted": event<LifecycleDocumentEventData>(),
    "lifecycle_document.cancelled": event<LifecycleDocumentEventData>(),
    "lifecycle_document.amended": event<LifecycleDocumentEventData>(),
  });
