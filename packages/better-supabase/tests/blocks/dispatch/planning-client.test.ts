import { describe, expect, it } from "vitest";

import {
  createDispatch,
  planItemsOf,
} from "../../../src/blocks/dispatch/index.ts";

const PHASE = {
  id: "ph-1",
  workOrderId: "wo-1",
  position: 1,
  label: "Strip",
  hours: "4.00",
  resourceId: "r1",
};

const SECOND = {
  id: "ph-2",
  workOrderId: "wo-1",
  position: 2,
  label: "Paint",
  hours: "6.50",
  resourceId: null,
};

const DEPENDENCY = { workOrderId: "wo-2", dependsOn: "wo-1", behavior: "hold" };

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

describe("work order planning", () => {
  it("replaces phases and sets and removes a dependency", async () => {
    const fake = fakeTransport({
      save_work_order_phases: [PHASE, SECOND],
      set_work_order_dependency: DEPENDENCY,
      remove_work_order_dependency: true,
    });

    const dispatch = createDispatch({
      transport: fake.transport,
      tenant: "org-1",
    });

    const phases = await dispatch
      .setPhases({
        workOrderId: "wo-1",
        phases: [
          { label: "Strip", hours: 4, resourceId: "r1" },
          { label: "Paint", hours: 6.5 },
        ],
      })
      .orThrow();

    const dependency = await dispatch
      .setDependency({
        workOrderId: "wo-2",
        dependsOn: "wo-1",
        behavior: "hold",
      })
      .orThrow();

    await dispatch
      .setDependency({ workOrderId: "wo-2", dependsOn: "wo-1" })
      .orThrow();

    const removed = await dispatch
      .removeDependency({ workOrderId: "wo-2", dependsOn: "wo-1" })
      .orThrow();

    expect(phases[0]).toEqual({
      id: "ph-1",
      workOrderId: "wo-1",
      position: 1,
      label: "Strip",
      hours: "4.00",
      resourceId: "r1",
    });
    expect(phases[1]).not.toHaveProperty("resourceId");
    expect(dependency).toEqual(DEPENDENCY);
    expect(removed).toBe(true);
    expect(fake.calls).toEqual([
      [
        "save_work_order_phases",
        {
          order_id: "wo-1",
          phase_list: [
            { label: "Strip", hours: 4, resourceId: "r1" },
            { label: "Paint", hours: 6.5 },
          ],
        },
      ],
      [
        "set_work_order_dependency",
        { order_id: "wo-2", blocker_id: "wo-1", behavior: "hold" },
      ],
      [
        "set_work_order_dependency",
        { order_id: "wo-2", blocker_id: "wo-1", behavior: "warn" },
      ],
      [
        "remove_work_order_dependency",
        { order_id: "wo-2", blocker_id: "wo-1" },
      ],
    ]);
  });

  it("reads the plan inputs and turns them into planner items", async () => {
    const later = {
      id: "ph-3",
      workOrderId: "wo-2",
      position: 1,
      label: "Fit",
      hours: "2.00",
      resourceId: null,
    };

    const fake = fakeTransport({
      get_work_order_plan_inputs: {
        phases: [SECOND, PHASE, later],
        dependencies: [DEPENDENCY, { ...DEPENDENCY, dependsOn: "wo-9" }],
      },
    });

    const dispatch = createDispatch({
      transport: fake.transport,
      tenant: "org-1",
    });

    const inputs = await dispatch.planInputs().orThrow();
    const items = planItemsOf(inputs);

    expect(fake.calls).toEqual([
      ["get_work_order_plan_inputs", { tenant: "org-1" }],
    ]);
    expect(inputs.dependencies).toHaveLength(2);
    expect(items).toEqual([
      {
        id: "ph-2",
        hours: 6.5,
        phaseId: "wo-1",
        dependsOn: [{ itemId: "ph-1", behavior: "shift" }],
      },
      {
        id: "ph-1",
        hours: 4,
        phaseId: "wo-1",
        resourceId: "r1",
        dependsOn: [],
      },
      {
        id: "ph-3",
        hours: 2,
        phaseId: "wo-2",
        dependsOn: [{ itemId: "ph-2", behavior: "hold" }],
      },
    ]);
  });
});
