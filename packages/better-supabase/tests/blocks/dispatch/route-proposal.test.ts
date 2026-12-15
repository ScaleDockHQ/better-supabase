import { describe, expect, it } from "vitest";

import type { WorkOrder } from "../../../src/blocks/dispatch/index.ts";

import {
  createDispatch,
  proposeRoutes,
} from "../../../src/blocks/dispatch/index.ts";

const DAY = Temporal.PlainDate.from("2030-01-07");
const NOW = Temporal.Instant.from("2030-01-07T07:00:00Z");

function order(
  id: string,
  extra: Partial<WorkOrder> & { readonly east?: number } = {},
): WorkOrder & { readonly east: number } {
  return {
    id,
    organizationId: "org-1",
    title: id,
    priority: "normal",
    status: "scheduled",
    createdAt: NOW,
    updatedAt: NOW,
    fields: {},
    east: 0.05,
    ...extra,
  };
}

const locate = (workOrder: WorkOrder) => {
  const east = (workOrder as WorkOrder & { east?: number }).east;

  return east === undefined || east < 0
    ? undefined
    : { latitude: 52, longitude: 5 + east };
};

describe("proposeRoutes", () => {
  it("orders each technician's work orders and lists what it could not place", async () => {
    const proposal = await proposeRoutes({
      day: DAY,
      workOrders: [
        order("far", { technicianId: "t1", east: 0.3 }),
        order("near", { technicianId: "t1", east: 0.1 }),
        order("other", { technicianId: "t2", east: 0.2 }),
        order("free"),
        order("nowhere", { technicianId: "t1", east: -1 }),
        order("done", { technicianId: "t1", status: "done" }),
      ],
      locate,
      start: () => ({ latitude: 52, longitude: 5 }),
    });

    expect(proposal.day).toBe(DAY);
    expect(proposal.routes.map((route) => route.technicianId)).toEqual([
      "t1",
      "t2",
    ]);
    expect(proposal.routes[0]?.stops.map((stop) => stop.id)).toEqual([
      "near",
      "far",
    ]);
    expect(proposal.routes[0]?.stops[0]?.travelMeters).toBeGreaterThan(0);
    expect(proposal.optimizer).toBe("nearest-neighbour");
    expect(proposal.unassigned).toEqual([
      { workOrderId: "free", reason: "no_technician" },
      { workOrderId: "nowhere", reason: "no_location" },
    ]);
  });

  it("leaves out the stops that end after the shift", async () => {
    const proposal = await proposeRoutes({
      day: DAY,
      workOrders: [
        order("a", { technicianId: "t1", east: 0.01 }),
        order("b", { technicianId: "t1", east: 0.02 }),
        order("c", { technicianId: "t1", east: 0.03 }),
      ],
      locate,
      start: () => ({ latitude: 52, longitude: 5 }),
      durationMinutes: () => 60,
      shift: () => ({
        startsAt: Temporal.Instant.from("2030-01-07T08:00:00Z"),
        endsAt: Temporal.Instant.from("2030-01-07T10:30:00Z"),
      }),
    });

    expect(proposal.routes[0]?.stops.map((stop) => stop.id)).toEqual([
      "a",
      "b",
    ]);
    expect(proposal.routes[0]?.stops[0]?.arriveAt).toBeDefined();
    expect(proposal.unassigned).toEqual([
      { workOrderId: "c", reason: "over_capacity" },
    ]);
  });

  it("returns no route for a technician whose stops all fall outside the shift", async () => {
    const proposal = await proposeRoutes({
      day: DAY,
      workOrders: [order("a", { technicianId: "t1" })],
      locate,
      durationMinutes: () => 120,
      shift: () => ({
        startsAt: Temporal.Instant.from("2030-01-07T08:00:00Z"),
        endsAt: Temporal.Instant.from("2030-01-07T09:00:00Z"),
      }),
    });

    expect(proposal.routes).toEqual([]);
    expect(proposal.optimizer).toBe("nearest-neighbour");
    expect(proposal.unassigned).toHaveLength(1);
  });
});

const PROPOSAL = {
  id: "p1",
  organizationId: "org-1",
  routeDate: "2030-01-07",
  status: "proposed",
  routes: [
    {
      technicianId: "t1",
      optimizer: "nearest-neighbour",
      stops: [
        {
          id: "near",
          travelSeconds: 120,
          travelMeters: 1000,
          arriveAt: "2030-01-07T08:02:00Z",
        },
        { id: "far" },
      ],
    },
  ],
  unassigned: [{ workOrderId: "free", reason: "no_technician" }],
  optimizer: "nearest-neighbour",
  createdBy: "u1",
  createdAt: "2030-01-06T12:00:00Z",
  decidedBy: null,
  decidedAt: null,
  decisionNote: null,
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

describe("dispatch route proposals", () => {
  it("saves a proposal and reads it back with typed stops", async () => {
    const fake = fakeTransport({
      save_route_proposal: PROPOSAL,
      get_route_proposal: null,
      list_route_proposals: [PROPOSAL],
    });

    const dispatch = createDispatch({
      transport: fake.transport,
      tenant: "org-1",
    });

    const saved = await dispatch
      .saveRouteProposal({
        day: DAY,
        routes: [
          {
            technicianId: "t1",
            stops: [
              {
                id: "near",
                travelSeconds: 120,
                arriveAt: Temporal.Instant.from("2030-01-07T08:02:00Z"),
              },
            ],
          },
        ],
        unassigned: [{ workOrderId: "free", reason: "no_technician" }],
      })
      .orThrow();

    expect(saved.status).toBe("proposed");
    expect(saved.routes[0]?.stops[0]?.arriveAt?.toString()).toBe(
      "2030-01-07T08:02:00Z",
    );
    expect(saved.routes[0]?.stops[1]).toEqual({ id: "far" });
    expect(saved.decidedAt).toBeUndefined();
    expect(fake.calls[0]).toEqual([
      "save_route_proposal",
      {
        tenant: "org-1",
        route_date: "2030-01-07",
        routes: [
          {
            technicianId: "t1",
            stops: [
              {
                id: "near",
                travelSeconds: 120,
                arriveAt: "2030-01-07T08:02:00Z",
              },
            ],
          },
        ],
        unassigned: [{ workOrderId: "free", reason: "no_technician" }],
        optimizer: null,
      },
    ]);
    expect(await dispatch.routeProposal("p0").orThrow()).toBeUndefined();
    expect(
      await dispatch.routeProposals({ status: "proposed", day: DAY }).orThrow(),
    ).toHaveLength(1);
    expect(fake.calls[2]?.[1]).toEqual({
      tenant: "org-1",
      filters: { status: "proposed", routeDate: "2030-01-07" },
    });
  });

  it("approves a proposal, with the planner's edits when given", async () => {
    const fake = fakeTransport({
      decide_route_proposal: {
        ...PROPOSAL,
        status: "approved",
        decidedAt: "2030-01-06T13:00:00Z",
        decisionNote: "ok",
      },
    });

    const dispatch = createDispatch({
      transport: fake.transport,
      tenant: "org-1",
    });

    const decided = await dispatch
      .decideRouteProposal({
        id: "p1",
        approve: true,
        note: "ok",
        routes: [{ technicianId: "t1", stops: [{ id: "far" }] }],
      })
      .orThrow();

    expect(decided.status).toBe("approved");
    expect(decided.decisionNote).toBe("ok");
    expect(fake.calls[0]).toEqual([
      "decide_route_proposal",
      {
        proposal_id: "p1",
        approve: true,
        note: "ok",
        routes: [{ technicianId: "t1", stops: [{ id: "far" }] }],
      },
    ]);
  });
});
