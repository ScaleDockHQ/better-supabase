import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("payroll runs of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["payroll-export"],
    // The run goes straight into its table: the checks under test don't depend
    // on how it was drafted.
    setup: `  with row as (
    insert into better_supabase.payroll_runs (tenant_id, period_from, period_to)
    values ('${OTHER}', '2026-01-01', '2026-01-31')
    returning id
  )
  insert into public.foreign_ids select 'run', id from row;`,
    read: "payroll_export.read",
    calls: {
      run: [
        "refresh_payroll_run($id)",
        "mark_payroll_run_exported($id, 'csv', 'abc')",
        "delete_payroll_run($id)",
      ],
    },
    forbidden: "42501 PAYROLL_FORBIDDEN %",
  });
});
