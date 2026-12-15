/** The statuses a warranty claim can hold, in lifecycle order. */
export const WARRANTY_STATUSES = [
  "draft",
  "submitted",
  "approved",
  "denied",
  "closed",
] as const;

/** A warranty claim's status. */
export type WarrantyStatus = (typeof WARRANTY_STATUSES)[number];

/** The statuses `decide` may set. Closing keeps the earlier decision. */
export const WARRANTY_DECISIONS = ["approved", "denied", "closed"] as const;

/** A status `decide` may set. */
export type WarrantyDecision = (typeof WARRANTY_DECISIONS)[number];

/** What a claim line is for. */
export const WARRANTY_LINE_KINDS = ["part", "labour", "other"] as const;

/** A claim line's kind. */
export type WarrantyLineKind = (typeof WARRANTY_LINE_KINDS)[number];

/**
 * What the manufacturer reported back on a submitted claim: received, being
 * reviewed, waiting for more information, accepted, rejected or paid.
 */
export const WARRANTY_FEEDBACK_STATUSES = [
  "received",
  "in_review",
  "more_information",
  "accepted",
  "rejected",
  "paid",
] as const;

/** A manufacturer's feedback status. */
export type WarrantyFeedbackStatus =
  (typeof WARRANTY_FEEDBACK_STATUSES)[number];
