import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

const BLOCKS = ["compliance"];

// The rows go straight into the tables: the checks under test don't depend on
// how a record was created.
const SETUP = [
  seed(
    "framework",
    `insert into ${T}.control_frameworks (tenant_id, key, name) values ('${OTHER}', 'iso', 'ISO 27001')`,
  ),
  seed(
    "control",
    `insert into ${T}.controls (tenant_id, framework_id, code, title) values ('${OTHER}', $framework, 'A.5', 'Policies')`,
  ),
  seed(
    "evidence",
    `insert into ${T}.control_evidence (tenant_id, control_id, note) values ('${OTHER}', $control, 'Signed off')`,
  ),
  seed(
    "task",
    `insert into ${T}.evidence_tasks (tenant_id, control_id, title, assignee_id, interval_days, due_on) values ('${OTHER}', $control, 'Review', '${READER}', 30, current_date)`,
  ),
  seed(
    "policy",
    `insert into ${T}.compliance_policies (tenant_id, key, title) values ('${OTHER}', 'security', 'Security policy')`,
  ),
].join("\n");

const OSCAL_PROFILE = `'{"profile": {"imports": [{"include-all": {}}]}}'::jsonb`;

describe("controls of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: BLOCKS,
    setup: SETUP,
    read: "compliance.read",
    calls: {
      framework: [
        "upsert_control($id, 'A.6', 'Organization')",
        `apply_oscal_profile($id, ${OSCAL_PROFILE})`,
        "export_oscal_assessment_results($id)",
      ],
      control: [
        "create_control_evidence($id, null, 'Signed off')",
        "upsert_evidence_task($id, 'Review', 30)",
      ],
      evidence: ["delete_control_evidence($id)"],
    },
    reads: new Set(["export_oscal_assessment_results"]),
    forbidden: "42501 CONTROL_FORBIDDEN %",
    holder: true,
  });
});

describe("compliance policies of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: BLOCKS,
    setup: SETUP,
    read: "compliance.read",
    calls: {
      policy: [
        `publish_compliance_policy($id, '{"body": "Lock your screen"}'::jsonb)`,
        "archive_compliance_policy($id)",
        "restore_compliance_policy($id)",
        "get_compliance_policy($id)",
      ],
    },
    reads: new Set(["get_compliance_policy"]),
    forbidden: "42501 COMPLIANCE_POLICY_FORBIDDEN %",
    holder: true,
  });
});

// The assignee of an evidence task collects evidence for it without
// compliance.read, as the evidence tasks' select policy lets them see it.
describe(
  "evidence tasks of another organization, for their assignee",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: BLOCKS,
      setup: SETUP,
      read: "compliance.none",
      calls: {
        control: [
          "create_control_evidence($id, null, 'Signed off', null, $task)",
        ],
      },
      admits: new Set(["create_control_evidence"]),
      forbidden: "42501 CONTROL_FORBIDDEN %",
    });
  },
);
