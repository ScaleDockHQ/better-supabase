// The payroll run statuses and line kinds and units, apart from the SQL
// builder: the block's runtime reads them, and importing them from
// `payroll-export.ts` would ship the builder in every server route that loads
// the block.

/** Where a payroll run stands: `exported` locks its lines. */
export const PAYROLL_RUN_STATUSES = ["draft", "exported"] as const;

/** What a payroll line counts. */
export const PAYROLL_LINE_KINDS = ["worked", "leave", "scheduled"] as const;

/** The unit of a payroll line's quantity. */
export const PAYROLL_LINE_UNITS = ["hours", "days"] as const;
