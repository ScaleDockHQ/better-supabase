import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("versions of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["versions"],
    setup: seed(
      "version",
      `insert into ${T}.versions (tenant_id, subject_type, subject_id, number, content_hash, content) values ('${OTHER}', 'note', 'n-1', 1, 'h1', '{}'::jsonb)`,
    ),
    read: "versions.read",
    calls: {
      version: [
        "get_version($id)",
        "restore_version($id)",
        "label_version($id, 'Final')",
        "delete_version($id)",
      ],
    },
    reads: new Set(["get_version"]),
    forbidden: "42501 VERSION_FORBIDDEN %",
    holder: true,
  });
});
