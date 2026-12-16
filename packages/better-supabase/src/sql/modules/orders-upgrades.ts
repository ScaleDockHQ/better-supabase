import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlUpgrade } from "../module-types.ts";

import { sqlString } from "../../core/template.ts";
import { ownedColumn } from "../codes.ts";
import { statesCheck } from "../machines.ts";
import { ORDER_MACHINES } from "./orders-machines.ts";

/**
 * Rewrites the stored `canceled` payments to `cancelled`. The old check goes
 * first and comes back under its own name, so the schema diff that follows
 * finds nothing to do.
 */
function renameStored(ctx: BlockSqlContext): string {
  const status = ownedColumn(ctx, "payments", "status");

  if (status === undefined) {
    return "";
  }

  const table = ctx.table("payments");

  return `do $$
declare
  v_table regclass := to_regclass(${sqlString(table)});
  v_check name;
  v_import text := current_setting('better_supabase.import_run', true);
begin
  if v_table is null then
    return;
  end if;
  select c.conname into v_check from pg_constraint c
  where c.conrelid = v_table and c.contype = 'c'
    -- A check of the app may name the old value too.
    and pg_get_constraintdef(c.oid) like '%''requires_action''%''canceled''%';
  if v_check is not null then
    execute format('alter table %s drop constraint %I', v_table, v_check);
  end if;
  -- An import run may set a status the machine has no move for.
  perform set_config('better_supabase.import_run', gen_random_uuid()::text, true);
  update ${table} set ${status} = 'cancelled' where ${status} = 'canceled';
  perform set_config('better_supabase.import_run', coalesce(v_import, ''), true);
  if v_check is not null then
    execute format('alter table %s add constraint %I check (%s)', v_table, v_check, ${sqlString(statesCheck(ctx, ORDER_MACHINES, "payments"))});
  end if;
end;
$$;`;
}

/** Version 7 spells a cancelled payment as every other cancelled record. */
export const PAYMENT_STATUS_UPGRADE: BlockSqlUpgrade = {
  from: 6,
  description:
    "Renames the order payment status canceled to cancelled, the spelling of every other status. record_payment still takes canceled and stores cancelled. Code that reads an order's payments compares with cancelled now.",
  sql: renameStored,
};
