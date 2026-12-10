/**
 * Where a period stands: writes into it stop at `locked` and `closed`, and in
 * `closing` only a holder of `periods.post_closing` can still post.
 */
export const PERIOD_STATUSES = ["open", "closing", "locked", "closed"] as const;
