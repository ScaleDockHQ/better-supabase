import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("expense reports of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["expenses"],
    declare: `  v_category uuid;
  v_owner uuid := gen_random_uuid();`,
    // The rows go straight into the tables: the checks under test don't depend
    // on how a report was drafted.
    setup: `  insert into auth.users (id) values (v_owner);
  insert into better_supabase.expense_categories (tenant_id, key, name)
  values ('${OTHER}', 'travel', 'Travel')
  returning id into v_category;
  with row as (
    insert into better_supabase.expense_reports (tenant_id, user_id, title, currency)
    values ('${OTHER}', v_owner, 'Trip', 'EUR')
    returning id
  )
  insert into public.foreign_ids select 'report', id from row;
  with row as (
    insert into better_supabase.expense_lines (tenant_id, report_id, category_id, spent_on, description, amount)
    select '${OTHER}', id, v_category, current_date, 'Train', 1000 from public.foreign_ids where kind = 'report'
    returning id
  )
  insert into public.foreign_ids select 'line', id from row;`,
    read: "expenses.read",
    calls: {
      report: [
        "create_expense_line($id, gen_random_uuid(), current_date, 100, 'Taxi')",
        "submit_expense_report($id)",
        "reimburse_expense_report($id)",
        "cancel_expense_report($id)",
      ],
      line: ["update_expense_line($id)", "delete_expense_line($id)"],
    },
    forbidden: "42501 EXPENSES_FORBIDDEN %",
  });
});
