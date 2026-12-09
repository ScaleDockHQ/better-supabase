import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("appraisals of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["appraisals"],
    // The rows go straight into the tables. The review is a manager review, so
    // a reader with appraisals.read sees it (the reviews select policy).
    setup: [
      seed(
        "cycle",
        `insert into ${T}.appraisal_cycles (tenant_id, name, starts_on, ends_on) values ('${OTHER}', 'Spring', '2026-01-01', '2026-06-30')`,
      ),
      seed(
        "appraisal",
        `insert into ${T}.appraisals (tenant_id, cycle_id, appraisee_id) values ('${OTHER}', $cycle, '00000000-0000-4000-8000-0000000000d1')`,
      ),
      seed(
        "review",
        `insert into ${T}.appraisal_reviews (tenant_id, appraisal_id, reviewer_id, kind) values ('${OTHER}', $appraisal, '00000000-0000-4000-8000-0000000000c1', 'manager')`,
      ),
    ].join("\n"),
    read: "appraisals.read",
    calls: {
      cycle: [
        `set_appraisal_competencies($id, '[]'::jsonb)`,
        "open_appraisal_cycle($id)",
        "close_appraisal_cycle($id)",
      ],
      appraisal: [
        "calibrate_appraisal($id, 3, 'Agreed')",
        `calibrate_appraisal_competencies($id, '[]'::jsonb, 'Agreed')`,
        "set_appraisal_goals($id, '{}'::uuid[])",
        "sign_off_appraisal($id)",
      ],
      review: [`submit_appraisal_review($id, '{"rating": 3}'::jsonb)`],
    },
    forbidden: "42501 APPRAISALS_FORBIDDEN %",
    holder: true,
  });
});
