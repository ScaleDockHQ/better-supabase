import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("qualifications of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["qualifications"],
    // The rows go straight into the tables: the checks under test don't depend
    // on how a type, requirement or holding was created.
    setup: [
      seed(
        "type",
        `insert into ${T}.qualification_types (tenant_id, key, name, holder_types) values ('${OTHER}', 'first_aid', 'First aid', array['member'])`,
      ),
      seed(
        "requirement",
        `insert into ${T}.qualification_requirements (tenant_id, type_id, target_type, target_value) values ('${OTHER}', (select id from public.foreign_ids where kind = 'type'), 'role', 'nurse')`,
      ),
      seed(
        "qualification",
        `insert into ${T}.qualifications (tenant_id, type_id, holder_type, holder_id, granted_on) values ('${OTHER}', (select id from public.foreign_ids where kind = 'type'), 'member', gen_random_uuid()::text, current_date)`,
      ),
    ].join("\n"),
    read: "qualifications.read",
    calls: {
      type: [
        "archive_qualification_type($id)",
        "restore_qualification_type($id)",
        "create_qualification_requirement($id, 'job_title', 'Welder')",
      ],
      requirement: ["delete_qualification_requirement($id)"],
      qualification: ["revoke_qualification($id)"],
    },
    forbidden: "42501 QUALIFICATION_FORBIDDEN %",
    holder: true,
  });
});
