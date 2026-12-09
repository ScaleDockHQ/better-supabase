import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("tills of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["tills"],
    // The till goes straight into its table: the check under test doesn't
    // depend on how it was created.
    setup: `  with row as (
    insert into better_supabase.tills (tenant_id, name, currency)
    values ('${OTHER}', 'Front', 'EUR')
    returning id
  )
  insert into public.foreign_ids select 'till', id from row;`,
    read: "tills.read",
    calls: { till: ["get_till($id)"] },
    returns: new Set(["get_till"]),
    reads: new Set(["get_till"]),
    forbidden: "42501 TILL_FORBIDDEN %",
  });
});
