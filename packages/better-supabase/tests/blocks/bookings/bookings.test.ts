import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import {
  BOOKING_EXPIRE_QUEUE,
  createBookings,
} from "../../../src/blocks/bookings/bookings.ts";
import {
  slotsByDay,
  toEventCalendarBookings,
} from "../../../src/blocks/bookings/event-calendar.ts";

interface Call {
  readonly fn: string;
  readonly args: Readonly<Record<string, unknown>>;
}

function recorder(
  results: Record<string, unknown>,
  extra: Partial<Parameters<typeof createBookings>[0]> = {},
) {
  const calls: Call[] = [];

  const transport = {
    call(schema: string, fn: string, args: Readonly<Record<string, unknown>>) {
      expect(schema).toBe("app");

      calls.push({ fn, args });
      const result = results[fn];

      return result instanceof Error
        ? Promise.reject(result)
        : Promise.resolve(result);
    },
  };

  return {
    calls,
    bookings: createBookings({ transport, schema: "app", ...extra }),
  };
}

const at = (text: string): Temporal.Instant => Temporal.Instant.from(text);

const BOOKING = {
  id: "b1",
  resourceId: "r1",
  serviceId: "s1",
  seat: 1,
  startsAt: "2030-03-04T08:00:00+00:00",
  endsAt: "2030-03-04T08:30:00+00:00",
  status: "hold",
  holdExpiresAt: "2030-03-04T07:10:00+00:00",
  customerName: "Bo",
  customerEmail: "bo@example.test",
  customerUserId: null,
  notes: null,
  createdAt: "2030-03-04T07:00:00+00:00",
  cancelledAt: null,
  cancelReason: null,
};

const SLOT = {
  resourceId: "r1",
  startsAt: "2030-03-04T08:00:00+00:00",
  endsAt: "2030-03-04T08:30:00+00:00",
  localStart: "2030-03-04T09:00:00",
  seats: 1,
};

const range = {
  from: at("2030-03-04T00:00:00Z"),
  until: at("2030-03-05T00:00:00Z"),
};

describe("bookings client", () => {
  it("names the queue the SQL enqueues holds on", () => {
    const sql = readFileSync(
      new URL("../../sql/__golden__/bookings.sql", import.meta.url),
      "utf-8",
    );

    expect(sql).toContain(`queue => '${BOOKING_EXPIRE_QUEUE}'`);
  });

  it("saves resources and services with durations as ISO strings", async () => {
    const { calls, bookings } = recorder({
      upsert_booking_resource: { id: "r1", created: true },
      upsert_booking_service: { id: "s1", created: true },
      set_booking_availability: 2,
    });

    expect(
      await bookings
        .saveResource({
          organizationId: "o1",
          input: { name: "Ann", tz: "Europe/Amsterdam", calendarId: null },
        })
        .orThrow(),
    ).toEqual({ id: "r1" });

    await bookings
      .saveService({
        organizationId: "o1",
        input: {
          name: "Cut",
          duration: Temporal.Duration.from({ minutes: 30 }),
          bufferAfter: "PT15M",
          resourceKinds: ["staff"],
          step: null,
        },
      })
      .orThrow();

    expect(
      await bookings
        .setAvailability({
          resourceId: "r1",
          hours: [
            { weekday: 1, start: "09:00", end: "12:00" },
            { weekday: 2, start: "09:00", end: "12:00" },
          ],
        })
        .orThrow(),
    ).toBe(2);
    expect(calls[0]?.args).toEqual({
      tenant: "o1",
      item: { name: "Ann", tz: "Europe/Amsterdam", calendarId: null },
    });
    expect(calls[1]?.args["item"]).toEqual({
      name: "Cut",
      duration: "PT30M",
      bufferAfter: "PT15M",
      resourceKinds: ["staff"],
      step: null,
    });
    expect(calls[2]?.args["source"]).toEqual({
      hours: [
        { weekday: 1, start: "09:00", end: "12:00" },
        { weekday: 2, start: "09:00", end: "12:00" },
      ],
    });
  });

  it("adds and deletes exceptions", async () => {
    const { calls, bookings } = recorder({
      create_booking_exception: { id: "e1" },
      delete_booking_exception: true,
    });

    await bookings
      .addException({
        resourceId: "r1",
        exception: {
          startsAt: at("2030-03-04T08:00:00Z"),
          endsAt: at("2030-03-04T10:00:00Z"),
        },
      })
      .orThrow();

    expect(await bookings.deleteException("e1").orThrow()).toBe(true);
    expect(calls[0]?.args).toEqual({
      resource: "r1",
      starts_at: "2030-03-04T08:00:00Z",
      ends_at: "2030-03-04T10:00:00Z",
      available: false,
      reason: null,
    });
  });

  it("parses slots with their local start", async () => {
    const { calls, bookings } = recorder({ available_slots: [SLOT] });

    const [slot] = await bookings
      .availableSlots({ serviceId: "s1", range, tz: "Europe/Amsterdam" })
      .orThrow();

    expect(slot?.startsAt.toString()).toBe("2030-03-04T08:00:00Z");
    expect(slot?.localStart.toString()).toBe("2030-03-04T09:00:00");
    expect(slot?.seats).toBe(1);
    expect(calls[0]?.args).toEqual({
      service: "s1",
      range_start: "2030-03-04T00:00:00Z",
      range_end: "2030-03-05T00:00:00Z",
      tz: "Europe/Amsterdam",
      resource: null,
      party: 1,
    });
  });

  it("holds, confirms, cancels and lists bookings", async () => {
    const { calls, bookings } = recorder({
      hold_booking: { ...BOOKING, accessToken: "t".repeat(48) },
      confirm_booking: { ...BOOKING, status: "confirmed", holdExpiresAt: null },
      cancel_booking: { ...BOOKING, status: "cancelled", cancelReason: "ill" },
      list_bookings: [BOOKING],
    });

    const held = await bookings
      .hold({
        serviceId: "s1",
        resourceId: "r1",
        startsAt: at("2030-03-04T08:00:00Z"),
        customer: { name: "Bo" },
      })
      .orThrow();

    expect(held.accessToken).toHaveLength(48);
    expect(held.status).toBe("hold");
    expect(held.holdExpiresAt?.toString()).toBe("2030-03-04T07:10:00Z");
    expect(held).not.toHaveProperty("notes");
    expect(calls[0]?.args).toEqual({
      service: "s1",
      resource: "r1",
      starts_at: "2030-03-04T08:00:00Z",
      customer: { name: "Bo" },
      confirm: false,
      party: 1,
    });
    expect((await bookings.confirm("b1").orThrow()).status).toBe("confirmed");
    expect(
      (await bookings.cancel({ bookingId: "b1", reason: "ill" }).orThrow())
        .cancelReason,
    ).toBe("ill");
    expect(
      await bookings.list({ organizationId: "o1", range }).orThrow(),
    ).toHaveLength(1);
    expect(calls.at(-1)?.args["resource"]).toBeNull();
  });

  it("books with a reminder in one call", async () => {
    const { calls, bookings } = recorder({
      book_with_reminder: {
        booking: {
          ...BOOKING,
          status: "confirmed",
          accessToken: "t".repeat(48),
        },
        reminder: { id: "rem1" },
      },
    });

    const result = await bookings
      .holdWithReminder({
        serviceId: "s1",
        resourceId: "r1",
        startsAt: at("2030-03-04T08:00:00Z"),
        customer: { name: "Bo" },
        reminder: 60,
      })
      .orThrow();

    expect(result.booking.id).toBe("b1");
    expect(result.reminder).toEqual({ id: "rem1", fields: {} });
    expect(calls).toEqual([
      {
        fn: "book_with_reminder",
        args: {
          service: "s1",
          resource: "r1",
          starts_at: "2030-03-04T08:00:00Z",
          customer: { name: "Bo" },
          offset_minutes: 60,
        },
      },
    ]);
  });

  it("fills in a missing seat count and cancel reason", async () => {
    const { seat: _seat, ...seatless } = BOOKING;
    const { seats: _seats, ...open } = SLOT;

    const { calls, bookings } = recorder({
      cancel_booking: { ...seatless, status: "cancelled" },
      available_slots: [open],
    });

    expect((await bookings.cancel({ bookingId: "b1" }).orThrow()).seat).toBe(1);
    expect(calls[0]?.args).toEqual({ booking: "b1", reason: null });

    const [slot] = await bookings
      .availableSlots({ serviceId: "s1", range })
      .orThrow();

    expect(slot?.seats).toBe(0);
  });

  it("runs the expire job on the service transport", async () => {
    const userCalls: string[] = [];
    const serviceCalls: string[] = [];

    const bookings = createBookings({
      transport: {
        call: (_schema, fn) => {
          userCalls.push(fn);

          return Promise.resolve(0);
        },
      },
      service: {
        call: (_schema, fn) => {
          serviceCalls.push(fn);

          return Promise.resolve(3);
        },
      },
    });

    expect(await bookings.expireHolds().orThrow()).toBe(3);

    await bookings.job({}, {} as never, new AbortController().signal);

    expect(serviceCalls).toEqual([
      "expire_booking_holds",
      "expire_booking_holds",
    ]);
    expect(userCalls).toEqual([]);
  });

  it("calls the public functions with the token", async () => {
    const { calls, bookings } = recorder({
      public_booking_service: {
        id: "s1",
        name: "Cut",
        duration: "00:30:00",
        resources: [{ id: "r1", name: "Ann", kind: "staff", tz: "UTC" }],
      },
      public_available_slots: [SLOT],
      public_hold_booking: { ...BOOKING, accessToken: "a".repeat(48) },
      public_change_booking: { ...BOOKING, status: "cancelled" },
    });

    const service = await bookings.public.service("tok").orThrow();

    expect(service.resources[0]?.name).toBe("Ann");

    await bookings.public.slots({ token: "tok", range }).orThrow();
    await bookings.public
      .hold({
        token: "tok",
        resourceId: "r1",
        startsAt: at("2030-03-04T08:00:00Z"),
        customer: { name: "Guest", email: "g@example.test" },
      })
      .orThrow();
    await bookings.public
      .confirm({ bookingId: "b1", accessToken: "a".repeat(48) })
      .orThrow();
    await bookings.public
      .cancel({ bookingId: "b1", accessToken: "a".repeat(48) })
      .orThrow();

    expect(calls.map((call) => call.fn)).toEqual([
      "public_booking_service",
      "public_available_slots",
      "public_hold_booking",
      "public_change_booking",
      "public_change_booking",
    ]);
    expect(calls[3]?.args["to_status"]).toBe("confirmed");
    expect(calls[4]?.args["to_status"]).toBe("cancelled");
  });

  it("books a party and reads the combined slot", async () => {
    const { calls, bookings } = recorder({
      available_slots: [{ ...SLOT, seats: 4, combinedResourceIds: ["r2"] }],
      hold_booking: {
        ...BOOKING,
        partySize: 4,
        awaiting: "deposit",
        accessToken: "t",
      },
      set_booking_resource_links: 1,
    });

    expect(
      await bookings
        .linkResources({ resourceId: "r1", linkedResourceIds: ["r2"] })
        .orThrow(),
    ).toBe(1);

    const [slot] = await bookings
      .availableSlots({ serviceId: "s1", range, partySize: 4 })
      .orThrow();

    expect(slot?.combinedResourceIds).toEqual(["r2"]);

    const held = await bookings
      .hold({
        serviceId: "s1",
        resourceId: "r1",
        startsAt: at(SLOT.startsAt),
        partySize: 4,
      })
      .orThrow();

    expect(held).toMatchObject({ partySize: 4, awaiting: "deposit" });
    expect(calls.map((call) => call.args["party"])).toEqual([undefined, 4, 4]);
    expect(calls[0]?.args["linked"]).toEqual(["r2"]);
  });

  it("saves a policy with durations as strings and reads it back", async () => {
    const policy = {
      serviceId: "s1",
      confirmation: "manual",
      autoConfirmBps: 10_000,
      depositAmount: "1500",
      currency: "EUR",
      unpaidHoldFor: "02:00:00",
      cancelWindow: "1 day",
      lateCancel: "refuse",
      lateCancelFee: "0",
      noShowFee: "500",
      waitlist: true,
      offerFor: "02:00:00",
      waitlistLock: "01:00:00",
    };

    const { calls, bookings } = recorder({ save_booking_policy: policy });

    const saved = await bookings
      .savePolicy({
        serviceId: "s1",
        policy: {
          depositAmount: 1500n,
          currency: "EUR",
          unpaidHoldFor: Temporal.Duration.from({ hours: 2 }),
          lateCancel: "refuse",
        },
      })
      .orThrow();

    expect(calls[0]?.args).toEqual({
      service: "s1",
      policy: {
        depositAmount: "1500",
        currency: "EUR",
        unpaidHoldFor: "PT2H",
        lateCancel: "refuse",
      },
    });
    expect(saved).toMatchObject({
      confirmation: "manual",
      depositAmount: 1500n,
      noShowFee: 500n,
      lateCancel: "refuse",
      waitlist: true,
    });
    expect(saved.unpaidHoldFor.hours).toBe(2);
  });

  it("lists and settles charges", async () => {
    const charge = {
      id: "c1",
      bookingId: "b1",
      kind: "deposit",
      amount: "1500",
      currency: "EUR",
      status: "paid",
      reference: "pi_1",
      createdAt: "2030-03-04T07:00:00+00:00",
      settledAt: "2030-03-04T07:05:00+00:00",
    };

    const { calls, bookings } = recorder({
      list_booking_charges: [{ ...charge, status: "due", settledAt: null }],
      settle_booking_charge: charge,
      mark_booking_no_show: {
        ...BOOKING,
        status: "confirmed",
        noShowAt: "2030-03-04T08:20:00+00:00",
      },
    });

    const [due] = await bookings.charges("b1").orThrow();

    expect(due).toMatchObject({
      kind: "deposit",
      status: "due",
      amount: { amount: 1500n, currency: "EUR" },
    });
    expect(due?.settledAt).toBeUndefined();

    expect(
      await bookings
        .settleCharge({ chargeId: "c1", status: "paid", reference: "pi_1" })
        .orThrow(),
    ).toMatchObject({ status: "paid", reference: "pi_1" });
    expect(calls[1]?.args).toEqual({
      charge: "c1",
      to_status: "paid",
      reference: "pi_1",
    });

    const missed = await bookings.markNoShow("b1").orThrow();

    expect(missed.noShowAt?.toString()).toBe("2030-03-04T08:20:00Z");
  });

  it("joins the waitlist and claims an offer with its token", async () => {
    const entry = {
      id: "w1",
      serviceId: "s1",
      resourceId: null,
      startsAt: "2030-03-04T08:00:00+00:00",
      partySize: 2,
      customerName: "Bo",
      customerEmail: "bo@example.test",
      customerUserId: null,
      status: "waiting",
      offerExpiresAt: null,
      bookingId: null,
      createdAt: "2030-03-04T07:00:00+00:00",
    };

    const { calls, bookings } = recorder({
      join_booking_waitlist: entry,
      list_booking_waitlist: [{ ...entry, status: "offered", bookingId: "b1" }],
      issue_booking_waitlist_token: "a".repeat(48),
      claim_booking_waitlist_offer: {
        ...BOOKING,
        status: "confirmed",
        holdExpiresAt: null,
        accessToken: "t2",
      },
    });

    const joined = await bookings.waitlist
      .join({ serviceId: "s1", startsAt: at(SLOT.startsAt), partySize: 2 })
      .orThrow();

    expect(joined).toMatchObject({ status: "waiting", partySize: 2 });
    expect(joined.resourceId).toBeUndefined();

    const [offered] = await bookings.waitlist
      .list({ serviceId: "s1" })
      .orThrow();

    expect(offered).toMatchObject({ status: "offered", bookingId: "b1" });

    const token = await bookings.waitlist.issueToken("w1").orThrow();
    const claimed = await bookings.waitlist.claim(token).orThrow();

    expect(claimed).toMatchObject({ status: "confirmed", accessToken: "t2" });
    expect(calls.map((call) => call.fn)).toEqual([
      "join_booking_waitlist",
      "list_booking_waitlist",
      "issue_booking_waitlist_token",
      "claim_booking_waitlist_offer",
    ]);
    expect(calls[0]?.args).toMatchObject({ party: 2, resource: null });
  });

  it("reads policy defaults, lists and the public waitlist", async () => {
    const entry = {
      id: "w1",
      serviceId: "s1",
      resourceId: "r1",
      startsAt: "2030-03-04T08:00:00+00:00",
      status: "withdrawn",
      createdAt: "2030-03-04T07:00:00+00:00",
    };

    const { calls, bookings } = recorder({
      get_booking_policy: {
        serviceId: "s1",
        confirmation: "auto",
        unpaidHoldFor: "24:00:00",
        cancelWindow: "00:00:00",
        offerFor: "02:00:00",
        waitlistLock: "01:00:00",
        currency: null,
      },
      leave_booking_waitlist: entry,
      list_booking_waitlist: [entry],
      public_join_booking_waitlist: { ...entry, status: "waiting" },
      list_booking_services: [
        {
          id: "s1",
          name: "Class",
          duration: "01:00:00",
          bufferBefore: "00:00:00",
          bufferAfter: "00:00:00",
          resourceKinds: null,
          horizon: "30 days",
          maxParty: 6,
          active: true,
        },
      ],
      list_booking_resources: [
        {
          id: "r1",
          name: "Arena A",
          kind: "arena",
          capacity: 3,
          tz: "UTC",
          active: true,
          linkedResourceIds: ["r2"],
        },
        { id: "r2", name: "Arena B", kind: "arena", capacity: 3, tz: "UTC" },
      ],
      available_slots: [SLOT],
      hold_booking: {
        ...BOOKING,
        partySize: 2,
        awaiting: "elsewhere",
        accessToken: "t",
      },
    });

    const policy = await bookings.policy("s1").orThrow();

    expect(policy).toMatchObject({
      autoConfirmBps: 10_000,
      depositAmount: 0n,
      lateCancel: "fee",
      waitlist: false,
    });
    expect(policy.currency).toBeUndefined();

    expect((await bookings.waitlist.leave("w1").orThrow()).status).toBe(
      "withdrawn",
    );

    const [listed] = await bookings.waitlist
      .list({ serviceId: "s1", startsAt: at(SLOT.startsAt) })
      .orThrow();

    expect(listed).toMatchObject({ resourceId: "r1", partySize: 1 });

    await bookings.public
      .joinWaitlist({
        token: "t",
        startsAt: at(SLOT.startsAt),
        customer: { name: "Bo", email: "bo@example.test" },
        resourceId: "r1",
      })
      .orThrow();

    const [service] = await bookings
      .services({ organizationId: "o1" })
      .orThrow();

    expect(service?.horizon?.days).toBe(30);
    expect(service?.maxParty).toBe(6);
    expect(service?.resourceKinds).toEqual([]);

    const [linked, alone] = await bookings
      .resources({ organizationId: "o1" })
      .orThrow();

    expect(linked?.linkedResourceIds).toEqual(["r2"]);
    expect(alone?.linkedResourceIds).toEqual([]);

    const booked = await bookings
      .book({ serviceId: "s1", startsAt: at(SLOT.startsAt), partySize: 2 })
      .orThrow();

    expect(booked.partySize).toBe(2);
    expect(booked.awaiting).toBeUndefined();

    const [slot] = await bookings
      .availableSlots({ serviceId: "s1", range })
      .orThrow();

    expect(slot?.combinedResourceIds).toEqual([]);
    expect(
      calls.find((call) => call.fn === "public_join_booking_waitlist")?.args,
    ).toMatchObject({ party: 1, resource: "r1" });
    expect(
      calls.find((call) => call.fn === "list_booking_waitlist")?.args[
        "starts_at"
      ],
    ).toBe("2030-03-04T08:00:00Z");
    expect(
      calls.find((call) => call.fn === "hold_booking")?.args["party"],
    ).toBe(2);
  });

  it("keeps a null currency in a policy change", async () => {
    const { calls, bookings } = recorder({
      save_booking_policy: {
        serviceId: "s1",
        unpaidHoldFor: "24:00:00",
        cancelWindow: "00:00:00",
        offerFor: "02:00:00",
        waitlistLock: "01:00:00",
      },
    });

    await bookings
      .savePolicy({
        serviceId: "s1",
        policy: { currency: null, cancelWindow: "P1D" },
      })
      .orThrow();

    expect(calls[0]?.args["policy"]).toEqual({
      currency: null,
      cancelWindow: "P1D",
    });
  });

  it("returns database errors as results", async () => {
    const { bookings } = recorder({
      hold_booking: Object.assign(new Error("slot taken"), {
        code: "23P01",
        hint: "BOOKING_SLOT_UNAVAILABLE",
      }),
    });

    const result = await bookings.hold({
      serviceId: "s1",
      resourceId: "r1",
      startsAt: at("2030-03-04T08:00:00Z"),
    });

    expect(result.ok ? undefined : result.error.kind).toBe("exclusion");
  });
});

describe("bookings client edge cases", () => {
  const SERVICE = {
    id: "s1",
    name: "Class",
    duration: "01:00:00",
    bufferBefore: "00:00:00",
    bufferAfter: "00:00:00",
    resourceKinds: null,
    horizon: "30 days",
    maxParty: 6,
    active: true,
  };

  const RESOURCE = {
    id: "r1",
    name: "Arena A",
    kind: "arena",
    capacity: 3,
    tz: "UTC",
    active: true,
  };

  it("reads a slot's combined resources and drops undefined customer keys", async () => {
    const { calls, bookings } = recorder({
      available_slots: [{ ...SLOT, combinedResourceIds: ["r1", 2] }],
      join_booking_waitlist: {},
    });

    const [slot] = await bookings
      .availableSlots({ serviceId: "s1", range })
      .orThrow();

    expect(slot?.combinedResourceIds).toEqual(["r1", "2"]);

    await bookings.waitlist.join({
      serviceId: "s1",
      startsAt: at(SLOT.startsAt),
      // SAFETY: a caller may still pass undefined at runtime; the item drops it.
      customer: { name: "Bo", notes: undefined } as never,
    });

    expect(calls[1]?.args).toMatchObject({
      customer: { name: "Bo" },
      party: 1,
      resource: null,
    });
    expect(calls[1]?.args["customer"]).not.toHaveProperty("notes");
  });

  it("settles a charge without a reference", async () => {
    const { calls, bookings } = recorder({ settle_booking_charge: {} });

    await bookings.settleCharge({ chargeId: "c1", status: "waived" });

    expect(calls[0]?.args).toEqual({
      charge: "c1",
      to_status: "waived",
      reference: null,
    });
  });

  it("archives and restores a booking", async () => {
    const { calls, bookings } = recorder({
      archive_booking: BOOKING,
      restore_booking: BOOKING,
    });

    expect((await bookings.archive("b1").orThrow()).id).toBe("b1");
    expect((await bookings.restore("b1").orThrow()).id).toBe("b1");
    expect(calls.map((call) => [call.fn, call.args])).toEqual([
      ["archive_booking", { booking: "b1" }],
      ["restore_booking", { booking: "b1" }],
    ]);
  });

  it("lists a customer's bookings for the tenant", async () => {
    const { calls, bookings } = recorder(
      { list_bookings_for_customer: [BOOKING] },
      { tenant: () => "o1" },
    );

    const rows = await bookings
      .forCustomer({ subject: { type: "user", id: "u1" }, limit: 5 })
      .orThrow();

    expect(rows.map((row) => row.id)).toEqual(["b1"]);
    expect(calls[0]?.args).toEqual({
      tenant: "o1",
      customer: "u1",
      page_size: 5,
    });
  });

  it("builds a booking page, asking for slots only when a service and range are given", async () => {
    const { calls, bookings } = recorder({
      list_booking_services: [SERVICE],
      list_booking_resources: [RESOURCE],
      available_slots: [SLOT],
    });

    const bare = await bookings.page({ organizationId: "o1" }).orThrow();

    expect(bare.slots).toEqual([]);
    expect(bare.services[0]?.id).toBe("s1");
    expect(bare.resources[0]?.id).toBe("r1");
    expect(calls.map((call) => call.fn)).not.toContain("available_slots");

    const full = await bookings
      .page({
        organizationId: "o1",
        serviceId: "s1",
        range,
        tz: "Europe/Amsterdam",
        resourceId: "r1",
      })
      .orThrow();

    expect(full.slots).toHaveLength(1);
    expect(calls.find((call) => call.fn === "available_slots")?.args).toEqual({
      service: "s1",
      range_start: String(range.from),
      range_end: String(range.until),
      tz: "Europe/Amsterdam",
      resource: "r1",
      party: 1,
    });
  });

  it.each([
    [
      "list_booking_services",
      { list_booking_resources: [], available_slots: [] },
    ],
    [
      "list_booking_resources",
      { list_booking_services: [], available_slots: [] },
    ],
    [
      "available_slots",
      { list_booking_services: [], list_booking_resources: [] },
    ],
  ])("fails the page when %s fails", async (failing, rest) => {
    const { bookings } = recorder({
      ...rest,
      [failing]: new Error(`${failing} down`),
    });

    const result = await bookings.page({
      organizationId: "o1",
      serviceId: "s1",
      range,
    });

    expect(result.ok).toBe(false);
    expect(!result.ok && result.error.message).toContain(`${failing} down`);
  });

  it("joins the public waitlist with and without a resource", async () => {
    const { calls, bookings } = recorder({ public_join_booking_waitlist: {} });

    const input = {
      token: "tok",
      startsAt: at(SLOT.startsAt),
      customer: { name: "Guest", email: "g@example.test" },
    };

    await bookings.public.joinWaitlist({ ...input, resourceId: "r1" });
    await bookings.public.joinWaitlist(input);

    expect(calls.map((call) => call.args["resource"])).toEqual(["r1", null]);
  });

  it("holds and confirms in one public call, and stops when the hold fails", async () => {
    const token = "a".repeat(48);

    const { calls, bookings } = recorder({
      public_hold_booking: { ...BOOKING, accessToken: token },
      public_change_booking: { ...BOOKING, status: "confirmed" },
    });

    const confirmed = await bookings.public
      .book({
        token: "tok",
        resourceId: "r1",
        startsAt: at(SLOT.startsAt),
        customer: { name: "Guest", email: "g@example.test" },
      })
      .orThrow();

    expect(confirmed.status).toBe("confirmed");
    expect(calls[1]?.args).toMatchObject({ to_status: "confirmed" });

    const failing = recorder({ public_hold_booking: new Error("taken") });

    const result = await failing.bookings.public.book({
      token: "tok",
      resourceId: "r1",
      startsAt: at(SLOT.startsAt),
      customer: { name: "Guest", email: "g@example.test" },
    });

    expect(result.ok).toBe(false);
    expect(failing.calls.map((call) => call.fn)).toEqual([
      "public_hold_booking",
    ]);
  });

  it("books the free resource for a slot, or fails when none is free", async () => {
    const { calls, bookings } = recorder({
      available_slots: [{ ...SLOT, resourceId: "r9" }],
      hold_booking: { ...BOOKING, accessToken: "t" },
    });

    await bookings
      .book({ serviceId: "s1", startsAt: at(SLOT.startsAt) })
      .orThrow();

    expect(calls[1]?.args).toMatchObject({ resource: "r9", confirm: true });

    const none = await bookings.book({
      serviceId: "s1",
      startsAt: at("2030-03-04T12:00:00Z"),
    });

    expect(!none.ok && none.error.kind).toBe("not_found");

    const down = await recorder({
      available_slots: new Error("slots down"),
    }).bookings.book({ serviceId: "s1", startsAt: at(SLOT.startsAt) });

    expect(!down.ok && down.error.message).toContain("slots down");
  });

  it("reads the reminder's extra fields, and books a named resource without looking up slots", async () => {
    const { calls, bookings } = recorder({
      book_with_reminder: {
        booking: { ...BOOKING, accessToken: "t".repeat(48) },
        reminder: { id: "rem1", fields: { channel: "sms" } },
      },
      hold_booking: { ...BOOKING, accessToken: "t" },
    });

    const result = await bookings
      .holdWithReminder({
        serviceId: "s1",
        resourceId: "r1",
        startsAt: at(SLOT.startsAt),
        customer: { name: "Bo" },
        reminder: 30,
      })
      .orThrow();

    expect(result.reminder.fields).toEqual({ channel: "sms" });

    await bookings
      .book({ serviceId: "s1", startsAt: at(SLOT.startsAt), resourceId: "r1" })
      .orThrow();

    expect(calls.map((call) => call.fn)).toEqual([
      "book_with_reminder",
      "hold_booking",
    ]);
  });

  it("gives an after hook's error to the logger", async () => {
    const errors: string[] = [];

    const logger = {
      debug: () => {},
      info: () => {},
      warn: () => {},
      error: (message: string) => errors.push(message),
    };

    const { bookings } = recorder(
      { archive_booking: BOOKING },
      {
        logger,
        hooks: {
          archive: {
            after: () => {
              throw new Error("hook broke");
            },
          },
        },
      },
    );

    expect((await bookings.archive("b1").orThrow()).id).toBe("b1");
    expect(errors).toEqual(["bookings.archive after hook threw"]);
  });
});

describe("booking adapters", () => {
  it("turns bookings into resource-view events and drops cancelled ones", async () => {
    const { bookings } = recorder({
      list_bookings: [
        BOOKING,
        { ...BOOKING, id: "b2", status: "confirmed", customerName: null },
        { ...BOOKING, id: "b3", status: "cancelled" },
      ],
    });

    const rows = await bookings.list({ organizationId: "o1", range }).orThrow();

    const events = toEventCalendarBookings(rows, {
      colorOf: (booking) =>
        booking.status === "confirmed" ? "emerald" : undefined,
    });

    expect(
      events.map((event) => [event.id, event.title, event.resourceId]),
    ).toEqual([
      ["b1", "Bo", "r1"],
      ["b2", "Booking", "r1"],
    ]);
    expect(events[0]?.readOnly).toBe(true);
    expect(events[1]?.color).toBe("emerald");
    expect(events[0]?.start.toISOString()).toBe("2030-03-04T08:00:00.000Z");
  });

  it("groups slots by local day in start order", async () => {
    const { bookings } = recorder({
      available_slots: [
        {
          ...SLOT,
          startsAt: "2030-03-05T08:00:00+00:00",
          localStart: "2030-03-05T09:00:00",
        },
        SLOT,
        {
          ...SLOT,
          startsAt: "2030-03-04T23:30:00+00:00",
          localStart: "2030-03-05T00:30:00",
        },
      ],
    });

    const days = slotsByDay(
      await bookings.availableSlots({ serviceId: "s1", range }).orThrow(),
    );

    expect([...days.keys()]).toEqual(["2030-03-04", "2030-03-05"]);
    expect(
      days.get("2030-03-05")?.map((slot) => slot.localStart.toString()),
    ).toEqual(["2030-03-05T00:30:00", "2030-03-05T09:00:00"]);
  });
});
