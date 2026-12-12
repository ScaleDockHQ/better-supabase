import type { RecordBinding } from "../record-bindings.ts";
import type { StoredValue, ValueBalance } from "./types.ts";

import { defineRecordBinding } from "../record-bindings.ts";

/** What a party holds: credits, packs and gift cards with their balances. */
export const storedValueBinding: RecordBinding<
  StoredValue,
  readonly ValueBalance[]
> = defineRecordBinding({
  permissions: { read: "read", write: "manage" },
  module: "stored-value",
  get: (client: StoredValue, subject) => client.balances(subject),
  events: ["value_wallet.*", "value_movement.*"],
});
