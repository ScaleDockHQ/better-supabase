import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { RecordRef } from "../../schema/types.ts";

import {
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

export type BookingPencilStatus =
  | "pencil"
  | "confirmed"
  | "released"
  | "expired";

/**
 * A tentative booking: a placeholder on a resource for a deal or an expected
 * order. It blocks nothing; it is confirmed into a real booking or released.
 */
export interface BookingPencil {
  readonly id: string;
  readonly organizationId: string;
  readonly resourceId: string;
  readonly serviceId?: string;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  readonly status: BookingPencilStatus;
  /** The deal or expected order it was made for. */
  readonly source?: RecordRef;
  readonly customerName?: string;
  readonly customerEmail?: string;
  readonly note?: string;
  readonly expiresAt?: Temporal.Instant;
  /** The booking a confirmed pencil became. */
  readonly bookingId?: string;
  readonly decidedAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
}

export interface BookingPencilInput {
  readonly organizationId: string;
  readonly resourceId: string;
  /** Needed to confirm the pencil. */
  readonly serviceId?: string;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  readonly source?: RecordRef;
  readonly customerName?: string;
  readonly customerEmail?: string;
  readonly note?: string;
  /** After this the pencil can no longer be confirmed. */
  readonly expiresAt?: Temporal.Instant;
}

/** A new pencil with the number of live bookings it overlaps. */
export interface CreatedBookingPencil extends BookingPencil {
  readonly overlaps: number;
}

export type LoanCarStatus = "reserved" | "out" | "returned" | "cancelled";

/** A loan car (courtesy car) reserved for a planning item. */
export interface LoanCarReservation {
  readonly id: string;
  readonly organizationId: string;
  /** The car, a bookings resource of kind `loan_car`. */
  readonly carId: string;
  readonly bookingId?: string;
  /** The planning item: a work order or another record. */
  readonly subject?: RecordRef;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  readonly status: LoanCarStatus;
  readonly mileageOut?: number;
  readonly mileageIn?: number;
  readonly createdAt: Temporal.Instant;
}

export interface LoanCarInput {
  readonly organizationId: string;
  readonly carId: string;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  readonly bookingId?: string;
  readonly subject?: RecordRef;
}

/** The pencil and loan car methods of the bookings client. */
export interface BookingPencils {
  /** Pencils a slot. Needs the bookings manage permission. */
  pencil(input: BookingPencilInput): AsyncResult<CreatedBookingPencil>;
  /**
   * Books the pencil's service at its start. The pencil stays if the booking
   * fails; a decided or expired pencil is a conflict
   * (`BOOKING_PENCIL_CLOSED`).
   */
  confirmPencil(input: {
    readonly pencilId: string;
    readonly party?: number;
  }): AsyncResult<
    BookingPencil & { readonly booking: Record<string, unknown> }
  >;
  /** Releases a pencil nobody wants. */
  releasePencil(pencilId: string): AsyncResult<BookingPencil>;
  /** The pencils of an organization, soonest first. */
  pencils(input: {
    readonly organizationId: string;
    readonly status?: BookingPencilStatus;
    readonly source?: RecordRef;
  }): AsyncResult<readonly BookingPencil[]>;
  /**
   * Reserves a loan car for a planning item. The car must be a resource of kind
   * `loan_car`; a busy period fails with `BOOKING_LOAN_CAR_BUSY`.
   */
  reserveLoanCar(input: LoanCarInput): AsyncResult<LoanCarReservation>;
  /** Hands the car over, takes it back, or cancels a reservation. */
  updateLoanCar(input: {
    readonly reservationId: string;
    readonly action: "hand_over" | "return" | "cancel";
    /** The odometer, for `hand_over` and `return`. */
    readonly mileage?: number;
  }): AsyncResult<LoanCarReservation>;
  /** The reservations of an organization, soonest first. */
  loanCars(input: {
    readonly organizationId: string;
    readonly status?: LoanCarStatus;
    readonly subject?: RecordRef;
  }): AsyncResult<readonly LoanCarReservation[]>;
}

function refOf(
  row: Record<string, unknown>,
  type: string,
  id: string,
): RecordRef | undefined {
  const t = optionalText(row[type]);
  const i = optionalText(row[id]);

  return t === undefined || i === undefined ? undefined : { type: t, id: i };
}

function pencilOf(value: unknown, fn: string): BookingPencil {
  const row = recordOf(value, fn);
  const source = refOf(row, "sourceType", "sourceId");
  const serviceId = optionalText(row["serviceId"]);
  const customerName = optionalText(row["customerName"]);
  const customerEmail = optionalText(row["customerEmail"]);
  const note = optionalText(row["note"]);
  const expiresAt = optionalInstant(row["expiresAt"]);
  const bookingId = optionalText(row["bookingId"]);
  const decidedAt = optionalInstant(row["decidedAt"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    resourceId: textOf(row["resourceId"]),
    startsAt: requiredInstant(row["startsAt"], "startsAt"),
    endsAt: requiredInstant(row["endsAt"], "endsAt"),
    // SAFETY: the SQL check allows exactly these values.
    status: textOf(row["status"]) as BookingPencilStatus,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(source === undefined ? {} : { source }),
    ...(serviceId === undefined ? {} : { serviceId }),
    ...(customerName === undefined ? {} : { customerName }),
    ...(customerEmail === undefined ? {} : { customerEmail }),
    ...(note === undefined ? {} : { note }),
    ...(expiresAt === undefined ? {} : { expiresAt }),
    ...(bookingId === undefined ? {} : { bookingId }),
    ...(decidedAt === undefined ? {} : { decidedAt }),
  };
}

function carOf(value: unknown, fn: string): LoanCarReservation {
  const row = recordOf(value, fn);
  const subject = refOf(row, "subjectType", "subjectId");
  const bookingId = optionalText(row["bookingId"]);
  const out = row["mileageOut"];
  const back = row["mileageIn"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    carId: textOf(row["carId"]),
    startsAt: requiredInstant(row["startsAt"], "startsAt"),
    endsAt: requiredInstant(row["endsAt"], "endsAt"),
    // SAFETY: the SQL check allows exactly these values.
    status: textOf(row["status"]) as LoanCarStatus,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(subject === undefined ? {} : { subject }),
    ...(bookingId === undefined ? {} : { bookingId }),
    ...(typeof out === "number" ? { mileageOut: out } : {}),
    ...(typeof back === "number" ? { mileageIn: back } : {}),
  };
}

/** The pencil and loan car methods over a block call. */
export function pencilMethods(call: BlockCall): BookingPencils {
  return {
    pencil: (input) =>
      call(
        "create_booking_pencil",
        {
          tenant: input.organizationId,
          attrs: {
            resourceId: input.resourceId,
            startsAt: input.startsAt.toString(),
            endsAt: input.endsAt.toString(),
            ...(input.serviceId === undefined
              ? {}
              : { serviceId: input.serviceId }),
            ...(input.source === undefined
              ? {}
              : { sourceType: input.source.type, sourceId: input.source.id }),
            ...(input.customerName === undefined
              ? {}
              : { customerName: input.customerName }),
            ...(input.customerEmail === undefined
              ? {}
              : { customerEmail: input.customerEmail }),
            ...(input.note === undefined ? {} : { note: input.note }),
            ...(input.expiresAt === undefined
              ? {}
              : { expiresAt: input.expiresAt.toString() }),
          },
        },
        (value) => ({
          ...pencilOf(value, "create_booking_pencil"),
          overlaps: Number(
            recordOf(value, "create_booking_pencil")["overlaps"],
          ),
        }),
      ),
    confirmPencil: ({ pencilId, party }) =>
      call(
        "confirm_booking_pencil",
        { pencil_id: pencilId, party: party ?? 1 },
        (value) => ({
          ...pencilOf(value, "confirm_booking_pencil"),
          booking: recordOf(
            recordOf(value, "confirm_booking_pencil")["booking"],
            "confirm_booking_pencil",
          ),
        }),
      ),
    releasePencil: (pencilId) =>
      call("release_booking_pencil", { pencil_id: pencilId }, (value) =>
        pencilOf(value, "release_booking_pencil"),
      ),
    pencils: ({ organizationId, status, source }) =>
      call(
        "list_booking_pencils",
        {
          tenant: organizationId,
          status: status ?? null,
          source_type: source?.type ?? null,
          source_id: source?.id ?? null,
        },
        (value) =>
          recordsOf(value, "list_booking_pencils").map((row) =>
            pencilOf(row, "list_booking_pencils"),
          ),
      ),
    reserveLoanCar: (input) =>
      call(
        "reserve_loan_car",
        {
          tenant: input.organizationId,
          attrs: {
            carId: input.carId,
            startsAt: input.startsAt.toString(),
            endsAt: input.endsAt.toString(),
            ...(input.bookingId === undefined
              ? {}
              : { bookingId: input.bookingId }),
            ...(input.subject === undefined
              ? {}
              : {
                  subjectType: input.subject.type,
                  subjectId: input.subject.id,
                }),
          },
        },
        (value) => carOf(value, "reserve_loan_car"),
      ),
    updateLoanCar: ({ reservationId, action, mileage }) =>
      call(
        "update_loan_car",
        { reservation_id: reservationId, action, mileage: mileage ?? null },
        (value) => carOf(value, "update_loan_car"),
      ),
    loanCars: ({ organizationId, status, subject }) =>
      call(
        "list_loan_cars",
        {
          tenant: organizationId,
          status: status ?? null,
          subject_type: subject?.type ?? null,
          subject_id: subject?.id ?? null,
        },
        (value) =>
          recordsOf(value, "list_loan_cars").map((row) =>
            carOf(row, "list_loan_cars"),
          ),
      ),
  };
}
