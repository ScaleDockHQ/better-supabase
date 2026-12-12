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

/** The events of the `project-budgets` block: type to data. */
export type ProjectBudgetsEvents = {
  readonly "project_budget.created": ProjectBudgetEventData;
  readonly "project_budget.updated": ProjectBudgetEventData;
  readonly "project_budget.deleted": ProjectBudgetEventData;
};

/**
 * The `project-budgets` block's event types, for its manifest and
 * `onBlockEvent`.
 */
export const projectBudgetsEvents: Events<ProjectBudgetsEvents> = defineEvents({
  "project_budget.created": event<ProjectBudgetEventData>(),
  "project_budget.updated": event<ProjectBudgetEventData>(),
  "project_budget.deleted": event<ProjectBudgetEventData>(),
});
