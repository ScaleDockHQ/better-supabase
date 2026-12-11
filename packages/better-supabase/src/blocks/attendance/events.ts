import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** An attendance record as its events carry it. */
export interface AttendanceEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly userId: string;
  /** An ISO timestamp. */
  readonly clockIn: string;
  /** An ISO timestamp; null while the person is still clocked in. */
  readonly clockOut: string | null;
  readonly source: "web" | "mobile" | "kiosk" | "manual";
}

/** The events of the `attendance` block: type to data. */
export type AttendanceEvents = {
  readonly "attendance.started": AttendanceEventData;
  readonly "attendance.ended": AttendanceEventData;
  readonly "attendance.corrected": AttendanceEventData;
};

/** The `attendance` block's event types, for its manifest and `onBlockEvent`. */
export const attendanceEvents: Events<AttendanceEvents> = defineEvents({
  "attendance.started": event<AttendanceEventData>(),
  "attendance.ended": event<AttendanceEventData>(),
  "attendance.corrected": event<AttendanceEventData>(),
});
