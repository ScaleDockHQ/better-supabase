import type { RecordBinding } from "../record-bindings.ts";
import type { Subscription, Subscriptions } from "./types.ts";

import { defineRecordBinding } from "../record-bindings.ts";

/** A party's subscriptions, such as a company's, with their state. */
export const subscriptionsBinding: RecordBinding<
  Subscriptions,
  readonly Subscription[]
> = defineRecordBinding({
  permissions: { read: "read", write: "manage" },
  module: "subscriptions",
  get: (client: Subscriptions, subject) => client.list({ party: subject }),
  events: ["subscription.*"],
});
