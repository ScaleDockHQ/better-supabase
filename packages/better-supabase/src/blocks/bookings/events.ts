import type { SchedulingEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A deposit or fee a booking owes, as its charge events carry it. */
export interface BookingChargeEventData extends SchedulingEventData {
  readonly chargeId: string;
  readonly kind: "deposit" | "late_cancel" | "no_show";
  /** In minor units of `currency`, as text (JSON has no bigint). */
  readonly amount: string;
  readonly currency: string;
}

/** A booking waitlist entry, as its events carry it. */
export interface BookingWaitlistEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly serviceId: string;
  readonly startsAt: string;
  /** The hold an offer placed, once there is one. */
  readonly bookingId: string | null;
}

/** The events of the `bookings` block: type to data. */
export type BookingsEvents = {
  readonly "booking.reserved": SchedulingEventData;
  readonly "booking.confirmed": SchedulingEventData;
  readonly "booking.cancelled": SchedulingEventData;
  readonly "booking.expired": SchedulingEventData;
  readonly "booking.rescheduled": SchedulingEventData;
  readonly "booking.archived": SchedulingEventData;
  readonly "booking.restored": SchedulingEventData;
  readonly "booking.no_show_recorded": SchedulingEventData;
  readonly "booking.charge_added": BookingChargeEventData;
  readonly "booking.charge_paid": BookingChargeEventData;
  readonly "booking.charge_waived": BookingChargeEventData;
  readonly "booking_waitlist_entry.created": BookingWaitlistEventData;
  readonly "booking_waitlist_entry.offered": BookingWaitlistEventData;
  readonly "booking_waitlist_entry.claimed": BookingWaitlistEventData;
  readonly "booking_waitlist_entry.expired": BookingWaitlistEventData;
  readonly "booking_waitlist_entry.withdrawn": BookingWaitlistEventData;
};

/** The `bookings` block's event types, for its manifest and `onBlockEvent`. */
export const bookingsEvents: Events<BookingsEvents> = defineEvents({
  "booking.reserved": event<SchedulingEventData>(),
  "booking.confirmed": event<SchedulingEventData>(),
  "booking.cancelled": event<SchedulingEventData>(),
  "booking.expired": event<SchedulingEventData>(),
  "booking.rescheduled": event<SchedulingEventData>(),
  "booking.archived": event<SchedulingEventData>(),
  "booking.restored": event<SchedulingEventData>(),
  "booking.no_show_recorded": event<SchedulingEventData>(),
  "booking.charge_added": event<BookingChargeEventData>(),
  "booking.charge_paid": event<BookingChargeEventData>(),
  "booking.charge_waived": event<BookingChargeEventData>(),
  "booking_waitlist_entry.created": event<BookingWaitlistEventData>(),
  "booking_waitlist_entry.offered": event<BookingWaitlistEventData>(),
  "booking_waitlist_entry.claimed": event<BookingWaitlistEventData>(),
  "booking_waitlist_entry.expired": event<BookingWaitlistEventData>(),
  "booking_waitlist_entry.withdrawn": event<BookingWaitlistEventData>(),
});
