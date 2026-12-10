import type { RecordBinding } from "../record-bindings.ts";
import type { Financing, FinancingAgreement } from "./financing.ts";

import { defineRecordBinding } from "../record-bindings.ts";

/** A party's loans and leases, such as a contact's, with what is due. */
export const financingBinding: RecordBinding<
  Financing,
  readonly FinancingAgreement[]
> = defineRecordBinding({
  permissions: { read: "read", write: "manage" },
  module: "financing",
  get: (client: Financing, subject) => client.list({ party: subject }),
  events: ["financing_agreement.*"],
});
