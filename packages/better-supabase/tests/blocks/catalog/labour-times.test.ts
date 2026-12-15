import { describe, expect, it } from "vitest";

import {
  fakeLabourTimes,
  labourTimesOf,
  schedulePlans,
} from "../../../src/blocks/catalog/index.ts";

const SCHEDULE = [
  {
    title: "Oil service",
    everyDays: 365,
    labourCode: "L-100",
    labourMinutes: 45,
    parts: [{ name: "Oil filter", quantity: 1 }, { name: "Oil" }],
  },
  { title: "Timing belt", everyKm: 120_000 },
];

describe("labour time port", () => {
  it("searches times by code and description", async () => {
    const provider = labourTimesOf(
      fakeLabourTimes({
        times: [
          { code: "L-100", description: "Replace oil filter", minutes: 45 },
          {
            code: "L-200",
            description: "Replace brake pads front",
            minutes: 80,
          },
        ],
      }),
    );

    expect(await provider.search({ text: "brake" })).toEqual([
      { code: "L-200", description: "Replace brake pads front", minutes: 80 },
    ]);
    expect(await provider.search({ text: "l-1" })).toHaveLength(1);
    expect(await provider.search({})).toHaveLength(2);
  });

  it("returns the schedule for a plate in any notation, or none", async () => {
    const provider = fakeLabourTimes({ schedules: { "ab-12-cd": SCHEDULE } });

    expect(await provider.schedule("AB 12 CD")).toHaveLength(2);
    expect(await provider.schedule("ZZ99ZZ")).toEqual([]);
  });

  it("turns time-based schedule items into maintenance plans", () => {
    expect(schedulePlans(SCHEDULE, { assetId: "a1", leadDays: 14 })).toEqual([
      {
        title: "Oil service",
        kind: "time",
        everyDays: 365,
        assetId: "a1",
        leadDays: 14,
        parts: [{ name: "Oil filter", quantity: 1 }, { name: "Oil" }],
      },
    ]);
  });

  it("refuses a provider of another API version", () => {
    expect(() => labourTimesOf({ apiVersion: 2, name: "x" } as never)).toThrow(
      /API 2/u,
    );
  });
});
