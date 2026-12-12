import { describe, expect, it } from "vitest";

import { createAttendance } from "../../../src/blocks/attendance/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";

const OPEN = {
  id: "r1",
  organizationId: "org-1",
  userId: "u1",
  clockIn: AT,
  clockOut: null,
  breakSeconds: 0,
  workedSeconds: null,
  source: "web",
  location: null,
  note: null,
  correctedAt: null,
  correctionReason: null,
  createdAt: AT,
};

const CLOSED = {
  ...OPEN,
  clockOut: "2026-10-22T17:00:00Z",
  breakSeconds: 1800,
  workedSeconds: 23_400,
  location: "HQ",
  note: "n",
  correctedAt: AT,
  correctionReason: "forgot",
  fields: { badge: "x" },
};

function client() {
  const transport = fieldsTransport({
    clock_in: () => OPEN,
    clock_out: () => CLOSED,
    correct_attendance: () => CLOSED,
    list_attendance: () => [CLOSED, OPEN],
    attendance_summary: () => [
      {
        userId: "u1",
        on: "2026-12-25",
        workedSeconds: 100,
        records: 1,
        open: false,
        holiday: "Christmas Day",
      },
      {
        userId: "u1",
        on: "2026-12-26",
        workedSeconds: 0,
        records: 1,
        open: true,
        holiday: null,
      },
    ],
  });

  return {
    transport,
    attendance: createAttendance({ transport, tenant: "org-1" }),
  };
}

const day = (text: string) => Temporal.PlainDate.from(text);

describe("attendance", () => {
  it("clocks in with defaults and with a time", async () => {
    const { transport, attendance } = client();
    const open = await attendance.clockIn();

    await attendance.clockIn({
      userId: "u2",
      at: Temporal.Instant.from(AT),
      source: "kiosk",
      location: "HQ",
      note: "n",
    });

    expect(open.ok && open.data.clockOut).toBeUndefined();
    expect(open.ok && open.data.workedSeconds).toBeUndefined();
    expect(transport.calls[0]?.[1]).toMatchObject({
      source: "web",
      user_id: null,
    });
    expect(transport.calls[1]?.[1]).toMatchObject({
      source: "kiosk",
      user_id: "u2",
    });
  });

  it("clocks out, corrects and lists", async () => {
    const { transport, attendance } = client();
    const out = await attendance.clockOut({ breakSeconds: 1800 });
    await attendance.clockOut({ userId: "u1", at: Temporal.Instant.from(AT) });

    const fixed = await attendance.correct({
      recordId: "r1",
      clockIn: Temporal.Instant.from(AT),
      clockOut: Temporal.Instant.from("2026-10-22T17:00:00Z"),
      breakSeconds: 1800,
      reason: "forgot",
    });

    await attendance.correct({
      recordId: "r1",
      clockIn: Temporal.Instant.from(AT),
      reason: "open",
    });

    const listed = await attendance.list({
      from: day("2026-10-01"),
      to: day("2026-10-31"),
      userId: "u1",
      timeZone: "Europe/Berlin",
    });

    await attendance.list({ from: day("2026-10-01"), to: day("2026-10-31") });

    expect(out.ok && out.data.workedSeconds).toBe(23_400);
    expect(out.ok && out.data.correctionReason).toBe("forgot");
    expect(fixed.ok && fixed.data.location).toBe("HQ");
    expect(listed.ok && listed.data).toHaveLength(2);
    expect(transport.calls.map((call) => call[0])).toContain("list_attendance");
  });

  it("summarizes days with their holidays", async () => {
    const { attendance } = client();

    const days = await attendance.summary({
      from: day("2026-12-01"),
      to: day("2026-12-31"),
      country: "DE",
      region: "BY",
      userId: "u1",
      timeZone: "UTC",
    });

    const plain = await attendance.summary({
      from: day("2026-12-01"),
      to: day("2026-12-31"),
    });

    expect(days.ok && days.data[0]?.holiday).toBe("Christmas Day");
    expect(days.ok && days.data[1]?.holiday).toBeUndefined();
    expect(days.ok && days.data[1]?.open).toBe(true);
    expect(plain.ok).toBe(true);
  });

  it("needs a tenant", async () => {
    const attendance = createAttendance({ transport: fieldsTransport({}) });
    const result = await attendance.clockIn();

    expect(!result.ok && result.error.hint).toBe("TENANT_REQUIRED");
  });
});
