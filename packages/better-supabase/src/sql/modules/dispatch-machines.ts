import type { BlockMachine } from "../machines.ts";

import { BOOKING_STATUSES } from "../../blocks/dispatch/booking-statuses.ts";
import { WORK_ORDER_STATUSES } from "../../blocks/dispatch/statuses.ts";

const LIVE = WORK_ORDER_STATUSES.filter((status) => status !== "cancelled");

/**
 * A work order follows its bookings, so each live status is reachable from
 * every other one when a booking is added, moved or cancelled.
 */
const from = (status: string): readonly string[] =>
  LIVE.filter((each) => each !== status);

export const DISPATCH_MACHINES: readonly BlockMachine[] = [
  {
    entity: "work_order",
    subject: "work-orders",
    table: "workOrders",
    states: WORK_ORDER_STATUSES,
    initial: ["unscheduled", "scheduled"],
    final: ["cancelled"],
    transitions: {
      unschedule: {
        from: from("unscheduled"),
        to: "unscheduled",
        permission: "manage",
      },
      schedule: {
        from: from("scheduled"),
        to: "scheduled",
        permission: "manage",
      },
      depart: { from: from("en_route"), to: "en_route", permission: "manage" },
      arrive: { from: from("on_site"), to: "on_site", permission: "manage" },
      complete: { from: from("done"), to: "done", permission: "manage" },
      cancel: {
        from: ["unscheduled", "scheduled", "en_route", "on_site"],
        to: "cancelled",
        permission: "manage",
      },
    },
    event: "block",
  },
  {
    entity: "dispatch_booking",
    subject: "work-orders",
    table: "workOrderBookings",
    states: BOOKING_STATUSES,
    initial: ["scheduled"],
    final: ["completed", "cancelled"],
    transitions: {
      depart: { from: ["scheduled"], to: "en_route", permission: "manage" },
      arrive: {
        from: ["scheduled", "en_route"],
        to: "on_site",
        permission: "manage",
      },
      complete: { from: ["on_site"], to: "completed", permission: "manage" },
      cancel: {
        from: ["scheduled", "en_route", "on_site"],
        to: "cancelled",
        permission: "manage",
      },
    },
    event: "block",
  },
];
