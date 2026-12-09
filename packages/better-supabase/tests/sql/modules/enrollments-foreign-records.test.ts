import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("enrollment programs of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["enrollments"],
    setup: seed(
      "program",
      `insert into ${T}.enrollment_programs (tenant_id, key, name) values ('${OTHER}', 'onboarding', 'Onboarding')`,
    ),
    read: "enrollments.read",
    calls: {
      program: [
        "archive_enrollment_program($id)",
        "restore_enrollment_program($id)",
        "purge_enrollment_program($id)",
      ],
    },
    returns: new Set(["purge_enrollment_program"]),
    forbidden: "42501 ENROLLMENTS_FORBIDDEN %",
    holder: true,
  });
});
