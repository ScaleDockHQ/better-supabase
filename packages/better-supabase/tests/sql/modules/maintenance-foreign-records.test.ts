import { describe } from "vitest";

import type { BlockSqlContext } from "../../../src/sql/context.ts";

import { RECURRENCE } from "../../../src/sql/modules/recurrence.ts";
import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

// The recurrence file sorts after maintenance, whose next-due function reads it
// when it is created.
const PRELUDE = `create schema if not exists better_supabase;
${RECURRENCE.build(
  // SAFETY: the recurrence build reads nothing from the context.
  {} as unknown as BlockSqlContext,
  {},
)}`;

describe("maintenance records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["recurrence", "maintenance"],
    prelude: PRELUDE,
    // The meter goes straight into its table: the check under test doesn't
    // depend on how it was created.
    setup: seed(
      "meter",
      `insert into better_supabase.maintenance_meters (tenant_id, name, unit) values ('${OTHER}', 'Hours', 'h')`,
    ),
    read: "maintenance.read",
    calls: { meter: ["get_maintenance_meter($id)"] },
    returns: new Set(["get_maintenance_meter"]),
    reads: new Set(["get_maintenance_meter"]),
    forbidden: "42501 MAINTENANCE_FORBIDDEN %",
    holder: true,
  });
});
