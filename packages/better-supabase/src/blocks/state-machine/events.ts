import type { SubjectEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The record of a machine, as its events carry it. */
export interface StatusEventData extends SubjectEventData {
  /** The record, the same as `subjectId`. */
  readonly id: string;
}

/** `<entity>.status_changed`: the record moved to another status. */
export interface StatusChangedEventData extends StatusEventData {
  /** `null` when the record had no status yet. */
  readonly from: string | null;
  readonly to: string;
  /** The reason `transition()` was called with. */
  readonly reason: string | null;
}

/** `<entity>.status_paused`: the record's lifecycle was paused. */
export interface StatusPausedEventData extends StatusEventData {
  /** ISO timestamp of the end of the pause; `null` until it is resumed. */
  readonly until: string | null;
  readonly reason: string | null;
}

/** `<entity>.status_flagged`: a lifecycle flag was turned on or off. */
export interface StatusFlaggedEventData extends StatusEventData {
  readonly flag: string;
  readonly enabled: boolean;
}

/**
 * The events of the `state-machine` block for the machines `N`, and the
 * lifecycle events of `L`, the machines with `lifecycle` on. Each is named
 * after its record: `deal.status_changed`.
 */
export type StateMachineEvents<
  N extends string = never,
  L extends string = never,
> = {
  readonly [K in N as `${K}.status_changed`]: StatusChangedEventData;
} & {
  readonly [K in L as `${K}.status_paused`]: StatusPausedEventData;
} & {
  readonly [K in L as `${K}.status_resumed`]: StatusEventData;
} & {
  readonly [K in L as `${K}.status_flagged`]: StatusFlaggedEventData;
};

/**
 * The events of every machine, with `*` for the record the machine is named
 * after. The machines of an app are in its config, so the block's manifest
 * lists none; `machineEvents` names them.
 */
export const statusEventTemplates: Events<StateMachineEvents<"*", "*">> =
  defineEvents({
    "*.status_changed": event<StatusChangedEventData>(),
    "*.status_paused": event<StatusPausedEventData>(),
    "*.status_resumed": event<StatusEventData>(),
    "*.status_flagged": event<StatusFlaggedEventData>(),
  });

/** The `state-machine` block's event types, for its manifest. */
export const stateMachineEvents: Events<StateMachineEvents> = defineEvents({});

/**
 * The events of the machines `names`, and the lifecycle events of `lifecycles`,
 * for `defineBlocks`. `better-supabase gen` writes the call for the machines in
 * the config as `machineEvents`.
 */
/*#__NO_SIDE_EFFECTS__*/
export function defineMachineEvents<
  const N extends string,
  const L extends string = never,
>(
  names: readonly N[],
  lifecycles: readonly L[] = [],
): Events<StateMachineEvents<N, L>> {
  return {
    types: [
      ...names.map((name) => `${name}.status_changed`),
      ...lifecycles.flatMap((name) => [
        `${name}.status_paused`,
        `${name}.status_resumed`,
        `${name}.status_flagged`,
      ]),
    ],
  };
}
