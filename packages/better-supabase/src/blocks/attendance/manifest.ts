import type { BlockOf } from "../define-block.ts";
import type { AttendanceEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { createAttendance } from "./attendance.ts";
import { attendanceEvents } from "./events.ts";
import { clockInInputSchema } from "./schemas.ts";

/** The `attendance` block's manifest (ADR 0029). */
export const attendanceBlock: BlockOf<
  "attendance",
  typeof createAttendance,
  AttendanceEvents
> = defineBlock({
  name: "attendance",
  sql: ["attendance"],
  events: attendanceEvents,
  schemas: { attendance_record: { input: clockInInputSchema } },
  create: createAttendance,
  category: "people",
  entities: { attendance_record: { mutability: "read-only" } },
  concerns: ["lifecycle"],
  description:
    "Clock in and clock out records per person with breaks, one open record at a time, corrections with a reason, and daily hours per person that mark public holidays.",
});
