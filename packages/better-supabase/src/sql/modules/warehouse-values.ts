// The warehouse block's fixed values. This file imports nothing, so the
// client entry can read them without the SQL builders.

/** Where a pick wave stands. */
export const PICK_WAVE_STATUSES = [
  "draft",
  "released",
  "completed",
  "cancelled",
] as const;

/** Where one pick list stands. */
export const PICK_LIST_STATUSES = ["open", "picked", "cancelled"] as const;

/** Where one pick line stands: short means less was found than asked for. */
export const PICK_LINE_STATUSES = [
  "open",
  "picked",
  "short",
  "cancelled",
] as const;

/** The season a tyre set is made for. */
export const TYRE_SEASONS = ["summer", "winter", "all_season"] as const;

/** A tyre set's season. */
export type TyreSeason = (typeof TYRE_SEASONS)[number];

/** The legal minimum tread depth of a passenger car tyre in the Netherlands. */
export const TYRE_MINIMUM_TREAD_MM = 1.6;
