import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("score models of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["scores"],
    setup: seed(
      "model",
      `insert into ${T}.score_models (tenant_id, key, name, subject_type) values ('${OTHER}', 'health', 'Health', 'customer')`,
    ),
    read: "scores.read",
    calls: {
      model: [
        "archive_score_model($id)",
        "restore_score_model($id)",
        "purge_score_model($id)",
      ],
    },
    returns: new Set(["purge_score_model"]),
    forbidden: "42501 SCORES_FORBIDDEN %",
    holder: true,
  });
});
