import type { EntitySchema } from "../entity-schema.ts";
import type { ProjectBudgetInput } from "./project-budgets.ts";

import { entitySchema, moneyField } from "../entity-schema.ts";

/** What `upsert` takes, with the bounds the SQL checks. */
export const projectBudgetInputSchema: EntitySchema<ProjectBudgetInput> =
  entitySchema<ProjectBudgetInput>({
    title: "ProjectBudgetInput",
    fields: {
      projectId: { kind: "uuid" },
      name: { kind: "string", optional: true, minLength: 1, maxLength: 200 },
      currency: { kind: "string", optional: true, minLength: 3, maxLength: 3 },
      hours: { kind: "number", optional: true, minimum: 0 },
      amount: { ...moneyField, optional: true },
      warnBps: {
        kind: "integer",
        optional: true,
        minimum: 1,
        maximum: 100_000,
      },
      stopBps: {
        kind: "integer",
        optional: true,
        minimum: 1,
        maximum: 100_000,
      },
      mode: {
        kind: "enum",
        values: ["ignore", "warn", "stop"],
        optional: true,
      },
      lines: {
        kind: "json",
        array: true,
        optional: true,
        description:
          "The budget's lines: `{ kind, label, taskId or userId, hours, amount }`. Replaces the ones it had.",
      },
      fields: {
        kind: "json",
        optional: true,
        description: "The extra columns to set.",
      },
    },
  });
