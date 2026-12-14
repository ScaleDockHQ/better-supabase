export {
  type AttendanceDay,
  type AttendanceOptions,
  type AttendanceRecord,
  type Attendance,
  type ClockInInput,
  createAttendance,
} from "./attendance.ts";

export {
  extendBlock,
  withBlockHooks,
  wrapTransport,
} from "../../core/block-hooks.ts";

export type {
  BlockHooks,
  BlockTransportMiddleware,
} from "../../core/block-hooks.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
} from "../../core/block-transport.ts";

export type { BlockTransport, RpcClient } from "../../core/block-transport.ts";

export { attendanceBlock } from "./manifest.ts";

export { clockInInputSchema } from "./schemas.ts";

export { attendanceEvents } from "./events.ts";

export type { AttendanceEventData, AttendanceEvents } from "./events.ts";

export {
  checkClockingLocation,
  closeDayChecklist,
  distanceMeters,
  ipInRange,
  planKioskTap,
  type ClockingCheck,
  type ClockingDenial,
  type ClockingEvidence,
  type ClockingPolicy,
  type DayCloseCheck,
  type DayCloseInput,
  type DayCloseItem,
  type DayCloseResult,
  type DayRecord,
  type Geofence,
  type KioskPlan,
  type KioskTap,
} from "./clocking.ts";
