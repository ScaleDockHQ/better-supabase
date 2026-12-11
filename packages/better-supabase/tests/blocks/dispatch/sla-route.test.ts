import { describe, expect, it } from "vitest";

import { createDispatch } from "../../../src/blocks/dispatch/index.ts";

const NOW = Temporal.Instant.from("2030-01-07T08:00:00Z");
const DAY = "2030-01-07";
const ids = ["a", "b", "c"];

const order = (id: string) => ({
  id,
  organizationId: "org-1",
  title: id,
  priority: "normal",
  status: "scheduled",
  technicianId: "t1",
  startsAt: "2030-01-07T09:00:00Z",
  endsAt: "2030-01-07T10:00:00Z",
  createdAt: "2030-01-07T07:00:00Z",
  updatedAt: "2030-01-07T07:00:00Z",
});

function setup() {
  const saved: { stop_plans: { id: string }[]; optimizer: string }[] = [];

  const dispatch = createDispatch({
    tenant: "org-1",
    transport: {
      call(_schema, fn, args) {
        if (fn === "technician_day") {
          return Promise.resolve({
            technicianId: "t1",
            date: DAY,
            stops: ids.map((id, index) => ({
              position: index + 1,
              workOrder: order(id),
            })),
          });
        }

        saved.push({
          stop_plans: args["stop_plans"] as { id: string }[],
          optimizer: String(args["optimizer"]),
        });

        return Promise.resolve({
          id: "r1",
          organizationId: "org-1",
          technicianId: "t1",
          routeDate: DAY,
          stops: ids,
        });
      },
    },
  });

  return { dispatch, saved };
}

const points = new Map(
  ids.map((id, index) => [
    id,
    { latitude: 52, longitude: 5.05 + index * 0.05 },
  ]),
);

describe("optimizeRoute with an SLA", () => {
  it("drives to the stop with the least SLA time left first", async () => {
    const { dispatch, saved } = setup();

    await dispatch
      .optimizeRoute({
        technicianId: "t1",
        day: Temporal.PlainDate.from(DAY),
        options: {
          locate: (workOrder) => points.get(workOrder.id),
          start: { latitude: 52, longitude: 5 },
          sla: {
            now: () => NOW,
            deadline: (workOrder) =>
              workOrder.id === "c" ? NOW.add({ minutes: 45 }) : undefined,
          },
        },
      })
      .orThrow();

    expect(saved[0]?.stop_plans.map((plan) => plan.id)).toEqual([
      "c",
      "b",
      "a",
    ]);
    expect(saved[0]?.optimizer).toBe("sla-weighted(nearest-neighbour)");
  });

  it("keeps the optimizer's order without an urgent stop", async () => {
    const { dispatch, saved } = setup();

    await dispatch
      .optimizeRoute({
        technicianId: "t1",
        day: Temporal.PlainDate.from(DAY),
        options: {
          locate: (workOrder) => points.get(workOrder.id),
          start: { latitude: 52, longitude: 5 },
          sla: { now: () => NOW, deadline: () => NOW.add({ hours: 72 }) },
        },
      })
      .orThrow();

    expect(saved[0]?.stop_plans.map((plan) => plan.id)).toEqual([
      "a",
      "b",
      "c",
    ]);
  });
});
