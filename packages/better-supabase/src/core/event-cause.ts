/**
 * What made an event happen: the event that caused it and the chain both belong
 * to (ADR 1420). A transport from `withCause` passes it to the database, where
 * `emit_event` stores it on every event the call writes.
 */
export interface EventCause {
  /** The outbox id of the event that caused this work. */
  readonly causationId?: string;
  /**
   * The id every event of one chain shares. Left out, an event takes its
   * cause's, or the cause's id when that one started the chain.
   */
  readonly correlationId?: string;
}

/**
 * The request headers that carry an `EventCause` over the Data API. The
 * database reads them for the service role only.
 */
export const CAUSE_HEADERS = {
  causation: "x-bsb-causation-id",
  correlation: "x-bsb-correlation-id",
} as const;

/** The transaction settings that carry an `EventCause` over Postgres. */
export const CAUSE_SETTINGS = {
  causation: "better_supabase.causation_id",
  correlation: "better_supabase.correlation_id",
} as const;

/** The headers that carry `cause`, as name and value. */
export function causeHeaders(
  cause: EventCause | undefined,
): readonly (readonly [string, string])[] {
  return [
    [CAUSE_HEADERS.causation, cause?.causationId] as const,
    [CAUSE_HEADERS.correlation, cause?.correlationId] as const,
  ].flatMap(([name, value]) =>
    value === undefined ? [] : [[name, value] as const],
  );
}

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
