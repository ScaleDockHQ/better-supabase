import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("teams of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["teams"],
    setup: seed(
      "team",
      `insert into ${T}.teams (tenant_id, name, slug) values ('${OTHER}', 'Support', 'support')`,
    ),
    read: "teams.read",
    calls: {
      team: [
        "update_team($id, 'Help', null)",
        "archive_team($id)",
        "purge_team($id)",
        `create_team_member($id, '${READER}')`,
        `delete_team_member($id, '${READER}')`,
        "get_team($id)",
      ],
    },
    returns: new Set(["get_team"]),
    reads: new Set(["get_team"]),
    forbidden: "42501 TEAM_FORBIDDEN %",
    holder: true,
  });
});
