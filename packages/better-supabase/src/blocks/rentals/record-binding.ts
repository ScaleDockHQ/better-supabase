import type { RecordBinding } from "../record-bindings.ts";
import type { Rental, Rentals } from "./rentals.ts";

import { defineRecordBinding } from "../record-bindings.ts";

/** A party's rentals, such as a contact's, with what they owe. */
export const rentalsBinding: RecordBinding<Rentals, readonly Rental[]> =
  defineRecordBinding({
    permissions: { read: "read", write: "manage" },
    module: "rentals",
    get: (client: Rentals, subject) => client.list({ party: subject }),
    events: ["rental.*"],
  });
