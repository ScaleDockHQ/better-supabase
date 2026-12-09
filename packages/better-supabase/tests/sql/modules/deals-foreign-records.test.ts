import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("deals of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["deals"],
    // The deal goes straight into its table: the check under test doesn't
    // depend on how it was opened.
    setup: `  with row as (
    insert into better_supabase.deals (tenant_id, number, identifier, name, currency, expected_close_on)
    values ('${OTHER}', 1, 'D-1', 'Deal', 'EUR', current_date + 30)
    returning id
  )
  insert into public.foreign_ids select 'deal', id from row;`,
    read: "deals.read",
    calls: { deal: ["set_deal_lines($id, '[]'::jsonb)"] },
    // The shared line-items setter answers a missing id with its own hint. A
    // reader sees only the deals they own or work on, and gets the missing
    // answer for this one.
    missing: { set_deal_lines: "P0002 LINES_RECORD_INVALID %" },
    reads: new Set(["set_deal_lines"]),
    forbidden: "42501 DEAL_FORBIDDEN %",
    holder: true,
  });
});
