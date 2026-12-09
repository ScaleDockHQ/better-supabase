import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// Each kind is seeded on its own, so archive and restore each find a record
// in the state they act on. The spare open stage lets the holder archive the
// first one.
const setup = [
  seed(
    "pipeline",
    `insert into ${T}.pipelines (tenant_id, subject_type, key, name) values ('${OTHER}', 'deal', 'sales', 'Sales')`,
  ),
  seed(
    "archived",
    `insert into ${T}.pipelines (tenant_id, subject_type, key, name, archived_at) values ('${OTHER}', 'deal', 'old', 'Old', now())`,
  ),
  seed(
    "stage",
    `insert into ${T}.pipeline_stages (tenant_id, pipeline_id, key, name, category, outcome) values ('${OTHER}', $pipeline, 'lead', 'Lead', 'open', 'open')`,
  ),
  seed(
    "spare",
    `insert into ${T}.pipeline_stages (tenant_id, pipeline_id, key, name, category, outcome) values ('${OTHER}', $pipeline, 'won', 'Won', 'open', 'open')`,
  ),
  seed(
    "shelved",
    `insert into ${T}.pipeline_stages (tenant_id, pipeline_id, key, name, category, outcome, archived_at) values ('${OTHER}', $pipeline, 'lost', 'Lost', 'open', 'open', now())`,
  ),
].join("\n");

describe("pipelines of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["deals", "pipelines"],
    setup,
    read: "pipelines.read",
    calls: {
      pipeline: [
        "archive_pipeline($id)",
        "upsert_pipeline_stage($id, null, 'next', 'Next', 'open', null, null, null, null)",
        "set_pipeline_transitions($id, '[]'::jsonb)",
      ],
      archived: ["restore_pipeline($id)"],
      stage: ["rank_pipeline_stage($id, 'n')", "archive_pipeline_stage($id)"],
      shelved: ["restore_pipeline_stage($id)"],
    },
    returns: new Set([
      "archive_pipeline",
      "restore_pipeline",
      "rank_pipeline_stage",
      "archive_pipeline_stage",
      "restore_pipeline_stage",
    ]),
    forbidden: "42501 PIPELINE_FORBIDDEN %",
    holder: true,
  });
});
