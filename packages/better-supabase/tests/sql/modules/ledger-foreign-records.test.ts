import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("ledger records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["ledger"],
    declare: `  v_account uuid;`,
    // The rows go straight into the tables: the checks under test don't depend
    // on how a transaction was posted or a hold placed.
    setup: `  insert into better_supabase.ledger_accounts (tenant_id, kind, code, name, unit)
  values ('${OTHER}', 'wallet', 'w-1', 'Wallet', 'EUR')
  returning id into v_account;
  insert into public.foreign_ids values ('account', v_account);
  with row as (
    insert into better_supabase.ledger_transactions (tenant_id, kind)
    values ('${OTHER}', 'ledger.transfer')
    returning id
  )
  insert into public.foreign_ids select 'transaction', id from row;
  with row as (
    insert into better_supabase.ledger_holds (tenant_id, account_id, amount)
    values ('${OTHER}', v_account, 100)
    returning id
  )
  insert into public.foreign_ids select 'hold', id from row;`,
    read: "ledger.read",
    calls: {
      transaction: ["reverse_ledger_transaction($id)"],
      hold: ["capture_ledger_hold($id, $account)", "release_ledger_hold($id)"],
    },
    forbidden: "42501 LEDGER_FORBIDDEN %",
  });
});
