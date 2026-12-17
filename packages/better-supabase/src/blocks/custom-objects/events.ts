import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/**
 * What every `custom_object.*` event carries. A change to one of the object's
 * fields is a change to the object, so it records `custom_object.updated` with
 * the new `version`.
 */
export interface CustomObjectEventData {
  readonly organizationId: string;
  readonly id: string;
  /** The object's key, such as `horse`. */
  readonly key: string;
  /** The definition version, raised by every change to the object or a field. */
  readonly version: number;
}

/** What every `custom_object_record.*` event carries. */
export interface CustomObjectRecordEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly objectId: string;
  readonly objectKey: string;
}

/** The events of the `custom-objects` block: type to data. */
export type CustomObjectsEvents = {
  readonly "custom_object.created": CustomObjectEventData;
  readonly "custom_object.updated": CustomObjectEventData;
  readonly "custom_object.archived": CustomObjectEventData;
  readonly "custom_object.restored": CustomObjectEventData;
  readonly "custom_object_record.created": CustomObjectRecordEventData;
  readonly "custom_object_record.updated": CustomObjectRecordEventData;
  readonly "custom_object_record.deleted": CustomObjectRecordEventData;
};

/**
 * The `custom-objects` block's event types, for its manifest and
 * `onBlockEvent`.
 */
export const customObjectsEvents: Events<CustomObjectsEvents> = defineEvents({
  "custom_object.created": event<CustomObjectEventData>(),
  "custom_object.updated": event<CustomObjectEventData>(),
  "custom_object.archived": event<CustomObjectEventData>(),
  "custom_object.restored": event<CustomObjectEventData>(),
  "custom_object_record.created": event<CustomObjectRecordEventData>(),
  "custom_object_record.updated": event<CustomObjectRecordEventData>(),
  "custom_object_record.deleted": event<CustomObjectRecordEventData>(),
});
