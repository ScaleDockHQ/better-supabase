import type { BlockOf } from "../define-block.ts";
import type { TimeRulesEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { timeRulesEvents } from "./events.ts";
import { timeRuleProfileInputSchema } from "./schemas.ts";
import { createTimeRules } from "./time-rules.ts";

/** The `time-rules` block's manifest (ADR 0029). */
export const timeRulesBlock: BlockOf<
  "time-rules",
  typeof createTimeRules,
  TimeRulesEvents
> = defineBlock({
  name: "time-rules",
  sql: ["time-rules"],
  events: timeRulesEvents,
  schemas: { time_rule_profile: { input: timeRuleProfileInputSchema } },
  create: createTimeRules,
  category: "people",
  entities: {
    time_rule_profile: { mutability: "read-only" },
    time_rule_run: { mutability: "read-only" },
  },
  concerns: ["lifecycle"],
  description:
    "Profiles of ordered rules that turn logged hours into hour types and wage components by weekday, time band, public holiday and weekly total, with a break rule, a dry run that shows which rule claimed each stretch and how it differs from the last run, reversal by run, and totals that feed payroll export.",
});
