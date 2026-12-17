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

/** A pencil booking, as its events carry it. */
export interface BookingPencilEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly resourceId: string;
  /** The deal or expected order the pencil was made for. */
  readonly sourceType: string | null;
  readonly sourceId: string | null;
}

/** A loan car reservation, as its events carry it. */
export interface BookingLoanCarEventData {
  readonly organizationId: string;
  readonly id: string;
  /** The loan car, a bookings resource of kind `loan_car`. */
  readonly resourceId: string;
  readonly subjectType: string | null;
  readonly subjectId: string | null;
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
  readonly "booking_pencil.created": BookingPencilEventData;
  readonly "booking_pencil.confirmed": BookingPencilEventData;
  readonly "booking_pencil.released": BookingPencilEventData;
  readonly "booking_loan_car.reserved": BookingLoanCarEventData;
  readonly "booking_loan_car.returned": BookingLoanCarEventData;
  readonly "booking.start_reminded": SchedulingEventData;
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
  "booking.start_reminded": event<SchedulingEventData>(),
  "booking.charge_added": event<BookingChargeEventData>(),
  "booking.charge_paid": event<BookingChargeEventData>(),
  "booking.charge_waived": event<BookingChargeEventData>(),
  "booking_waitlist_entry.created": event<BookingWaitlistEventData>(),
  "booking_waitlist_entry.offered": event<BookingWaitlistEventData>(),
  "booking_waitlist_entry.claimed": event<BookingWaitlistEventData>(),
  "booking_waitlist_entry.expired": event<BookingWaitlistEventData>(),
  "booking_waitlist_entry.withdrawn": event<BookingWaitlistEventData>(),
  "booking_pencil.created": event<BookingPencilEventData>(),
  "booking_pencil.confirmed": event<BookingPencilEventData>(),
  "booking_pencil.released": event<BookingPencilEventData>(),
  "booking_loan_car.reserved": event<BookingLoanCarEventData>(),
  "booking_loan_car.returned": event<BookingLoanCarEventData>(),
});
