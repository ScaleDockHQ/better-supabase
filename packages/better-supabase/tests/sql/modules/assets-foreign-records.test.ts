import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

describe("asset link targets of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["assets", "tasks"],
    // The task goes straight into its table: the check under test doesn't
    // depend on how it was created.
    setup: seed(
      "task",
      `insert into better_supabase.tasks (tenant_id, number, identifier, title) values ('${OTHER}', 1, 'T-1', 'Service the press')`,
    ),
    read: "assets.read",
    calls: { task: ["set_asset_link('task', $id)"] },
    forbidden: "42501 ASSETS_FORBIDDEN %",
    holder: true,
  });
});
