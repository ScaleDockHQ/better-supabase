import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("tags of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["tags"],
    setup: seed(
      "tag",
      `insert into ${T}.tags (tenant_id, kind, name, slug) values ('${OTHER}', 'label', 'Urgent', 'urgent')`,
    ),
    read: "tags.read",
    calls: {
      tag: [
        "update_tag($id, 'Renamed')",
        "rank_tag($id, 'a1')",
        "delete_tag($id)",
        "get_tag($id)",
      ],
    },
    returns: new Set(["get_tag"]),
    reads: new Set(["get_tag"]),
    forbidden: "42501 TAG_FORBIDDEN %",
    holder: true,
  });
});
