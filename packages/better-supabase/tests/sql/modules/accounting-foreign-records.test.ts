import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("accounting records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["accounting"],
    declare: `  v_journal uuid;`,
    // The rows go straight into the tables: the checks under test don't depend
    // on how the chart or the periods were set up.
    setup: `  insert into better_supabase.accounting_journals (tenant_id, code, name, type)
  values ('${OTHER}', 'GEN', 'General', 'general')
  returning id into v_journal;
  insert into public.foreign_ids values ('journal', v_journal);
  with row as (
    insert into better_supabase.accounting_accounts (tenant_id, code, name, type)
    values ('${OTHER}', '1000', 'Cash', 'asset')
    returning id
  )
  insert into public.foreign_ids select 'account', id from row;
  with row as (
    insert into better_supabase.accounting_dimensions (tenant_id, key, name)
    values ('${OTHER}', 'project', 'Project')
    returning id
  )
  insert into public.foreign_ids select 'dimension', id from row;
  with row as (
    insert into better_supabase.accounting_entries (tenant_id, journal_id, entry_date)
    values ('${OTHER}', v_journal, current_date)
    returning id
  )
  insert into public.foreign_ids select 'entry', id from row;
  with row as (
    insert into better_supabase.accounting_periods (tenant_id, fiscal_year, number, starts_on, ends_on)
    values ('${OTHER}', 2026, 1, '2026-01-01', '2026-01-31')
    returning id
  )
  insert into public.foreign_ids select 'period', id from row;`,
    read: "accounting.read",
    calls: {
      account: ["archive_accounting_account($id)"],
      dimension: ["upsert_accounting_dimension_value($id, 'A', 'Alpha')"],
      journal: ["upsert_accounting_entry($id, current_date, '[]'::jsonb)"],
      entry: [
        "post_accounting_entry($id)",
        "reverse_accounting_entry($id)",
        "delete_accounting_entry($id)",
      ],
      period: [
        "close_accounting_period($id)",
        "reopen_accounting_period($id, 'fix')",
        "lock_accounting_period($id)",
        "unlock_accounting_period($id, 'fix')",
      ],
    },
    forbidden: "42501 ACCOUNTING_%_FORBIDDEN %",
  });
});
