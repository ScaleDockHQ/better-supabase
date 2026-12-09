import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("Intrastat lines of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["catalog", "inventory", "shipments"],
    // The line goes straight into its table: the check under test doesn't
    // depend on how it was entered.
    setup: `  with row as (
    insert into better_supabase.intrastat_lines (tenant_id, period, flow, source)
    values ('${OTHER}', '2026-01-01', 'dispatch', 'manual')
    returning id
  )
  insert into public.foreign_ids select 'line', id from row;`,
    read: "shipments.read",
    calls: { line: ["delete_intrastat_line($id)"] },
    returns: new Set(["delete_intrastat_line"]),
    forbidden: "42501 SHIPMENT_FORBIDDEN %",
  });
});
