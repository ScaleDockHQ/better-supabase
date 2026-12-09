import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("tax returns of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["tax"],
    // The return goes straight into its table: the check under test doesn't
    // depend on how it was prepared.
    setup: `  with row as (
    insert into better_supabase.tax_returns (tenant_id, period, period_start, period_end)
    values ('${OTHER}', '2026-Q1', '2026-01-01', '2026-03-31')
    returning id
  )
  insert into public.foreign_ids select 'return', id from row;`,
    read: "tax.read",
    calls: { return: ["file_tax_return($id)"] },
    forbidden: "42501 TAX_FORBIDDEN %",
  });
});
