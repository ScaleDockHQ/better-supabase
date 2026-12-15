import type { SignInPolicyEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The events of the `mfa` block: type to data. */
export type MfaEvents = {
  readonly "sign_in_policy.updated": SignInPolicyEventData;
};

/** The `mfa` block's event types, for its manifest and `onBlockEvent`. */
export const mfaEvents: Events<MfaEvents> = defineEvents({
  "sign_in_policy.updated": event<SignInPolicyEventData>(),
});
