import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("quotes of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["quotes"],
    // The quote goes straight into its table: the check under test doesn't
    // depend on how it was drafted.
    setup: `  with row as (
    insert into better_supabase.quotes (tenant_id, number, identifier, title, currency)
    values ('${OTHER}', 1, 'Q-1', 'Quote', 'EUR')
    returning id
  )
  insert into public.foreign_ids select 'quote', id from row;`,
    read: "quotes.read",
    calls: { quote: ["clone_quote($id)", "set_quote_lines($id, '[]'::jsonb)"] },
    // The shared line-items setter answers a missing id with its own hint, and
    // a reader who may not edit with QUOTE_NOT_FOUND, not a 42501.
    missing: { set_quote_lines: "P0002 LINES_RECORD_INVALID %" },
    reads: new Set(["set_quote_lines"]),
    forbidden: "42501 QUOTE_FORBIDDEN %",
  });
});
