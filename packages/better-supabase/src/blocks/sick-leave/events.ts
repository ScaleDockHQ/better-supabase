import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A sick leave case as its events carry it. */
export interface SickLeaveEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly userId: string;
  /** An ISO date. */
  readonly startedOn: string;
  readonly expectedReturnOn: string | null;
  readonly returnedOn: string | null;
  /** How much of the person's work is out, in basis points: 10000 is fully sick. */
  readonly absenceBps: number;
  readonly status: "open" | "recovered";
}

/** The events of the `sick-leave` block: type to data. */
export type SickLeaveEvents = {
  readonly "sick_leave.reported": SickLeaveEventData;
  readonly "sick_leave.updated": SickLeaveEventData;
  readonly "sick_leave.recovered": SickLeaveEventData;
};

/** The `sick-leave` block's event types, for its manifest and `onBlockEvent`. */
export const sickLeaveEvents: Events<SickLeaveEvents> = defineEvents({
  "sick_leave.reported": event<SickLeaveEventData>(),
  "sick_leave.updated": event<SickLeaveEventData>(),
  "sick_leave.recovered": event<SickLeaveEventData>(),
});
