import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("funding records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["contacts", "funding", "invoices"],
    declare: `  v_funder uuid;
  v_product uuid;`,
    // The rows go straight into the tables: the checks under test don't depend
    // on how an award was granted or a claim built.
    setup: `  insert into better_supabase.companies (tenant_id, name, lifecycle)
  values ('${OTHER}', 'Funder', 'customer')
  returning id into v_funder;
  insert into better_supabase.funding_products (tenant_id, code, title, unit, rate, currency)
  values ('${OTHER}', 'care', 'Care', 'hour', 5000, 'EUR')
  returning id into v_product;
  with row as (
    insert into better_supabase.funding_awards (tenant_id, subject_type, subject_id, funder_id, product_id, units, period, starts_on)
    values ('${OTHER}', 'client', 'c-1', v_funder, v_product, 10, 'week', current_date)
    returning id
  )
  insert into public.foreign_ids select 'award', id from row;
  with row as (
    insert into better_supabase.funding_claims (tenant_id, funder_id, number, period_start, period_end, format, currency)
    values ('${OTHER}', v_funder, 'FC-1', '2026-01-01', '2026-01-31', 'csv', 'EUR')
    returning id
  )
  insert into public.foreign_ids select 'claim', id from row;`,
    read: "funding.read",
    calls: {
      award: [
        "end_funding_award($id)",
        "register_funding_delivery($id, current_date, 1)",
      ],
      claim: [
        "get_funding_claim($id)",
        "mark_funding_claim_sent($id)",
        `record_funding_claim_response($id, '[]'::jsonb)`,
        "archive_funding_claim($id)",
        "restore_funding_claim($id)",
        "purge_funding_claim($id)",
        "invoice_funding_claim($id)",
      ],
    },
    reads: new Set(["get_funding_claim"]),
    forbidden: "42501 FUNDING_FORBIDDEN %",
  });
});
