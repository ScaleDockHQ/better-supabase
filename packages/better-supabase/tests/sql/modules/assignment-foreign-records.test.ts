import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("assignment queues of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["assignment"],
    setup: seed(
      "queue",
      `insert into ${T}.assignment_queues (tenant_id, name, subject_type) values ('${OTHER}', 'Support', 'ticket')`,
    ),
    read: "assignment.read",
    calls: { queue: ["delete_assignment_queue($id)"] },
    returns: new Set(["delete_assignment_queue"]),
    forbidden: "42501 ASSIGNMENT_FORBIDDEN %",
    holder: true,
  });
});
