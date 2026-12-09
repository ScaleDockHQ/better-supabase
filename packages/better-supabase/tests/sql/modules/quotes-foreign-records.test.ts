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
    calls: { quote: ["clone_quote($id)"] },
    forbidden: "42501 QUOTE_FORBIDDEN %",
  });
});
