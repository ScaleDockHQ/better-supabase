import type { BlockOf } from "../define-block.ts";
import type { SlaEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { slaEvents } from "./events.ts";
import { slaSqlOptions } from "./options.ts";
import { slaBinding } from "./record-binding.ts";
import { createSla } from "./sla.ts";

/** The `sla` block's manifest (ADR 0029). */
export const slaBlock: BlockOf<
  "sla",
  typeof createSla,
  SlaEvents,
  Record<never, never>,
  never,
  typeof slaBinding
> = defineBlock({
  name: "sla",
  schedules: [
    {
      name: "check",
      cron: "* * * * *",
      runs: "check()",
      description: "Records the warnings and breaches of the running clocks.",
    },
  ],
  sql: ["sla"],
  options: { sla: slaSqlOptions },
  events: slaEvents,
  create: createSla,
  record: slaBinding,
  category: "work",
  entities: {
    sla_policy: { mutability: "editable", emits: { update: false } },
    sla_calendar: {
      mutability: "editable",
      emits: { update: false, delete: false },
    },
  },
  concerns: ["lifecycle"],
  description:
    "Service levels on any registered record: first response, next response and resolution clocks from a policy per type, priority and criteria, business hours with holiday calendars, pauses while the record waits, a failed flag that stays after a breach, and warnings and breaches a job records.",
  recipes: ["sla-badges"],
});
