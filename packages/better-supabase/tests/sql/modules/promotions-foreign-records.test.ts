import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("promotions of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["promotions"],
    // The rows go straight into the tables: the checks under test don't depend
    // on how a promotion was set up.
    setup: `  with row as (
    insert into better_supabase.promotions (tenant_id, name, kind, discount_bps)
    values ('${OTHER}', 'Spring', 'percentage', 1000)
    returning id
  )
  insert into public.foreign_ids select 'promotion', id from row;
  with row as (
    insert into better_supabase.promotion_codes (tenant_id, promotion_id, code)
    select '${OTHER}', id, 'SPRING' from public.foreign_ids where kind = 'promotion'
    returning id
  )
  insert into public.foreign_ids select 'code', id from row;`,
    read: "promotions.read",
    calls: {
      promotion: [
        "set_promotion_active($id, false)",
        "delete_promotion($id)",
        "create_promotion_codes($id, array['NEW'])",
      ],
      code: ["delete_promotion_code($id)"],
    },
    returns: new Set(["delete_promotion", "delete_promotion_code"]),
    forbidden: "42501 PROMOTIONS_FORBIDDEN %",
  });
});
