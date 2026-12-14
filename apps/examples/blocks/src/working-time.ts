import type {
  WorkingTimeShift,
  WorkingTimeRuleSet,
} from "better-supabase/blocks/shifts";

import {
  checkWorkingTime,
  DUTCH_WORKING_TIME_RULES,
  warnPlannedShift,
} from "better-supabase/blocks/shifts";

/** The Working Hours Act plus a collective agreement's 9-hour shift cap. */
const careRules: WorkingTimeRuleSet = {
  ...DUTCH_WORKING_TIME_RULES,
  name: "Arbeidstijdenwet with CAO",
  rules: [
    ...DUTCH_WORKING_TIME_RULES.rules,
    { id: "cao.shift_length", kind: "max_shift_length", minutes: 9 * 60 },
  ],
};

/** The live count a roster screen shows next to each employee. */
export function rosterBadges(roster: readonly WorkingTimeShift[]) {
  return checkWorkingTime(roster, careRules).byEmployee;
}

const ruleSets = {
  default: DUTCH_WORKING_TIME_RULES,
  byContractType: { care: careRules },
};

/** What a planner sees before saving a shift for a care employee. */
export function warnCareShift(
  roster: readonly WorkingTimeShift[],
  planned: WorkingTimeShift,
) {
  return warnPlannedShift(roster, planned, ruleSets, {
    [planned.employeeId]: "care",
  }).warnings.map((warning) => warning.ruleId);
}
