import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("trash items of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["trash"],
    setup: seed(
      "item",
      `insert into ${T}.trash_items (tenant_id, subject_type, subject_id, batch_id, depth) values ('${OTHER}', 'note', 'n-1', gen_random_uuid(), 0)`,
    ),
    read: "trash.read",
    calls: {
      item: ["restore_trash($id)", "get_trash($id)", "purge_trash($id)"],
    },
    returns: new Set(["get_trash"]),
    reads: new Set(["get_trash"]),
    forbidden: "42501 TRASH_FORBIDDEN %",
    holder: true,
  });
});
