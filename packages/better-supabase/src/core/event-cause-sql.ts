import type { EventCause } from "./event-cause.ts";

/** The transaction settings that carry an `EventCause` over Postgres. */
export const CAUSE_SETTINGS = {
  causation: "better_supabase.causation_id",
  correlation: "better_supabase.correlation_id",
} as const;

/**
 * `select value from <row>` with the settings of `cause` in place when `row`
 * runs: one statement, so they hold on an autocommit connection too, and the
 * lateral filter makes Postgres set them first. `row` is a query with one
 * column `value`, its `where` left open.
 */
export function causedQuery(
  row: string,
  params: readonly unknown[],
  cause: EventCause,
): { readonly text: string; readonly params: unknown[] } {
  const set = (setting: string, index: number): string =>
    `pg_catalog.set_config('${setting}', $${String(params.length + index)}, true)`;

  return {
    text: `select v.value from (select ${set(CAUSE_SETTINGS.causation, 1)} as a, ${set(CAUSE_SETTINGS.correlation, 2)} as b) c cross join lateral (${row} where c.a is not null and c.b is not null) v`,
    params: [...params, cause.causationId ?? "", cause.correlationId ?? ""],
  };
}
