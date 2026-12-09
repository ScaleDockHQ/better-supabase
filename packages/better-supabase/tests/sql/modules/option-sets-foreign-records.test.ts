import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("option sets of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["option-sets"],
    setup: [
      seed(
        "set",
        `insert into ${T}.option_sets (tenant_id, subject_type, field, key, name) values ('${OTHER}', 'ticket', 'priority', 'default', 'Priority')`,
      ),
      seed(
        "item",
        `insert into ${T}.option_set_items (tenant_id, option_set_id, key, label, level) values ('${OTHER}', $set, 'high', 'High', 1)`,
      ),
      seed(
        "archived",
        `insert into ${T}.option_set_items (tenant_id, option_set_id, key, label, level, archived_at) values ('${OTHER}', $set, 'low', 'Low', 0, now())`,
      ),
    ].join("\n"),
    read: "option_sets.read",
    calls: {
      set: [
        "get_option_set($id)",
        "upsert_option_set_item($id, null, 'mid', 'Mid', 1)",
      ],
      item: [
        "rank_option_set_item($id, 'V')",
        "archive_option_set_item($id, null)",
      ],
      archived: ["restore_option_set_item($id)"],
    },
    returns: new Set([
      "rank_option_set_item",
      "archive_option_set_item",
      "restore_option_set_item",
    ]),
    reads: new Set(["get_option_set"]),
    forbidden: "42501 OPTION_SET_FORBIDDEN %",
    holder: true,
  });
});
