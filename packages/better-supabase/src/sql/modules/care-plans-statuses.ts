// The care plan statuses and action kinds, apart from the SQL builder: the
// block's runtime reads them, and importing them from `care-plans-sql.ts`
// would ship the whole builder in every server route that loads the block.

/** The statuses a care plan moves through. */
export const CARE_PLAN_STATUSES = ["draft", "active", "archived"] as const;

/** The statuses of a problem on a plan. */
export const CARE_PLAN_PROBLEM_STATUSES = ["active", "resolved"] as const;

/** The statuses of a goal. */
export const CARE_PLAN_GOAL_STATUSES = [
  "planned",
  "in_progress",
  "achieved",
  "not_achieved",
  "canceled",
] as const;

/** What an action is. */
export const CARE_PLAN_ACTION_KINDS = [
  "intervention",
  "appointment",
  "task",
  "measure",
] as const;

/** The statuses of an action. */
export const CARE_PLAN_ACTION_STATUSES = [
  "planned",
  "active",
  "ended",
] as const;
