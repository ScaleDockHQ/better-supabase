import type { BlockOf } from "../define-block.ts";
import type { ProjectBudgetsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { projectBudgetsEvents } from "./events.ts";
import { createProjectBudgets } from "./project-budgets.ts";
import { projectBudgetInputSchema } from "./schemas.ts";

/** The `project-budgets` block's manifest (ADR 0029). */
export const projectBudgetsBlock: BlockOf<
  "project-budgets",
  typeof createProjectBudgets,
  ProjectBudgetsEvents
> = defineBlock({
  name: "project-budgets",
  sql: ["project-budgets"],
  events: projectBudgetsEvents,
  schemas: { project_budget: { input: projectBudgetInputSchema } },
  create: createProjectBudgets,
  category: "commerce",
  entities: { project_budget: { mutability: "read-only" } },
  concerns: ["lifecycle"],
  description:
    "Hours and money budgets per project with lines per work item or person, actuals from time entries at the rate card's cost and from invoiced time, warn and stop thresholds, a profitability view with margin, unbilled work ageing and a billing preview.",
});
