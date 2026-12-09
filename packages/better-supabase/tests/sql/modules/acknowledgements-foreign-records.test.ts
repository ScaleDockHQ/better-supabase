import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const RECORD = "33333333-3333-4333-8333-333333333333";

// The assignment's record id is its own id, so `$id` names both the
// assignment and the record whose acknowledgements are listed.
describe("acknowledgements of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["acknowledgements"],
    setup: seed(
      "assignment",
      `insert into ${T}.acknowledgement_assignments (id, tenant_id, subject_type, subject_id, principal_type, principal_id) values ('${RECORD}', '${OTHER}', 'policy', '${RECORD}', 'user', '00000000-0000-4000-8000-0000000000d1')`,
    ),
    read: "acknowledgements.read",
    calls: {
      assignment: [
        "unassign_acknowledgement($id)",
        "acknowledgements_of('policy', $id::text, null)",
      ],
    },
    returns: new Set(["acknowledgements_of"]),
    reads: new Set(["acknowledgements_of"]),
    // Nobody has acknowledged the record, so the holder's list is empty too.
    unheld: new Set(["acknowledgements_of"]),
    forbidden: "42501 ACKNOWLEDGEMENT_FORBIDDEN %",
    holder: true,
  });
});
