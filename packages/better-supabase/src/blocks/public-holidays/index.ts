export {
  createPublicHolidays,
  type HolidayCalendar,
  type HolidayCalendarInput,
  type PublicHoliday,
  type PublicHolidayLookup,
  type PublicHolidays,
  type PublicHolidaysOptions,
} from "./public-holidays.ts";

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

export { publicHolidaysBlock } from "./manifest.ts";

export { holidayCalendarInputSchema } from "./schemas.ts";

export { publicHolidaysEvents } from "./events.ts";

export type {
  HolidayCalendarEventData,
  HolidayCalendarSeededEventData,
  PublicHolidaysEvents,
} from "./events.ts";
