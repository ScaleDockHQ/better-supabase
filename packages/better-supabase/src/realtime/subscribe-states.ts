import type { REALTIME_SUBSCRIBE_STATES as UpstreamStates } from "@supabase/supabase-js";

/**
 * The states `channel.subscribe()` reports. Local strings instead of a value
 * import of realtime-js's enum, which pulled about 4.5 KB of realtime-js into
 * `./react` and `./realtime`; the type below fails to compile if realtime-js
 * renames, adds or removes a state.
 */
type SubscribeStates = {
  readonly [
    Name in keyof typeof UpstreamStates
  ]: `${(typeof UpstreamStates)[Name]}`;
};

export const SUBSCRIBE_STATES: SubscribeStates = {
  SUBSCRIBED: "SUBSCRIBED",
  TIMED_OUT: "TIMED_OUT",
  CLOSED: "CLOSED",
  CHANNEL_ERROR: "CHANNEL_ERROR",
};

/** A state `channel.subscribe()` reports, as its string. */
export type SubscribeState = SubscribeStates[keyof SubscribeStates];

/** The state realtime-js reports, as the string the constants above compare to. */
export function stateName(state: UpstreamStates): SubscribeState {
  const name: string = state;

  // SAFETY: a string enum member is its string value, one of the strings
  // SubscribeStates lists for that member.
  return name as SubscribeState;
}
