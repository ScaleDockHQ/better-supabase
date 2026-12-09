import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

const CALLS = {
  view: [
    "rank_view($id, 'a1')",
    "set_default_view($id, true)",
    "delete_view($id)",
  ],
};

describe("saved views of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["saved-views"],
    setup: seed(
      "view",
      `insert into ${T}.saved_views (tenant_id, list, scope, name) values ('${OTHER}', 'customers', 'tenant', 'Everyone')`,
    ),
    read: "saved_views.read",
    calls: CALLS,
    forbidden: "42501 SAVED_VIEW_FORBIDDEN %",
    holder: true,
  });
});

// A user's own view stays theirs to change with the read key alone, as the
// read policy shows it to them.
describe(
  "a saved view of another organization's member, for its owner",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: ["saved-views"],
      setup: [
        `  insert into auth.users (id) values ('${READER}');`,
        seed(
          "view",
          `insert into ${T}.saved_views (tenant_id, list, scope, owner_id, name) values ('${OTHER}', 'customers', 'user', '${READER}', 'Mine')`,
        ),
      ].join("\n"),
      read: "saved_views.read",
      calls: CALLS,
      admits: new Set(["rank_view", "set_default_view", "delete_view"]),
      forbidden: "42501 SAVED_VIEW_FORBIDDEN %",
    });
  },
);
