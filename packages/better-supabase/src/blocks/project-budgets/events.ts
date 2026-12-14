import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A project budget as its events carry it. */
export interface ProjectBudgetEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly projectId: string;
  readonly currency: string;
  readonly mode: "ignore" | "warn" | "stop";
}

/** A change order as its events carry it. */
export interface ChangeOrderEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly budgetId: string;
  readonly kind: "addition" | "reduction";
}

/** The events of the `project-budgets` block: type to data. */
export type ProjectBudgetsEvents = {
  readonly "project_budget.created": ProjectBudgetEventData;
  readonly "project_budget.updated": ProjectBudgetEventData;
  readonly "project_budget.deleted": ProjectBudgetEventData;
  readonly "change_order.created": ChangeOrderEventData;
  readonly "change_order.submitted": ChangeOrderEventData;
  readonly "change_order.approved": ChangeOrderEventData;
  readonly "change_order.rejected": ChangeOrderEventData;
};

/**
 * The `project-budgets` block's event types, for its manifest and
 * `onBlockEvent`.
 */
export const projectBudgetsEvents: Events<ProjectBudgetsEvents> = defineEvents({
  "project_budget.created": event<ProjectBudgetEventData>(),
  "project_budget.updated": event<ProjectBudgetEventData>(),
  "project_budget.deleted": event<ProjectBudgetEventData>(),
  "change_order.created": event<ChangeOrderEventData>(),
  "change_order.submitted": event<ChangeOrderEventData>(),
  "change_order.approved": event<ChangeOrderEventData>(),
  "change_order.rejected": event<ChangeOrderEventData>(),
});
