import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("banking records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["banking"],
    declare: `  v_account uuid;`,
    // The rows go straight into the tables: the checks under test don't depend
    // on how an account was opened or a statement imported.
    setup: `  insert into better_supabase.bank_accounts (tenant_id, name, currency)
  values ('${OTHER}', 'Main', 'EUR')
  returning id into v_account;
  insert into public.foreign_ids values ('account', v_account);
  with row as (
    insert into better_supabase.bank_transactions (tenant_id, account_id, booked_on, amount, currency, external_id)
    values ('${OTHER}', v_account, current_date, 1000, 'EUR', 't-1')
    returning id
  )
  insert into public.foreign_ids select 'transaction', id from row;
  with row as (
    insert into better_supabase.bank_rules (tenant_id, name)
    values ('${OTHER}', 'Rent')
    returning id
  )
  insert into public.foreign_ids select 'rule', id from row;`,
    read: "banking.read",
    calls: {
      account: [
        `import_bank_statement($id, '{"transactions": []}'::jsonb)`,
        "list_bank_statements($id)",
        "list_bank_transactions($id)",
        "bank_reconciliation_status($id)",
        "apply_bank_rules($id)",
      ],
      transaction: [
        "get_bank_transaction($id)",
        "suggest_bank_matches($id)",
        `match_bank_transaction($id, '[]'::jsonb)`,
        "unmatch_bank_transaction($id)",
        "ignore_bank_transaction($id)",
      ],
      rule: ["delete_bank_rule($id)"],
    },
    returns: new Set(["get_bank_transaction"]),
    reads: new Set([
      "list_bank_statements",
      "list_bank_transactions",
      "bank_reconciliation_status",
      "get_bank_transaction",
      "suggest_bank_matches",
    ]),
    forbidden: "42501 BANKING_FORBIDDEN %",
  });
});
