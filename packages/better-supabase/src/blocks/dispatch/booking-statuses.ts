/** Where one booking (one technician's visit to a work order) is. */
export const BOOKING_STATUSES = [
  "scheduled",
  "en_route",
  "on_site",
  "completed",
  "cancelled",
] as const;

export type BookingStatus = (typeof BOOKING_STATUSES)[number];

/** The statuses a booking moves to with `setBookingStatus`. */
export type BookingTransition = Exclude<BookingStatus, "scheduled">;

/** The statuses that hold a technician's slot. */
export const OPEN_BOOKING_STATUSES = [
  "scheduled",
  "en_route",
  "on_site",
] as const;

/** What a booking journal entry measures. */
export const JOURNAL_KINDS = ["working", "travel", "break"] as const;

export type JournalKind = (typeof JOURNAL_KINDS)[number];

/**
 * The roll-up of a work order's bookings, in the words of a field service work
 * order: `unscheduled` (no live booking), `scheduled`, `in_progress` (a visit
 * has started or finished while the job is not done) and `completed`.
 */
export const WORK_ORDER_PROGRESS = [
  "unscheduled",
  "scheduled",
  "in_progress",
  "completed",
] as const;

export type WorkOrderProgress = (typeof WORK_ORDER_PROGRESS)[number];

/** What the roll-up needs of a booking. */
export interface BookingFacts {
  readonly status: BookingStatus;
  /** Set when the visit that finished it finished the whole job. */
  readonly completesWorkOrder?: boolean;
}

/**
 * The work order's progress from its bookings. The database applies the same
 * mapping whenever a booking changes:
 *
 * - A completed booking that completes the work order, or only completed and
 *   cancelled bookings with at least one completed: `completed`;
 * - Otherwise a completed, en route or on site booking: `in_progress`, so a work
 *   order with one completed and one scheduled booking is in progress;
 * - Otherwise a scheduled booking: `scheduled`;
 * - Otherwise (none, or all cancelled): `unscheduled`.
 */
export function workOrderProgress(
  bookings: readonly BookingFacts[],
): WorkOrderProgress {
  const open = bookings.filter((booking) =>
    OPEN_BOOKING_STATUSES.some((status) => status === booking.status),
  );

  const completed = bookings.filter(
    (booking) => booking.status === "completed",
  );

  if (completed.some((booking) => booking.completesWorkOrder === true)) {
    return "completed";
  }

  if (open.length === 0) {
    return completed.length > 0 ? "completed" : "unscheduled";
  }

  if (
    completed.length > 0 ||
    open.some((booking) => booking.status !== "scheduled")
  ) {
    return "in_progress";
  }

  return "scheduled";
}
