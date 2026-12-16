-- @bsb-migration reviewed_upgrade 0.113.0
-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed

-- orders: version 6 to 7. Renames the order payment status canceled to cancelled, the spelling of every other status. record_payment still takes canceled and stores cancelled. Code that reads an order's payments compares with cancelled now.
do $$
declare
  v_table regclass := to_regclass('"better_supabase"."order_payments"');
  v_check name;
  v_import text := current_setting('better_supabase.import_run', true);
begin
  if v_table is null then
    return;
  end if;
  select c.conname into v_check from pg_constraint c
  where c.conrelid = v_table and c.contype = 'c' and pg_get_constraintdef(c.oid) like '%''canceled''%';
  if v_check is not null then
    execute format('alter table %s drop constraint %I', v_table, v_check);
  end if;
  -- An import run may set a status the machine has no move for.
  perform set_config('better_supabase.import_run', gen_random_uuid()::text, true);
  update "better_supabase"."order_payments" set "status" = 'cancelled' where "status" = 'canceled';
  perform set_config('better_supabase.import_run', coalesce(v_import, ''), true);
  if v_check is not null then
    execute format('alter table %s add constraint %I check (%s)', v_table, v_check, '"status" in (''requires_action'', ''processing'', ''authorized'', ''succeeded'', ''failed'', ''cancelled'')');
  end if;
end;
$$;
