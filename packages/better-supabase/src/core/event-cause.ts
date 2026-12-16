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
