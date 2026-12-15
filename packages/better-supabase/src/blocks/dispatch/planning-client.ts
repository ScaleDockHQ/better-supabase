import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { DependencyBehavior, PlanItem } from "./planning.ts";

import { optionalText, recordOf, recordsOf, textOf } from "../shared.ts";

/** One phase of a work order, measured in hours. */
export interface WorkOrderPhase {
  readonly id: string;
  readonly workOrderId: string;
  readonly position: number;
  readonly label: string;
  /** Hours as text with two decimals. */
  readonly hours: string;
  readonly resourceId?: string;
}

export interface WorkOrderPhaseInput {
  readonly label: string;
  /** Above zero. */
  readonly hours: number;
  readonly resourceId?: string;
}

/** A work order that starts after another ends. */
export interface WorkOrderDependency {
  readonly workOrderId: string;
  readonly dependsOn: string;
  readonly behavior: DependencyBehavior;
}

/** What the planner reads from the database. */
export interface WorkOrderPlanInputs {
  readonly phases: readonly WorkOrderPhase[];
  readonly dependencies: readonly WorkOrderDependency[];
}

/** The phase and dependency methods of the dispatch client. */
export interface DispatchPlanning {
  /** Replaces a work order's phases. Needs `dispatch.manage`. */
  setPhases(input: {
    readonly workOrderId: string;
    readonly phases: readonly WorkOrderPhaseInput[];
  }): AsyncResult<readonly WorkOrderPhase[]>;
  /**
   * Makes a work order depend on another. A loop fails with
   * `DISPATCH_WORK_ORDER_DEPENDENCY_LOOP`. Needs `dispatch.manage`.
   */
  setDependency(input: {
    readonly workOrderId: string;
    readonly dependsOn: string;
    readonly behavior?: DependencyBehavior;
  }): AsyncResult<WorkOrderDependency>;
  /** Removes a dependency; the result says whether there was one. */
  removeDependency(input: {
    readonly workOrderId: string;
    readonly dependsOn: string;
  }): AsyncResult<boolean>;
  /** Phases and dependencies of the organization, for `autoPlan`. */
  planInputs(): AsyncResult<WorkOrderPlanInputs>;
}

function phaseOf(value: unknown, fn: string): WorkOrderPhase {
  const row = recordOf(value, fn);
  const resourceId = optionalText(row["resourceId"]);

  return {
    id: textOf(row["id"]),
    workOrderId: textOf(row["workOrderId"]),
    position: Number(row["position"]),
    label: textOf(row["label"]),
    hours: textOf(row["hours"]),
    ...(resourceId === undefined ? {} : { resourceId }),
  };
}

function dependencyOf(value: unknown, fn: string): WorkOrderDependency {
  const row = recordOf(value, fn);

  return {
    workOrderId: textOf(row["workOrderId"]),
    dependsOn: textOf(row["dependsOn"]),
    // SAFETY: the SQL check allows exactly these values.
    behavior: textOf(row["behavior"]) as DependencyBehavior,
  };
}

/** The phase and dependency methods over a block call. */
export function planningMethods(
  call: BlockCall,
  tenant: () => AsyncResult<string>,
): DispatchPlanning {
  return {
    setPhases: ({ workOrderId, phases }) =>
      call(
        "save_work_order_phases",
        {
          order_id: workOrderId,
          phase_list: phases.map((phase) => ({
            label: phase.label,
            hours: phase.hours,
            ...(phase.resourceId === undefined
              ? {}
              : { resourceId: phase.resourceId }),
          })),
        },
        (value) =>
          recordsOf(value, "save_work_order_phases").map((row) =>
            phaseOf(row, "save_work_order_phases"),
          ),
      ),
    setDependency: ({ workOrderId, dependsOn, behavior }) =>
      call(
        "set_work_order_dependency",
        {
          order_id: workOrderId,
          blocker_id: dependsOn,
          behavior: behavior ?? "warn",
        },
        (value) => dependencyOf(value, "set_work_order_dependency"),
      ),
    removeDependency: ({ workOrderId, dependsOn }) =>
      call(
        "remove_work_order_dependency",
        { order_id: workOrderId, blocker_id: dependsOn },
        (value) => value === true,
      ),
    planInputs: () =>
      tenant().andThen((organizationId) =>
        call(
          "get_work_order_plan_inputs",
          { tenant: organizationId },
          (value) => {
            const row = recordOf(value, "get_work_order_plan_inputs");

            return {
              phases: recordsOf(
                row["phases"],
                "get_work_order_plan_inputs",
              ).map((phase) => phaseOf(phase, "get_work_order_plan_inputs")),
              dependencies: recordsOf(
                row["dependencies"],
                "get_work_order_plan_inputs",
              ).map((dep) => dependencyOf(dep, "get_work_order_plan_inputs")),
            };
          },
        ),
      ),
  };
}

/**
 * Turns phases and dependencies into planner items: one item per phase, each
 * phase after the one before it, and the first phase of a work order after the
 * last phase of the orders it depends on.
 */
export function planItemsOf(inputs: WorkOrderPlanInputs): readonly PlanItem[] {
  const byOrder = new Map<string, WorkOrderPhase[]>();

  for (const phase of inputs.phases) {
    byOrder.set(phase.workOrderId, [
      ...(byOrder.get(phase.workOrderId) ?? []),
      phase,
    ]);
  }

  for (const list of byOrder.values()) {
    list.sort((a, b) => a.position - b.position);
  }

  return inputs.phases.map((phase) => {
    const list = byOrder.get(phase.workOrderId) ?? [];
    const index = list.findIndex((each) => each.id === phase.id);
    const previous = list[index - 1];

    const dependsOn =
      previous === undefined
        ? inputs.dependencies
            .filter((dep) => dep.workOrderId === phase.workOrderId)
            .flatMap((dep) => {
              const last = byOrder.get(dep.dependsOn)?.at(-1);

              return last === undefined
                ? []
                : [{ itemId: last.id, behavior: dep.behavior }];
            })
        : [{ itemId: previous.id, behavior: "shift" as const }];

    return {
      id: phase.id,
      hours: Number(phase.hours),
      phaseId: phase.workOrderId,
      ...(phase.resourceId === undefined
        ? {}
        : { resourceId: phase.resourceId }),
      dependsOn,
    };
  });
}
