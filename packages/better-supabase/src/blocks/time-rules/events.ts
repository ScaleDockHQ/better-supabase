import type { StatusChangedEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A time rule profile as its events carry it. */
export interface TimeRuleProfileEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly name: string;
  /** How many rules it has. */
  readonly rules: number;
}

/** A time rule run as its events carry it. */
export interface TimeRuleRunEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly profileId: string;
  /** Null when the run covers everyone. */
  readonly userId: string | null;
  /** ISO dates. */
  readonly fromDate: string;
  readonly toDate: string;
  /** The paid minutes the run left, breaks not counted. */
  readonly minutes: number;
}

/** The events of the `time-rules` block: type to data. */
export type TimeRulesEvents = {
  readonly "time_rule_profile.updated": TimeRuleProfileEventData;
  readonly "time_rule_profile.deleted": TimeRuleProfileEventData;
  readonly "time_rule_run.applied": TimeRuleRunEventData;
  readonly "time_rule_run.reversed": TimeRuleRunEventData;
  readonly "time_rule_run.status_changed": StatusChangedEventData;
};

/** The `time-rules` block's event types, for its manifest and `onBlockEvent`. */
export const timeRulesEvents: Events<TimeRulesEvents> = defineEvents({
  "time_rule_profile.updated": event<TimeRuleProfileEventData>(),
  "time_rule_profile.deleted": event<TimeRuleProfileEventData>(),
  "time_rule_run.applied": event<TimeRuleRunEventData>(),
  "time_rule_run.reversed": event<TimeRuleRunEventData>(),
  "time_rule_run.status_changed": event<StatusChangedEventData>(),
});
