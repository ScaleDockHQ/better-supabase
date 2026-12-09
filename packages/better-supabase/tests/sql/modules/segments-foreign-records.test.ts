import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("segments of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["segments"],
    setup: seed(
      "segment",
      `insert into ${T}.segments (tenant_id, name, subject_type, conditions) values ('${OTHER}', 'Active', 'customer', '{}'::jsonb)`,
    ),
    read: "segments.read",
    calls: { segment: ["delete_segment($id)", "refresh_segment($id)"] },
    returns: new Set(["delete_segment"]),
    forbidden: "42501 SEGMENT_FORBIDDEN %",
    holder: true,
  });
});
