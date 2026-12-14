import { describe, expect, it } from "vitest";

import { createBookings } from "../../../src/blocks/bookings/index.ts";

const AT = "2027-02-01T09:00:00Z";
const END = "2027-02-01T11:00:00Z";
const DEAL = { type: "deal", id: "d1" };
const ORDER = { type: "work_order", id: "wo1" };

const PENCIL = {
  id: "p1",
  organizationId: "org-1",
  resourceId: "r1",
  serviceId: "s1",
  startsAt: AT,
  endsAt: END,
  status: "pencil",
  sourceType: "deal",
  sourceId: "d1",
  customerName: "Ada",
  customerEmail: "ada@example.com",
  note: "if the deal closes",
  expiresAt: END,
  bookingId: null,
  decidedAt: null,
  createdAt: AT,
};

const BARE_PENCIL = {
  ...PENCIL,
  id: "p2",
  serviceId: null,
  sourceType: null,
  sourceId: null,
  customerName: null,
  customerEmail: null,
  note: null,
  expiresAt: null,
  status: "confirmed",
  bookingId: "b1",
  decidedAt: END,
};

const CAR = {
  id: "lc1",
  organizationId: "org-1",
  carId: "car-1",
  bookingId: "b1",
  subjectType: "work_order",
  subjectId: "wo1",
  startsAt: AT,
  endsAt: END,
  status: "returned",
  mileageOut: 1200,
  mileageIn: 1260,
  createdAt: AT,
};

const BARE_CAR = {
  ...CAR,
  id: "lc2",
  bookingId: null,
  subjectType: null,
  subjectId: null,
  status: "reserved",
  mileageOut: null,
  mileageIn: null,
};

function fakeTransport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        return Promise.resolve(results[fn]);
      },
    },
  };
}

describe("booking pencils", () => {
  it("pencils a slot for a deal and counts the bookings it overlaps", async () => {
    const fake = fakeTransport({
      create_booking_pencil: { ...PENCIL, overlaps: 2 },
    });

    const bookings = createBookings({ transport: fake.transport });

    const pencil = await bookings
      .pencil({
        organizationId: "org-1",
        resourceId: "r1",
        serviceId: "s1",
        startsAt: Temporal.Instant.from(AT),
        endsAt: Temporal.Instant.from(END),
        source: DEAL,
        customerName: "Ada",
        customerEmail: "ada@example.com",
        note: "if the deal closes",
        expiresAt: Temporal.Instant.from(END),
      })
      .orThrow();

    expect(pencil).toMatchObject({
      id: "p1",
      serviceId: "s1",
      status: "pencil",
      source: DEAL,
      customerName: "Ada",
      customerEmail: "ada@example.com",
      note: "if the deal closes",
      overlaps: 2,
    });
    expect(pencil.expiresAt?.toString()).toBe(END);
    expect(pencil).not.toHaveProperty("bookingId");
    expect(fake.calls).toEqual([
      [
        "create_booking_pencil",
        {
          tenant: "org-1",
          attrs: {
            resourceId: "r1",
            startsAt: AT,
            endsAt: END,
            serviceId: "s1",
            sourceType: "deal",
            sourceId: "d1",
            customerName: "Ada",
            customerEmail: "ada@example.com",
            note: "if the deal closes",
            expiresAt: END,
          },
        },
      ],
    ]);
  });

  it("sends only the slot of a bare pencil", async () => {
    const fake = fakeTransport({
      create_booking_pencil: { ...BARE_PENCIL, overlaps: 0 },
    });

    const bookings = createBookings({ transport: fake.transport });

    const pencil = await bookings
      .pencil({
        organizationId: "org-1",
        resourceId: "r1",
        startsAt: Temporal.Instant.from(AT),
        endsAt: Temporal.Instant.from(END),
      })
      .orThrow();

    expect(pencil.overlaps).toBe(0);
    expect(pencil).not.toHaveProperty("source");
    expect(fake.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      attrs: { resourceId: "r1", startsAt: AT, endsAt: END },
    });
  });

  it("confirms, releases and lists pencils", async () => {
    const fake = fakeTransport({
      confirm_booking_pencil: { ...BARE_PENCIL, booking: { id: "b1" } },
      release_booking_pencil: { ...PENCIL, status: "released" },
      list_booking_pencils: [PENCIL, BARE_PENCIL],
    });

    const bookings = createBookings({ transport: fake.transport });

    const confirmed = await bookings
      .confirmPencil({ pencilId: "p2" })
      .orThrow();

    await bookings.confirmPencil({ pencilId: "p2", party: 3 }).orThrow();
    const released = await bookings.releasePencil("p1").orThrow();
    const all = await bookings.pencils({ organizationId: "org-1" }).orThrow();
    await bookings
      .pencils({ organizationId: "org-1", status: "pencil", source: DEAL })
      .orThrow();

    expect(confirmed).toMatchObject({
      bookingId: "b1",
      status: "confirmed",
      booking: { id: "b1" },
    });
    expect(confirmed.decidedAt?.toString()).toBe(END);
    expect(released.status).toBe("released");
    expect(all.map((p) => p.id)).toEqual(["p1", "p2"]);
    expect(fake.calls).toEqual([
      ["confirm_booking_pencil", { pencil_id: "p2", party: 1 }],
      ["confirm_booking_pencil", { pencil_id: "p2", party: 3 }],
      ["release_booking_pencil", { pencil_id: "p1" }],
      [
        "list_booking_pencils",
        { tenant: "org-1", status: null, source_type: null, source_id: null },
      ],
      [
        "list_booking_pencils",
        {
          tenant: "org-1",
          status: "pencil",
          source_type: "deal",
          source_id: "d1",
        },
      ],
    ]);
  });
});

describe("loan cars", () => {
  it("reserves a car for a work order and reads the mileage", async () => {
    const fake = fakeTransport({ reserve_loan_car: CAR });
    const bookings = createBookings({ transport: fake.transport });

    const car = await bookings
      .reserveLoanCar({
        organizationId: "org-1",
        carId: "car-1",
        startsAt: Temporal.Instant.from(AT),
        endsAt: Temporal.Instant.from(END),
        bookingId: "b1",
        subject: ORDER,
      })
      .orThrow();

    expect(car).toMatchObject({
      id: "lc1",
      carId: "car-1",
      bookingId: "b1",
      subject: ORDER,
      status: "returned",
      mileageOut: 1200,
      mileageIn: 1260,
    });
    expect(fake.calls).toEqual([
      [
        "reserve_loan_car",
        {
          tenant: "org-1",
          attrs: {
            carId: "car-1",
            startsAt: AT,
            endsAt: END,
            bookingId: "b1",
            subjectType: "work_order",
            subjectId: "wo1",
          },
        },
      ],
    ]);
  });

  it("reserves a bare car, hands it over and lists reservations", async () => {
    const fake = fakeTransport({
      reserve_loan_car: BARE_CAR,
      update_loan_car: { ...CAR, status: "out", mileageIn: null },
      list_loan_cars: [CAR, BARE_CAR],
    });

    const bookings = createBookings({ transport: fake.transport });

    const car = await bookings
      .reserveLoanCar({
        organizationId: "org-1",
        carId: "car-1",
        startsAt: Temporal.Instant.from(AT),
        endsAt: Temporal.Instant.from(END),
      })
      .orThrow();

    const out = await bookings
      .updateLoanCar({
        reservationId: "lc1",
        action: "hand_over",
        mileage: 1200,
      })
      .orThrow();

    await bookings
      .updateLoanCar({ reservationId: "lc2", action: "cancel" })
      .orThrow();
    const all = await bookings.loanCars({ organizationId: "org-1" }).orThrow();
    await bookings
      .loanCars({ organizationId: "org-1", status: "out", subject: ORDER })
      .orThrow();

    expect(car).not.toHaveProperty("subject");
    expect(car).not.toHaveProperty("bookingId");
    expect(car).not.toHaveProperty("mileageOut");
    expect(out).toMatchObject({ status: "out", mileageOut: 1200 });
    expect(out).not.toHaveProperty("mileageIn");
    expect(all.map((c) => c.id)).toEqual(["lc1", "lc2"]);
    expect(fake.calls).toEqual([
      [
        "reserve_loan_car",
        {
          tenant: "org-1",
          attrs: { carId: "car-1", startsAt: AT, endsAt: END },
        },
      ],
      [
        "update_loan_car",
        { reservation_id: "lc1", action: "hand_over", mileage: 1200 },
      ],
      [
        "update_loan_car",
        { reservation_id: "lc2", action: "cancel", mileage: null },
      ],
      [
        "list_loan_cars",
        { tenant: "org-1", status: null, subject_type: null, subject_id: null },
      ],
      [
        "list_loan_cars",
        {
          tenant: "org-1",
          status: "out",
          subject_type: "work_order",
          subject_id: "wo1",
        },
      ],
    ]);
  });
});
