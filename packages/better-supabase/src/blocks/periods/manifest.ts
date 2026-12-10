import type { BlockOf } from "../define-block.ts";
import type { PeriodsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { periodsEvents } from "./events.ts";
import { periodListSurface } from "./lists.ts";
import { createPeriods } from "./periods.ts";
import { periodInputSchema } from "./schemas.ts";

/** The `periods` block's manifest (ADR 0197). */
export const periodsBlock: BlockOf<
  "periods",
  typeof createPeriods,
  PeriodsEvents
> = defineBlock({
  name: "periods",
  sql: ["periods"],
  events: periodsEvents,
  schemas: { period: { input: periodInputSchema } },
  create: createPeriods,
  recipes: [],
  category: "commerce",
  entities: {
    period: {
      ...periodListSurface,
      mutability: "state-machine",
      emits: { create: true },
      permissions: {
        read: "periods.read",
        create: "periods.write",
        manage: "periods.manage",
        postClosing: "periods.post_closing",
      },
    },
  },
  concerns: ["lifecycle"],
  description:
    "Dated periods per kind with open, closing, locked and closed states, a lookup by date and a close protocol where blocks contribute close blockers and an on-close step.",
});
