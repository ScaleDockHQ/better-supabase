import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type {
  BookingStatus,
  BookingTransition,
  JournalKind,
  WorkOrderProgress,
} from "./booking-statuses.ts";

import {
  enumOrThrow,
  instantArg,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import {
  BOOKING_STATUSES,
  JOURNAL_KINDS,
  WORK_ORDER_PROGRESS,
} from "./booking-statuses.ts";

/** One technician's visit to a work order. */
export interface WorkOrderBooking {
  readonly id: string;
  readonly organizationId: string;
  readonly workOrderId: string;
  readonly technicianId?: string;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  readonly status: BookingStatus;
  /** A tenant's own label inside the status, such as `waiting for parts`. */
  readonly substatus?: string;
  /** The visit finished the whole job. */
  readonly completesWorkOrder: boolean;
  readonly enRouteAt?: Temporal.Instant;
  readonly arrivedAt?: Temporal.Instant;
  readonly completedAt?: Temporal.Instant;
  readonly cancelledAt?: Temporal.Instant;
  readonly note?: string;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface WorkOrderBookingInput {
  readonly workOrderId: string;
  readonly technicianId: string;
  readonly startsAt: Temporal.Instant;
  /** Defaults to `startsAt` plus the block's `defaultDuration`. */
  readonly endsAt?: Temporal.Instant;
  readonly substatus?: string;
}

/** Time spent on a booking. */
export interface BookingJournalEntry {
  readonly id: string;
  readonly organizationId: string;
  readonly bookingId: string;
  readonly kind: JournalKind;
  readonly startedAt: Temporal.Instant;
  readonly endedAt: Temporal.Instant;
  readonly seconds: number;
  readonly billable: boolean;
  readonly recordedBy?: string;
  readonly createdAt: Temporal.Instant;
}

export interface BookingJournalInput {
  readonly bookingId: string;
  readonly kind: JournalKind;
  readonly startedAt: Temporal.Instant;
  readonly endedAt: Temporal.Instant;
  /**
   * Working and travel time are billable unless this is `false`. A break is
   * billable only with this `true` and `blocks.dispatch.options.billableBreaks`
   * on.
   */
  readonly billable?: boolean;
}

/** A work order's progress from its bookings, with its billable time. */
export interface WorkOrderProgressSummary {
  readonly workOrderId: string;
  readonly progress: WorkOrderProgress;
  readonly billableSeconds: number;
  readonly billableMinutes: number;
  readonly posted: boolean;
}

/** A line a posting hands to billing. */
export type PostingLine =
  | {
      readonly type: "time";
      /** `labor` for working time, or `travel`, or `break`. */
      readonly kind: string;
      readonly technicianId?: string;
      readonly seconds: number;
      readonly minutes: number;
    }
  | {
      readonly type: "part";
      readonly partId: string;
      readonly name: string;
      /** A decimal string. */
      readonly quantity: string;
      readonly unit?: string;
      readonly variantId?: string;
    };

/** What posting a work order produced. */
export interface WorkOrderPosting {
  readonly id: string;
  readonly organizationId: string;
  readonly workOrderId: string;
  readonly lines: readonly PostingLine[];
  readonly billableSeconds: number;
  readonly billableMinutes: number;
  readonly postedBy?: string;
  readonly postedAt: Temporal.Instant;
  /** `false` when the work order was already posted and nothing was written. */
  readonly created: boolean;
}

type Defined<T> = { [K in keyof T]?: Exclude<T[K], undefined> };

const defined = <T extends object>(values: T): Defined<T> =>
  // SAFETY: the entries come from `values`, minus the undefined ones.
  Object.fromEntries(
    Object.entries(values).filter(([, value]) => value !== undefined),
  ) as Defined<T>;

export function bookingOf(value: unknown, fn: string): WorkOrderBooking {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    workOrderId: textOf(row["workOrderId"]),
    startsAt: requiredInstant(row["startsAt"], "startsAt"),
    endsAt: requiredInstant(row["endsAt"], "endsAt"),
    status: enumOrThrow(row["status"], BOOKING_STATUSES, "status"),
    completesWorkOrder: row["completesWorkOrder"] === true,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...defined({
      technicianId: optionalText(row["technicianId"]),
      substatus: optionalText(row["substatus"]),
      enRouteAt: optionalInstant(row["enRouteAt"]),
      arrivedAt: optionalInstant(row["arrivedAt"]),
      completedAt: optionalInstant(row["completedAt"]),
      cancelledAt: optionalInstant(row["cancelledAt"]),
      note: optionalText(row["note"]),
      createdBy: optionalText(row["createdBy"]),
    }),
  };
}

export function journalOf(value: unknown, fn: string): BookingJournalEntry {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    bookingId: textOf(row["bookingId"]),
    kind: enumOrThrow(row["kind"], JOURNAL_KINDS, "kind"),
    startedAt: requiredInstant(row["startedAt"], "startedAt"),
    endedAt: requiredInstant(row["endedAt"], "endedAt"),
    seconds: Number(row["seconds"]),
    billable: row["billable"] === true,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...defined({ recordedBy: optionalText(row["recordedBy"]) }),
  };
}

function lineOf(value: unknown, fn: string): PostingLine {
  const row = recordOf(value, fn);

  if (row["type"] === "part") {
    return {
      type: "part",
      partId: textOf(row["partId"]),
      name: textOf(row["name"]),
      quantity: textOf(row["quantity"]),
      ...defined({
        unit: optionalText(row["unit"]),
        variantId: optionalText(row["variantId"]),
      }),
    };
  }

  return {
    type: "time",
    kind: textOf(row["kind"]),
    seconds: Number(row["seconds"]),
    minutes: Number(row["minutes"]),
    ...defined({ technicianId: optionalText(row["technicianId"]) }),
  };
}

export function postingOf(value: unknown, fn: string): WorkOrderPosting {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    workOrderId: textOf(row["workOrderId"]),
    lines: recordsOf(row["lines"], fn).map((line) => lineOf(line, fn)),
    billableSeconds: Number(row["billableSeconds"]),
    billableMinutes: Number(row["billableMinutes"]),
    postedAt: requiredInstant(row["postedAt"], "postedAt"),
    created: row["created"] === true,
    ...defined({ postedBy: optionalText(row["postedBy"]) }),
  };
}

/** The booking half of the `Dispatch` client. */
export interface DispatchBookings {
  /**
   * Books a technician for a visit to the work order: `DISPATCH_SLOT_TAKEN`
   * when they already have a booking then. The work order follows its bookings
   * from then on. Needs `dispatch.manage`.
   */
  createBooking(input: WorkOrderBookingInput): AsyncResult<WorkOrderBooking>;
  /**
   * Moves a booking on: `en_route`, `on_site`, `completed` or `cancelled`. The
   * booking's technician moves their own bookings with `dispatch.work`;
   * cancelling needs `dispatch.manage`. `completesWorkOrder` on a completed
   * booking says the visit finished the job: the work order is done and its
   * other live bookings are cancelled.
   */
  setBookingStatus(input: {
    id: string;
    status: BookingTransition;
    note?: string | undefined;
    completesWorkOrder?: boolean | undefined;
    substatus?: string | undefined;
  }): AsyncResult<WorkOrderBooking>;
  /** A work order's bookings, by start. */
  bookings(workOrderId: string): AsyncResult<readonly WorkOrderBooking[]>;
  /**
   * The work order's progress (`unscheduled`, `scheduled`, `in_progress` or
   * `completed`) from its bookings, with its billable time.
   */
  progress(workOrderId: string): AsyncResult<WorkOrderProgressSummary>;
  recordJournal(input: BookingJournalInput): AsyncResult<BookingJournalEntry>;
  journal(bookingId: string): AsyncResult<readonly BookingJournalEntry[]>;
  /** `false` when the entry was already gone or the work order is posted. */
  removeJournal(journalId: string): AsyncResult<boolean>;
  /**
   * Posts a done work order for billing, once: its billable time and parts
   * become the posting's lines. Posting again returns the same posting with
   * `created: false` and writes nothing. Needs `dispatch.manage`: the back
   * office posts, the technician completes.
   */
  post(workOrderId: string): AsyncResult<WorkOrderPosting>;
  /** The posting, or `undefined` when the work order is not posted. */
  posting(workOrderId: string): AsyncResult<WorkOrderPosting | undefined>;
}

export function bookingClient(call: BlockCall): DispatchBookings {
  return {
    createBooking: (input) =>
      call(
        "create_dispatch_booking",
        {
          work_order_id: input.workOrderId,
          technician: input.technicianId,
          starts_at: instantArg(input.startsAt),
          ends_at: instantArg(input.endsAt) ?? null,
          substatus: input.substatus ?? null,
        },
        (value) => bookingOf(value, "create_dispatch_booking"),
      ),
    setBookingStatus: ({ id, status, note, completesWorkOrder, substatus }) =>
      call(
        "set_dispatch_booking_status",
        {
          booking_id: id,
          status,
          note: note ?? null,
          completes_work_order: completesWorkOrder ?? false,
          substatus: substatus ?? null,
        },
        (value) => bookingOf(value, "set_dispatch_booking_status"),
      ),
    bookings: (workOrderId) =>
      call("list_dispatch_bookings", { work_order_id: workOrderId }, (value) =>
        recordsOf(value, "list_dispatch_bookings").map((row) =>
          bookingOf(row, "list_dispatch_bookings"),
        ),
      ),
    progress: (workOrderId) =>
      call(
        "get_work_order_progress",
        { work_order_id: workOrderId },
        (value) => {
          const row = recordOf(value, "get_work_order_progress");

          return {
            workOrderId: textOf(row["workOrderId"]),
            progress: enumOrThrow(
              row["progress"],
              WORK_ORDER_PROGRESS,
              "progress",
            ),
            billableSeconds: Number(row["billableSeconds"]),
            billableMinutes: Number(row["billableMinutes"]),
            posted: row["posted"] === true,
          };
        },
      ),
    recordJournal: (input) =>
      call(
        "record_booking_journal",
        {
          booking_id: input.bookingId,
          kind: input.kind,
          started_at: instantArg(input.startedAt),
          ended_at: instantArg(input.endedAt),
          billable: input.billable ?? null,
        },
        (value) => journalOf(value, "record_booking_journal"),
      ),
    journal: (bookingId) =>
      call("list_booking_journals", { booking_id: bookingId }, (value) =>
        recordsOf(value, "list_booking_journals").map((row) =>
          journalOf(row, "list_booking_journals"),
        ),
      ),
    removeJournal: (journalId) =>
      call(
        "delete_booking_journal",
        { journal_id: journalId },
        (value) => value === true,
      ),
    post: (workOrderId) =>
      call("post_work_order", { work_order_id: workOrderId }, (value) =>
        postingOf(value, "post_work_order"),
      ),
    posting: (workOrderId) =>
      call("get_work_order_posting", { work_order_id: workOrderId }, (value) =>
        value === null || value === undefined
          ? undefined
          : postingOf(value, "get_work_order_posting"),
      ),
  };
}
