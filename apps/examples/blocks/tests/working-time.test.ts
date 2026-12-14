import "temporal-polyfill/global";
import { describe, expect, it } from "vitest";

import { rosterBadges, warnCareShift } from "../src/working-time.ts";

describe("rosterBadges", () => {
  it("counts the CAO and Working Hours Act violations per employee", () => {
    expect(
      rosterBadges([
        {
          id: "a",
          employeeId: "ann",
          start: "2026-04-06T07:00",
          end: "2026-04-06T17:00",
        },
        {
          id: "b",
          employeeId: "ann",
          start: "2026-04-06T22:00",
          end: "2026-04-07T05:00",
        },
        {
          id: "c",
          employeeId: "bob",
          start: "2026-04-06T09:00",
          end: "2026-04-06T17:00",
        },
      ]),
    ).toEqual({ ann: 2 });
  });
});

describe("warnCareShift", () => {
  it("warns about a 10-hour shift under the care CAO", () => {
    expect(
      warnCareShift([], {
        id: "a",
        employeeId: "ann",
        start: "2026-04-06T08:00",
        end: "2026-04-06T18:00",
      }),
    ).toEqual(["cao.shift_length"]);
  });
});
