import { describe, expect, it } from "vitest";

import { leaveFeedIcs } from "../../../src/blocks/leave/leave-ics.ts";

const day = (text: string): Temporal.PlainDate => Temporal.PlainDate.from(text);

describe("leaveFeedIcs", () => {
  it("writes all-day leave with an exclusive DTEND and a stable UID", () => {
    const ics = leaveFeedIcs(
      {
        organizationId: "o",
        teamName: "Support",
        requests: [
          {
            id: "r1",
            name: "Jane",
            typeId: "t1",
            type: "Vacation",
            startsOn: day("2027-03-29"),
            endsOn: day("2027-03-31"),
            partial: "full",
            endPart: "morning",
            amount: 2.5,
            updatedAt: Temporal.Instant.from("2027-03-01T08:00:00Z"),
          },
        ],
        busy: [
          {
            id: "r2",
            name: "Sam",
            startsOn: day("2027-04-01"),
            endsOn: day("2027-04-01"),
            partial: "full",
            updatedAt: Temporal.Instant.from("2027-03-02T08:00:00Z"),
          },
        ],
      },
      { tz: "Europe/Amsterdam", domain: "app.test" },
    );

    expect(ics).toContain("X-WR-CALNAME:Support");
    expect(ics).toContain(
      "UID:leave-r1@app.test\r\nDTSTAMP:20270301T080000Z\r\nDTSTART;VALUE=DATE:20270329\r\nDTEND;VALUE=DATE:20270401\r\n",
    );
    expect(ics).toContain(
      "SUMMARY:Jane: Vacation\r\nDESCRIPTION:ends morning\r\n",
    );
    expect(ics).toContain("TRANSP:TRANSPARENT");
    expect(ics).toContain(
      "UID:leave-r2@app.test\r\nDTSTAMP:20270302T080000Z\r\nDTSTART;VALUE=DATE:20270401\r\nDTEND;VALUE=DATE:20270402\r\n",
    );
    expect(ics).toContain("SUMMARY:Sam: Out of office\r\n");
    expect(ics).not.toContain("VTIMEZONE");
  });
});
