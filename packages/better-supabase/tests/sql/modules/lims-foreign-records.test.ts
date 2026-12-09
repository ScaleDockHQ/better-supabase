import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

describe("test methods of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["lims"],
    // The method goes straight into its table: the check under test doesn't
    // depend on how it was created.
    setup: seed(
      "method",
      `insert into better_supabase.lims_methods (tenant_id, key, name) values ('${OTHER}', 'ph', 'pH')`,
    ),
    read: "lims.read",
    calls: { method: ["get_lims_method($id)"] },
    returns: new Set(["get_lims_method"]),
    reads: new Set(["get_lims_method"]),
    forbidden: "42501 LIMS_FORBIDDEN %",
    holder: true,
  });
});
