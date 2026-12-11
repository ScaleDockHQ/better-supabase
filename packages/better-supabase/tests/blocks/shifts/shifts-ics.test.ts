import { describe, expect, it } from "vitest";

import type { Shift } from "../../../src/blocks/shifts/shifts.ts";

import { shiftFeedIcs } from "../../../src/blocks/shifts/shifts-ics.ts";

const at = (text: string): Temporal.Instant => Temporal.Instant.from(text);

const shift = (id: string, status: Shift["status"]): Shift => ({
  id,
  organizationId: "o",
  startsAt: at("2027-03-29T06:00:00Z"),
  endsAt: at("2027-03-29T14:00:00Z"),
  breakMinutes: 30,
  headcount: 1,
  requiredQualifications: [],
  status,
  updatedAt: at("2027-03-01T08:00:00Z"),
  fields: {},
});

describe("shiftFeedIcs", () => {
  it("writes shifts in the zone with stable UIDs and their status", () => {
    const ics = shiftFeedIcs(
      [shift("s1", "published"), shift("s2", "draft"), shift("s3", "canceled")],
      {
        tz: "Europe/Amsterdam",
        domain: "app.test",
        title: () => "Early",
        location: () => "Depot",
      },
    );

    expect(ics).toContain("BEGIN:VTIMEZONE\r\nTZID:Europe/Amsterdam");
    expect(ics).toContain(
      "UID:shift-s1@app.test\r\nDTSTAMP:20270301T080000Z\r\nDTSTART;TZID=Europe/Amsterdam:20270329T080000\r\nDTEND;TZID=Europe/Amsterdam:20270329T160000\r\n",
    );
    expect(ics).toContain(
      "SUMMARY:Early\r\nDESCRIPTION:Break: 30 minutes\r\nLOCATION:Depot\r\nSTATUS:CONFIRMED",
    );
    expect(ics).toContain("UID:shift-s2@app.test");
    expect(ics).toContain("STATUS:TENTATIVE");
    expect(ics).toContain("STATUS:CANCELLED");
  });
});
