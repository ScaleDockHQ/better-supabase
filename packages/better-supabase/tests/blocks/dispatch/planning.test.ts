import { describe, expect, it } from "vitest";

import {
  autoPlan,
  moveItem,
  workload,
} from "../../../src/blocks/dispatch/planning.ts";

const alice = { id: "alice" };
const bob = { id: "bob", skills: ["electric"] };

describe("autoPlan", () => {
  it("spreads an item over working days, skipping the weekend", () => {
    const plan = autoPlan({
      items: [{ id: "a", hours: 20 }],
      resources: [alice],
      from: "2027-03-04",
    });

    expect(plan.status).toBe("draft");
    expect(plan.placements[0]?.allocations).toEqual([
      { day: "2027-03-04", hours: 8 },
      { day: "2027-03-05", hours: 8 },
      { day: "2027-03-08", hours: 4 },
    ]);
  });

  it("starts an item after the items it depends on and fills free capacity", () => {
    const plan = autoPlan({
      items: [
        { id: "a", hours: 8 },
        { id: "b", hours: 8, dependsOn: [{ itemId: "a" }] },
        { id: "c", hours: 4 },
      ],
      resources: [alice],
      from: "2027-03-01",
    });

    const by = Object.fromEntries(plan.placements.map((p) => [p.itemId, p]));

    expect(by["a"]?.start).toBe("2027-03-01");
    expect(by["c"]?.start).toBe("2027-03-03");
    expect(by["b"]?.start).toBe("2027-03-02");
  });

  it("matches skills and reports what it cannot place", () => {
    const plan = autoPlan({
      items: [
        { id: "a", hours: 8, requires: ["electric"] },
        { id: "b", hours: 8, requires: ["welding"] },
        { id: "c", hours: 8, dependsOn: [{ itemId: "b" }] },
        { id: "x", hours: 8, dependsOn: [{ itemId: "y" }] },
        { id: "y", hours: 8, dependsOn: [{ itemId: "x" }] },
      ],
      resources: [alice, bob],
      from: "2027-03-01",
    });

    expect(plan.placements.find((p) => p.itemId === "a")?.resourceId).toBe(
      "bob",
    );
    expect(plan.unplanned).toContainEqual({
      itemId: "b",
      reason: "no_capable_resource",
    });
    expect(plan.unplanned).toContainEqual({
      itemId: "c",
      reason: "dependency_unplanned",
    });
    expect(plan.unplanned.some((u) => u.reason === "dependency_cycle")).toBe(
      true,
    );
  });

  it("gives up past the horizon", () => {
    const plan = autoPlan({
      items: [{ id: "a", hours: 100 }],
      resources: [alice],
      from: "2027-03-01",
      horizonDays: 5,
    });

    expect(plan.unplanned).toEqual([{ itemId: "a", reason: "no_capacity" }]);
  });
});

describe("moveItem", () => {
  const items = [
    { id: "a", hours: 8 },
    {
      id: "shift",
      hours: 8,
      dependsOn: [{ itemId: "a", behavior: "shift" as const }],
    },
    {
      id: "hold",
      hours: 8,
      dependsOn: [{ itemId: "a", behavior: "hold" as const }],
    },
    { id: "warn", hours: 8, dependsOn: [{ itemId: "a" }] },
  ];

  const resources = [alice, { id: "bob" }, { id: "carol" }];

  const base = autoPlan({
    items: [items[0] ?? { id: "a", hours: 8 }],
    resources: [alice],
    from: "2027-03-01",
  }).placements;

  const plan = [
    ...base,
    {
      itemId: "shift",
      resourceId: "bob",
      allocations: [{ day: "2027-03-02", hours: 8 }],
      start: "2027-03-02",
      end: "2027-03-02",
    },
    {
      itemId: "hold",
      resourceId: "carol",
      allocations: [{ day: "2027-03-02", hours: 8 }],
      start: "2027-03-02",
      end: "2027-03-02",
    },
    {
      itemId: "warn",
      resourceId: "bob",
      allocations: [{ day: "2027-03-03", hours: 8 }],
      start: "2027-03-03",
      end: "2027-03-03",
    },
  ];

  it("shifts, holds or warns per dependency", () => {
    const result = moveItem({
      items,
      resources,
      plan,
      itemId: "a",
      start: "2027-03-03",
    });

    const by = Object.fromEntries(result.placements.map((p) => [p.itemId, p]));

    expect(by["a"]?.start).toBe("2027-03-03");
    expect(by["shift"]?.start).toBe("2027-03-04");
    expect(result.shifted).toEqual(["shift"]);
    expect(result.held).toEqual(["hold"]);
    expect(result.warnings).toEqual([
      {
        itemId: "warn",
        code: "DISPATCH_DEPENDENCY_VIOLATED",
        otherItemId: "a",
      },
    ]);
  });

  it("warns and moves nothing when the item finds no room", () => {
    const result = moveItem({
      items,
      resources,
      plan,
      itemId: "a",
      start: "2027-03-03",
      horizonDays: -1,
    });

    expect(result.placements).toEqual([]);
    expect(result.warnings[0]?.code).toBe("DISPATCH_NO_CAPACITY");
  });
});

describe("workload", () => {
  it("flags periods over the threshold and reports the shortage in hours", () => {
    const entries = workload({
      resources: [alice],
      plan: [
        {
          itemId: "a",
          resourceId: "alice",
          allocations: [
            { day: "2027-03-01", hours: 8 },
            { day: "2027-03-02", hours: 8 },
          ],
          start: "2027-03-01",
          end: "2027-03-02",
        },
      ],
      from: "2027-03-01",
      to: "2027-03-14",
      thresholdBps: 3000,
    });

    expect(entries).toHaveLength(2);
    expect(entries[0]).toMatchObject({
      hours: 16,
      capacityHours: 40,
      overThreshold: true,
      shortageHours: 4,
      loadBps: 4000,
    });
    expect(entries[1]).toMatchObject({
      hours: 0,
      overThreshold: false,
      shortageHours: 0,
    });
  });

  it("flags hours in a week with no capacity", () => {
    const entries = workload({
      resources: [
        {
          id: "alice",
          offDays: [
            "2027-03-01",
            "2027-03-02",
            "2027-03-03",
            "2027-03-04",
            "2027-03-05",
          ],
        },
      ],
      plan: [
        {
          itemId: "a",
          resourceId: "alice",
          allocations: [{ day: "2027-03-01", hours: 5 }],
          start: "2027-03-01",
          end: "2027-03-01",
        },
      ],
      from: "2027-03-01",
      to: "2027-03-07",
      period: "week",
    });

    expect(entries[0]).toMatchObject({
      capacityHours: 0,
      shortageHours: 5,
      overThreshold: true,
    });
  });
});
