import type { BlockOf } from "../define-block.ts";
import type { SickLeaveEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { sickLeaveEvents } from "./events.ts";
import { reportSickInputSchema } from "./schemas.ts";
import { createSickLeave } from "./sick-leave.ts";

/** The `sick-leave` block's manifest (ADR 0029). */
export const sickLeaveBlock: BlockOf<
  "sick-leave",
  typeof createSickLeave,
  SickLeaveEvents
> = defineBlock({
  name: "sick-leave",
  sql: ["sick-leave"],
  events: sickLeaveEvents,
  schemas: { sick_leave_case: { input: reportSickInputSchema } },
  create: createSickLeave,
  category: "people",
  entities: { sick_leave_case: { mutability: "read-only" } },
  concerns: ["lifecycle"],
  description:
    "Sick leave cases per person with a partial-sickness share, an expected return, a history of changes and the working days a case covers net of public holidays. No diagnosis is stored.",
});
