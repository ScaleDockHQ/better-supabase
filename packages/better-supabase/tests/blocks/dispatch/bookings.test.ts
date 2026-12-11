import { describe, expect, it } from "vitest";

import { createDispatch } from "../../../src/blocks/dispatch/index.ts";

const AT = "2030-02-04T09:00:00Z";
const END = "2030-02-04T11:00:00Z";

const BOOKING = {
  id: "bk1",
  organizationId: "org-1",
  workOrderId: "w1",
  technicianId: "t1",
  startsAt: AT,
  endsAt: END,
  status: "scheduled",
  substatus: null,
  completesWorkOrder: false,
  createdAt: AT,
  updatedAt: AT,
};

function setup(answers: Record<string, unknown>) {
  const calls: { fn: string; args: Readonly<Record<string, unknown>> }[] = [];

  const dispatch = createDispatch({
    tenant: "org-1",
    transport: {
      call(_schema, fn, args) {
        calls.push({ fn, args });

        return Promise.resolve(answers[fn]);
      },
    },
  });

  return { calls, dispatch };
}

describe("dispatch bookings", () => {
  it("books a technician and parses the booking", async () => {
    const { calls, dispatch } = setup({ create_dispatch_booking: BOOKING });

    const booking = await dispatch
      .createBooking({
        workOrderId: "w1",
        technicianId: "t1",
        startsAt: Temporal.Instant.from(AT),
      })
      .orThrow();

    expect(booking.status).toBe("scheduled");
    expect(booking.startsAt.toString()).toBe("2030-02-04T09:00:00Z");
    expect(booking.completesWorkOrder).toBe(false);
    expect(booking.substatus).toBeUndefined();
    expect(calls[0]?.args).toMatchObject({
      work_order_id: "w1",
      technician: "t1",
      ends_at: null,
    });
  });

  it("passes the completion flag on a status change", async () => {
    const { calls, dispatch } = setup({
      set_dispatch_booking_status: {
        ...BOOKING,
        status: "completed",
        completesWorkOrder: true,
      },
    });

    const booking = await dispatch
      .setBookingStatus({
        id: "bk1",
        status: "completed",
        completesWorkOrder: true,
      })
      .orThrow();

    expect(booking.completesWorkOrder).toBe(true);
    expect(calls[0]?.args).toMatchObject({
      booking_id: "bk1",
      status: "completed",
      completes_work_order: true,
    });
  });

  it("reads the progress of a work order", async () => {
    const { dispatch } = setup({
      get_work_order_progress: {
        workOrderId: "w1",
        progress: "in_progress",
        billableSeconds: 7200,
        billableMinutes: 120,
        posted: false,
      },
    });

    expect(await dispatch.progress("w1").orThrow()).toEqual({
      workOrderId: "w1",
      progress: "in_progress",
      billableSeconds: 7200,
      billableMinutes: 120,
      posted: false,
    });
  });

  it("records a journal entry without forcing billable", async () => {
    const { calls, dispatch } = setup({
      record_booking_journal: {
        id: "j1",
        organizationId: "org-1",
        bookingId: "bk1",
        kind: "break",
        startedAt: AT,
        endedAt: END,
        seconds: 7200,
        billable: false,
        createdAt: AT,
      },
    });

    const entry = await dispatch
      .recordJournal({
        bookingId: "bk1",
        kind: "break",
        startedAt: Temporal.Instant.from(AT),
        endedAt: Temporal.Instant.from(END),
      })
      .orThrow();

    expect(entry.billable).toBe(false);
    expect(calls[0]?.args["billable"]).toBeNull();
  });

  it("lists a work order's bookings and a booking's journal, and removes an entry", async () => {
    const { calls, dispatch } = setup({
      list_dispatch_bookings: [
        BOOKING,
        { ...BOOKING, id: "bk2", status: "completed" },
      ],
      list_booking_journals: [
        {
          id: "j1",
          organizationId: "org-1",
          bookingId: "bk1",
          kind: "working",
          startedAt: AT,
          endedAt: END,
          seconds: "7200",
          billable: true,
          createdAt: AT,
          recordedBy: "u1",
        },
      ],
      delete_booking_journal: true,
    });

    const bookings = await dispatch.bookings("w1").orThrow();
    const journal = await dispatch.journal("bk1").orThrow();
    const removed = await dispatch.removeJournal("j1").orThrow();

    expect(bookings.map((booking) => booking.id)).toEqual(["bk1", "bk2"]);
    expect(journal).toEqual([
      expect.objectContaining({
        kind: "working",
        seconds: 7200,
        billable: true,
        recordedBy: "u1",
      }),
    ]);
    expect(removed).toBe(true);
    expect(calls.map(({ fn, args }) => [fn, args])).toEqual([
      ["list_dispatch_bookings", { work_order_id: "w1" }],
      ["list_booking_journals", { booking_id: "bk1" }],
      ["delete_booking_journal", { journal_id: "j1" }],
    ]);
  });

  it("rejects a journal entry of an unknown kind", async () => {
    const { dispatch } = setup({
      list_booking_journals: [{ id: "j1", kind: "lunch" }],
      delete_booking_journal: null,
    });

    expect((await dispatch.journal("bk1")).ok).toBe(false);
    expect(await dispatch.removeJournal("j1").orThrow()).toBe(false);
  });

  it("parses a posting and says whether it was just written", async () => {
    const { dispatch } = setup({
      post_work_order: {
        id: "p1",
        organizationId: "org-1",
        workOrderId: "w1",
        lines: [
          {
            type: "time",
            kind: "labor",
            technicianId: "t1",
            seconds: 5400,
            minutes: 90,
          },
          { type: "part", partId: "x1", name: "Pump", quantity: "1.000" },
        ],
        billableSeconds: 5400,
        billableMinutes: 90,
        postedAt: AT,
        created: false,
      },
      get_work_order_posting: null,
    });

    const posting = await dispatch.post("w1").orThrow();

    expect(posting.created).toBe(false);
    expect(posting.lines).toHaveLength(2);
    expect(posting.lines[1]).toEqual({
      type: "part",
      partId: "x1",
      name: "Pump",
      quantity: "1.000",
    });
    expect(await dispatch.posting("w1").orThrow()).toBeUndefined();
  });
});
