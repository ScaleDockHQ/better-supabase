SET local check_function_bodies = off;

create or replace function "better_supabase"."accounting_post_source"(source_type text, source_id text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_doc jsonb;
  v_kind text;
  v_tenant uuid;
  v_settings "better_supabase"."accounting_settings"%rowtype;
  v_journal "better_supabase"."accounting_journals"%rowtype;
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_row "better_supabase"."accounting_entries"%rowtype;
  v_original "better_supabase"."accounting_entries"%rowtype;
  v_date date;
  v_line record;
  v_amount bigint;
  v_functional bigint;
  v_rate numeric;
  v_snapshot numeric;
  v_settles boolean := false;
  v_fx uuid;
  v_currency text;
  v_account uuid;
  v_tax "better_supabase"."tax_codes"%rowtype;
  v_diff bigint;
  v_largest integer;
  v_accounts uuid[] := '{}';
  v_functionals bigint[] := '{}';
  v_amounts bigint[] := '{}';
  v_currencies text[] := '{}';
  v_rates numeric[] := '{}';
  v_taxes uuid[] := '{}';
  v_parties uuid[] := '{}';
  v_dimensions jsonb[] := '{}';
  v_descriptions text[] := '{}';
begin
  if accounting_post_source.source_type is null or accounting_post_source.source_id is null
    or accounting_post_source.source_type not in ('stock_movement', 'invoice', 'invoice_payment', 'invoice_charge', 'invoice_discount', 'invoice_write_off', 'invoice_party_payment', 'invoice_credit_application', 'invoice_payment_reversal', 'asset_depreciation', 'asset_disposal', 'lease_rent', 'lease_payment', 'expense_report', 'expense_reimbursement', 'gift', 'production_order', 'bank_transaction', 'till_count', 'till_deposit') then
    raise exception 'no installed block books this source type' using errcode = '22023', hint = 'ACCOUNTING_SOURCE_INVALID';
  end if;
  v_doc := case accounting_post_source.source_type
    when 'stock_movement' then "better_supabase"."accounting_stock_movement_lines"(accounting_post_source.source_id)
    when 'invoice' then "better_supabase"."accounting_invoice_lines"(accounting_post_source.source_id)
    when 'invoice_payment' then "better_supabase"."accounting_invoice_payment_lines"(accounting_post_source.source_id)
    when 'invoice_charge' then "better_supabase"."accounting_invoice_charge_lines"(accounting_post_source.source_id)
    when 'invoice_discount' then "better_supabase"."accounting_invoice_discount_lines"(accounting_post_source.source_id)
    when 'invoice_write_off' then "better_supabase"."accounting_invoice_write_off_lines"(accounting_post_source.source_id)
    when 'invoice_party_payment' then "better_supabase"."accounting_invoice_party_payment_lines"(accounting_post_source.source_id)
    when 'invoice_credit_application' then "better_supabase"."accounting_invoice_credit_application_lines"(accounting_post_source.source_id)
    when 'invoice_payment_reversal' then "better_supabase"."accounting_invoice_payment_reversal_lines"(accounting_post_source.source_id)
    when 'asset_depreciation' then "better_supabase"."accounting_asset_depreciation_lines"(accounting_post_source.source_id)
    when 'asset_disposal' then "better_supabase"."accounting_asset_disposal_lines"(accounting_post_source.source_id)
    when 'lease_rent' then "better_supabase"."accounting_lease_rent_lines"(accounting_post_source.source_id)
    when 'lease_payment' then "better_supabase"."accounting_lease_payment_lines"(accounting_post_source.source_id)
    when 'expense_report' then "better_supabase"."accounting_expense_report_lines"(accounting_post_source.source_id)
    when 'expense_reimbursement' then "better_supabase"."accounting_expense_reimbursement_lines"(accounting_post_source.source_id)
    when 'gift' then "better_supabase"."accounting_gift_lines"(accounting_post_source.source_id)
    when 'production_order' then "better_supabase"."accounting_production_order_lines"(accounting_post_source.source_id)
    when 'bank_transaction' then "better_supabase"."accounting_bank_transaction_lines"(accounting_post_source.source_id)
    when 'till_count' then "better_supabase"."accounting_till_count_lines"(accounting_post_source.source_id)
    when 'till_deposit' then "better_supabase"."accounting_till_deposit_lines"(accounting_post_source.source_id)
  end;
  v_kind := case accounting_post_source.source_type
    when 'stock_movement' then 'general'
    when 'invoice' then 'sales'
    when 'invoice_payment' then 'bank'
    when 'invoice_charge' then 'sales'
    when 'invoice_discount' then 'general'
    when 'invoice_write_off' then 'general'
    when 'invoice_party_payment' then 'bank'
    when 'invoice_credit_application' then 'general'
    when 'invoice_payment_reversal' then 'bank'
    when 'asset_depreciation' then 'general'
    when 'asset_disposal' then 'general'
    when 'lease_rent' then 'sales'
    when 'lease_payment' then 'bank'
    when 'expense_report' then 'purchase'
    when 'expense_reimbursement' then 'bank'
    when 'gift' then 'bank'
    when 'production_order' then 'general'
    when 'bank_transaction' then 'bank'
    when 'till_count' then 'cash'
    when 'till_deposit' then 'bank'
  end;
  if v_doc is null or jsonb_typeof(v_doc -> 'lines') is distinct from 'array' then
    return null;
  end if;
  v_tenant := (v_doc ->> 'organizationId')::uuid;
  select * into v_settings from "better_supabase"."accounting_settings" y where y."tenant_id" = v_tenant;
  if not found then
    return null;
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'accounting-source:' || v_tenant::text || ':' || accounting_post_source.source_type || ':' || accounting_post_source.source_id, 0));
  select * into v_row from "better_supabase"."accounting_entries" y
  where y."tenant_id" = v_tenant and y."source_type" = accounting_post_source.source_type
    and y."source_id" = accounting_post_source.source_id and y."status" <> 'reversed';
  if found then
    return v_row."id";
  end if;
  if jsonb_typeof(v_doc -> 'reverses') = 'object' then
    select * into v_original from "better_supabase"."accounting_entries" y
    where y."tenant_id" = v_tenant and y."source_type" = v_doc -> 'reverses' ->> 'sourceType'
      and y."source_id" = v_doc -> 'reverses' ->> 'sourceId' and y."status" <> 'reversed'
    for update;
    if not found then
      return null;
    end if;
    if v_original."status" = 'draft' then
      delete from "better_supabase"."accounting_entries" y where y."id" = v_original."id";
      return null;
    end if;
  end if;
  v_date := coalesce((v_doc ->> 'entryDate')::date, current_date);
  v_kind := coalesce(v_doc ->> 'journal', v_kind);
  if coalesce(v_doc ->> 'journalId', '') ~ '^[0-9a-fA-F-]{36}$' then
    select * into v_journal from "better_supabase"."accounting_journals" y
    where y."tenant_id" = v_tenant and y."id" = (v_doc ->> 'journalId')::uuid;
  end if;
  if v_journal."id" is null then
    select * into v_journal from "better_supabase"."accounting_journals" y
    where y."tenant_id" = v_tenant and y."type" = v_kind order by y."code" limit 1;
  end if;
  if v_journal."id" is null then
    raise exception 'the organization has no journal of the type this document books in' using errcode = 'P0002', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
  end if;
  for v_line in select q.value from jsonb_array_elements(v_doc -> 'lines') q loop
    v_amount := coalesce((v_line.value ->> 'debit')::bigint, 0) - coalesce((v_line.value ->> 'credit')::bigint, 0);
    continue when v_amount = 0;
    v_tax := null;
    if v_line.value ->> 'taxCode' is not null then
      select * into v_tax from "better_supabase"."tax_codes" y
      where y."tenant_id" = v_tenant and y."code" = v_line.value ->> 'taxCode' and y."archived_at" is null
      order by y."legal_entity_id" nulls first limit 1;
    end if;
    if v_tax."id" is null and coalesce(v_line.value ->> 'taxRateBps', '') ~ '^[0-9]{1,6}$' then
      select * into v_tax from "better_supabase"."tax_codes" y
      where y."tenant_id" = v_tenant and "better_supabase"."tax_rate_on"(y."id", v_date) = (v_line.value ->> 'taxRateBps')::integer
        and y."type" = case when v_journal."type" = 'purchase' then 'purchase' else 'sales' end
        and y."archived_at" is null
      order by y."legal_entity_id" nulls first, y."code" limit 1;
    end if;
    v_account := null;
    if v_line.value ->> 'role' in ('tax_payable', 'tax_receivable') and v_tax."id" is not null then
      v_account := case when v_tax."type" = 'purchase' then v_tax."purchase_account_id"
        else coalesce(v_tax."sales_account_id", v_tax."purchase_account_id") end;
    elsif coalesce(v_line.value ->> 'accountId', '') ~ '^[0-9a-fA-F-]{36}$' then
      select y."id" into v_account from "better_supabase"."accounting_accounts" y where y."id" = (v_line.value ->> 'accountId')::uuid and y."tenant_id" = v_tenant and y."archived_at" is null;
    elsif v_line.value ->> 'accountCode' is not null then
      select y."id" into v_account from "better_supabase"."accounting_accounts" y where y."code" = v_line.value ->> 'accountCode' and y."tenant_id" = v_tenant and y."archived_at" is null;
    elsif v_line.value ->> 'role' is not null then
      select y."id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = v_line.value ->> 'role' and y."archived_at" is null;
    end if;
    if v_account is null then
      select y."id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = 'suspense' and y."archived_at" is null;
    end if;
    if v_account is null then
      raise exception 'no account plays the role a document line needs, and no account plays suspense' using errcode = 'P0002', hint = 'ACCOUNTING_ROLE_UNMAPPED';
    end if;
    v_currency := upper(coalesce(v_line.value ->> 'currency', v_doc ->> 'currency', v_settings."functional_currency"));
    v_rate := null;
    v_functional := v_amount;
    if v_currency <> v_settings."functional_currency" then
      v_rate := "better_supabase"."accounting_fx_rate"(v_tenant, v_currency, v_settings."functional_currency", v_date);
      -- A line that settles another document's open balance (a payment on an
      -- invoice) is carried at the rate snapshot the entry of that document
      -- stored when it was issued; the cash side stays at today's rate, and the
      -- difference goes to fx_gain or fx_loss below.
      v_snapshot := null;
      if jsonb_typeof(v_line.value -> 'settles') = 'object' then
        select z."fx_rate" into v_snapshot from "better_supabase"."accounting_entry_lines" z
        join "better_supabase"."accounting_entries" n on n."id" = z."entry_id"
        where n."tenant_id" = v_tenant and n."source_type" = v_line.value -> 'settles' ->> 'sourceType'
          and n."source_id" = v_line.value -> 'settles' ->> 'sourceId' and n."status" = 'posted'
          and z."account_id" = v_account and z."currency" = v_currency and z."fx_rate" is not null
        order by n."entry_date", z."position" limit 1;
        if v_snapshot is not null then
          v_rate := v_snapshot;
          v_settles := true;
        end if;
      end if;
      v_functional := round(v_amount * v_rate)::bigint;
      continue when v_functional = 0;
    end if;
    v_accounts := v_accounts || v_account;
    v_functionals := v_functionals || v_functional;
    v_amounts := v_amounts || v_amount;
    v_currencies := v_currencies || v_currency;
    v_rates := v_rates || v_rate;
    v_taxes := v_taxes || v_tax."id";
    v_parties := v_parties || case when coalesce(v_line.value ->> 'partyId', '') ~ '^[0-9a-fA-F-]{36}$' then (v_line.value ->> 'partyId')::uuid end;
    v_dimensions := v_dimensions || case when jsonb_typeof(v_line.value -> 'dimensions') = 'object' then v_line.value -> 'dimensions' else '{}'::jsonb end;
    v_descriptions := v_descriptions || left(nullif(trim(v_line.value ->> 'description'), ''), 500);
  end loop;
  if coalesce(array_length(v_accounts, 1), 0) < 2 then
    return null;
  end if;
  select coalesce(sum(u), 0) into v_diff from unnest(v_functionals) u;
  -- A settlement books what the exchange rate moved since the document was
  -- issued as a realized gain (a credit) or loss (a debit).
  if v_settles and v_diff <> 0 then
    select y."id" into v_fx from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = case when v_diff > 0 then 'fx_gain' else 'fx_loss' end and y."archived_at" is null;
    if v_fx is null then
      raise exception 'no account plays the fx_gain or fx_loss role an exchange difference needs' using errcode = 'P0002', hint = 'ACCOUNTING_FX_ACCOUNT_MISSING';
    end if;
    v_accounts := v_accounts || v_fx;
    v_functionals := v_functionals || (-v_diff);
    v_amounts := v_amounts || (-v_diff);
    v_currencies := v_currencies || v_settings."functional_currency"::text;
    v_rates := v_rates || null::numeric;
    v_taxes := v_taxes || null::uuid;
    v_parties := v_parties || null::uuid;
    v_dimensions := v_dimensions || '{}'::jsonb;
    v_descriptions := v_descriptions || 'Realized exchange difference'::text;
    v_diff := 0;
  end if;
  -- Converting each line rounds on its own; the difference goes to the
  -- largest line on the side that is short.
  if v_diff <> 0 then
    select q.n into v_largest from unnest(v_functionals) with ordinality q(amount, n)
    where sign(q.amount) = -sign(v_diff) order by abs(q.amount) desc limit 1;
    if v_largest is null then
      raise exception 'the document''s lines don''t balance' using errcode = '23514', hint = 'ACCOUNTING_ENTRY_UNBALANCED';
    end if;
    v_functionals[v_largest] := v_functionals[v_largest] - v_diff;
  end if;
  insert into "better_supabase"."accounting_entries" ("tenant_id", "journal_id", "entry_date", "reference", "source_type", "source_id", "reverses_id", "memo", "memo_key", "memo_params", "created_by", "period_id")
  values (v_tenant, v_journal."id", v_date, left(nullif(trim(v_doc ->> 'reference'), ''), 200),
    accounting_post_source.source_type, accounting_post_source.source_id, v_original."id", left(nullif(trim(v_doc ->> 'memo'), ''), 2000), nullif(v_doc ->> 'memoKey', ''), case when jsonb_typeof(v_doc -> 'memoParams') = 'object' then v_doc -> 'memoParams' end, auth.uid(),
    (select y."id" from "better_supabase"."accounting_periods" y where y."tenant_id" = v_tenant and v_date >= y."starts_on" and v_date <= y."ends_on"))
  returning * into v_row;
  insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency",
    "amount_currency", "fx_rate", "tax_code_id", "party_id", "dimensions", "description")
  select v_tenant, v_row."id", u.n, u.account, greatest(u.functional, 0), greatest(-u.functional, 0), u.currency,
    case when u.rate is null then u.functional else u.amount end, u.rate, u.tax, u.party, u.dimensions, u.description
  from unnest(v_accounts, v_functionals, v_amounts, v_currencies, v_rates, v_taxes, v_parties, v_dimensions, v_descriptions)
    with ordinality u(account, functional, amount, currency, rate, tax, party, dimensions, description, n);
  if v_original."id" is not null then
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_accounting_entry_reverse"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_original."id";
    end if;
  end;
    v_row := "better_supabase"."accounting_post"(v_row."id");
    update "better_supabase"."accounting_entries" y set "status" = 'reversed', "updated_at" = now() where y."id" = v_original."id"
    returning * into v_original;
    perform "better_supabase".emit_event('accounting_entry.reversed', jsonb_build_object('organizationId', v_original."tenant_id", 'id', v_original."id", 'journalId', v_original."journal_id", 'number', v_original."number", 'sourceType', v_original."source_type", 'sourceId', v_original."source_id", 'reversalId', v_row."id"), 'accounting-entries/' || v_original."id"::text, (v_original."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_entry.reversed',
    category => 'data',
    target_type => 'accounting_entry',
    record_id => v_original."id"::text,
    target_label => v_original."number",
    summary => 'reversed entry ' || v_original."number" || ' with ' || v_row."number",
    summary_params => jsonb_build_object('number', v_original."number", 'reversalNumber', v_row."number"),
    tenant => (v_original."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_original."tenant_id", 'id', v_original."id", 'journalId', v_original."journal_id", 'number', v_original."number", 'sourceType', v_original."source_type", 'sourceId', v_original."source_id", 'reversalId', v_row."id")
  );
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_accounting_entry_reverse"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_original."id";
    end if;
  end;
    return v_row."id";
  end if;
  select * into v_period from "better_supabase"."accounting_periods" y where y."id" = v_row."period_id";
  if found and v_period."status" = 'open'
    and (v_settings."lock_date" is null or v_date > v_settings."lock_date") then
    perform "better_supabase"."accounting_post"(v_row."id");
  end if;
  return v_row."id";
end;
$$;

create or replace function "better_supabase"."accounting_invoice_payment_lines"(source_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'organizationId', inv."tenant_id",
    'entryDate', (y."effective_at" at time zone 'UTC')::date,
    'currency', inv."currency",
    'reference', coalesce(y."metadata" ->> 'reference', inv."identifier"),
    'memo', 'Payment of ' || coalesce(inv."identifier", inv."title"), 'memoKey', 'accounting.invoice_payment', 'memoParams', jsonb_build_object('invoice', coalesce(inv."identifier", inv."title")),
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'bank', case when inv."direction" = 'purchase' then 'credit' else 'debit' end, p.amount::text),
      jsonb_strip_nulls(jsonb_build_object('role', case when inv."direction" = 'purchase' then 'payable' else 'receivable' end, case when inv."direction" = 'purchase' then 'debit' else 'credit' end, p.amount::text, 'partyId', inv."company_id"::text, 'settles', jsonb_build_object('sourceType', 'invoice', 'sourceId', inv."id"::text))))
  )
  from "better_supabase"."ledger_transactions" y
  join "better_supabase"."invoices" inv on inv."id" = (y."metadata" ->> 'invoiceId')::uuid
  cross join lateral (
    select sum(e."amount") as amount from "better_supabase"."ledger_entries" e
    join "better_supabase"."ledger_accounts" a on a."id" = e."account_id"
    where e."transaction_id" = y."id" and a."code" = case when inv."direction" = 'purchase' then 'invoices:paid:' || inv."currency" else 'invoices:cash:' || inv."currency" end
  ) p
  where y."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."ledger_transactions")."id") and y."reference_type" = 'invoices' and p.amount <> 0
$$;

create or replace function "better_supabase"."set_accounting_fx_rates"(tenant uuid, rates jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb;
  v_base text;
  v_quote text;
  v_count integer := 0;
  v_added integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_accounting_fx_rates.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage exchange rates' using errcode = '42501', hint = 'ACCOUNTING_FX_RATE_FORBIDDEN';
  end if;
  if jsonb_typeof(set_accounting_fx_rates.rates) is distinct from 'array' then
    raise exception 'rates is an array of base, quote, onDate and rate' using errcode = '22023', hint = 'ACCOUNTING_FX_RATE_INVALID';
  end if;
  for v_item in select q.value from jsonb_array_elements(set_accounting_fx_rates.rates) q loop
    v_base := upper(trim(v_item ->> 'base'));
    v_quote := upper(trim(v_item ->> 'quote'));
    if coalesce(v_base, '') !~ '^[A-Z]{3}$' or coalesce(v_quote, '') !~ '^[A-Z]{3}$' or v_base = v_quote
      or coalesce(v_item ->> 'onDate', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or coalesce(v_item ->> 'rate', '') !~ '^[0-9]+(\.[0-9]+)?$' or (v_item ->> 'rate')::numeric <= 0 then
      raise exception 'a rate needs two different ISO 4217 codes, a date and a positive decimal rate' using errcode = '22023', hint = 'ACCOUNTING_FX_RATE_INVALID';
    end if;
    insert into "better_supabase"."accounting_fx_rates" ("tenant_id", "base", "quote", "on_date", "rate")
    values (set_accounting_fx_rates.tenant, v_base, v_quote, (v_item ->> 'onDate')::date, (v_item ->> 'rate')::numeric)
    on conflict ("tenant_id", "base", "quote", "on_date") do nothing;
    get diagnostics v_added = row_count;
    v_count := v_count + v_added;
  end loop;
  return v_count;
end;
$$;

create or replace function "better_supabase"."list_accounting_fx_targets"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('organizationId', y."tenant_id", 'functionalCurrency', y."functional_currency")
    order by y."tenant_id"), '[]'::jsonb)
  from "better_supabase"."accounting_settings" y
$$;

create or replace function "better_supabase"."revalue_accounting_currencies"(tenant uuid, as_of date, reverse_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_settings "better_supabase"."accounting_settings"%rowtype;
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_journal uuid;
  v_account uuid;
  v_entry "better_supabase"."accounting_entries"%rowtype;
  v_reversal "better_supabase"."accounting_entries"%rowtype;
  v_reverse_on date := revalue_accounting_currencies.reverse_on;
  v_row record;
  v_rate numeric;
  v_target bigint;
  v_adjustment bigint;
  v_gain bigint := 0;
  v_loss bigint := 0;
  v_position smallint := 0;
  v_adjustments jsonb := '[]'::jsonb;
  v_lines integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', revalue_accounting_currencies.tenant, 'accounting.post'), false)) then
    raise exception 'not allowed to post accounting entries' using errcode = '42501', hint = 'ACCOUNTING_ENTRY_FORBIDDEN';
  end if;
  select * into v_settings from "better_supabase"."accounting_settings" y where y."tenant_id" = revalue_accounting_currencies.tenant;
  if not found then
    raise exception 'accounting isn''t set up for this organization; call setup_accounting first' using errcode = 'P0002', hint = 'ACCOUNTING_SETTING_NOT_FOUND';
  end if;
  if revalue_accounting_currencies.as_of is null then
    raise exception 'a revaluation needs the date to revalue at' using errcode = '22023', hint = 'ACCOUNTING_FX_REVALUATION_INVALID';
  end if;
  select * into v_period from "better_supabase"."accounting_periods" y
  where y."tenant_id" = revalue_accounting_currencies.tenant
    and revalue_accounting_currencies.as_of between y."starts_on" and y."ends_on";
  if not found then
    raise exception 'no period covers the date; open its fiscal year first' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  v_reverse_on := coalesce(v_reverse_on, v_period."ends_on" + 1);
  if v_reverse_on <= revalue_accounting_currencies.as_of then
    raise exception 'the reversal date must be after the revaluation date' using errcode = '22023', hint = 'ACCOUNTING_FX_REVALUATION_INVALID';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'accounting-fx-revaluation:' || revalue_accounting_currencies.tenant::text || ':' || revalue_accounting_currencies.as_of::text, 0));
  select * into v_entry from "better_supabase"."accounting_entries" y
  where y."tenant_id" = revalue_accounting_currencies.tenant and y."source_type" = 'fx_revaluation'
    and y."source_id" = revalue_accounting_currencies.as_of::text and y."reverses_id" is null;
  if found then
    select * into v_reversal from "better_supabase"."accounting_entries" y where y."reverses_id" = v_entry."id";
    return jsonb_build_object('organizationId', revalue_accounting_currencies.tenant, 'asOf', revalue_accounting_currencies.as_of,
      'reverseOn', v_reversal."entry_date", 'entryId', v_entry."id", 'reversalId', v_reversal."id", 'created', false,
      'adjustments', coalesce((select jsonb_agg(jsonb_build_object('accountId', z."account_id", 'currency', z."currency",
        'rate', z."fx_rate"::text, 'adjustment', (z."debit" - z."credit")::text) order by z."position")
        from "better_supabase"."accounting_entry_lines" z where z."entry_id" = v_entry."id" and z."fx_rate" is not null), '[]'::jsonb));
  end if;
  select y."id" into v_journal from "better_supabase"."accounting_journals" y
  where y."tenant_id" = revalue_accounting_currencies.tenant and y."type" = 'general'
  order by y."code" limit 1;
  if v_journal is null then
    raise exception 'a revaluation needs a general journal' using errcode = 'P0002', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
  end if;
  for v_row in
    select z."account_id" as account, z."currency" as currency, w."code" as code, w."normal_side" as normal_side,
      sum(z."amount_currency") as balance, sum(z."debit") - sum(z."credit") as booked
    from "better_supabase"."accounting_entry_lines" z
    join "better_supabase"."accounting_entries" n on n."id" = z."entry_id"
    join "better_supabase"."accounting_accounts" w on w."id" = z."account_id"
    where n."tenant_id" = revalue_accounting_currencies.tenant and n."status" in ('posted', 'reversed')
      and n."entry_date" <= revalue_accounting_currencies.as_of
      and z."currency" <> v_settings."functional_currency"
      and (w."reconcilable" or exists (
        select 1 from "better_supabase"."accounting_account_roles" q where q."account_id" = w."id" and q."role" in ('receivable', 'payable', 'bank')))
    group by z."account_id", z."currency", w."code", w."normal_side"
    order by w."code", z."currency"
  loop
    v_rate := "better_supabase"."accounting_fx_rate"(revalue_accounting_currencies.tenant, v_row.currency, v_settings."functional_currency", revalue_accounting_currencies.as_of);
    v_target := round(v_row.balance * v_rate)::bigint;
    v_adjustment := v_target - v_row.booked;
    continue when v_adjustment = 0;
    if v_lines = 0 then
      insert into "better_supabase"."accounting_entries" ("tenant_id", "journal_id", "entry_date", "source_type", "source_id", "memo", "created_by")
      values (revalue_accounting_currencies.tenant, v_journal, revalue_accounting_currencies.as_of, 'fx_revaluation',
        revalue_accounting_currencies.as_of::text, 'Unrealized exchange differences at ' || revalue_accounting_currencies.as_of::text, auth.uid())
      returning * into v_entry;
    end if;
    v_lines := v_lines + 1;
    v_position := v_position + 1;
    -- The line keeps the currency and no amount in it: only the functional
    -- value of the balance moves, so later revaluations still see the balance.
    insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency",
      "amount_currency", "fx_rate", "description")
    values (revalue_accounting_currencies.tenant, v_entry."id", v_position, v_row.account, greatest(v_adjustment, 0), greatest(-v_adjustment, 0),
      v_row.currency, 0, v_rate, 'Revaluation of ' || v_row.currency);
    -- Whether the move is a gain depends on the side the account normally
    -- holds: more assets or fewer liabilities is a gain.
    if (v_adjustment > 0) = (v_row.normal_side = 'debit') then
      v_gain := v_gain + abs(v_adjustment);
    else
      v_loss := v_loss + abs(v_adjustment);
    end if;
    v_adjustments := v_adjustments || jsonb_build_object('accountId', v_row.account, 'currency', v_row.currency,
      'rate', v_rate::text, 'adjustment', v_adjustment::text);
  end loop;
  if v_lines = 0 then
    return jsonb_build_object('organizationId', revalue_accounting_currencies.tenant, 'asOf', revalue_accounting_currencies.as_of,
      'reverseOn', v_reverse_on, 'entryId', null, 'reversalId', null, 'created', false, 'adjustments', '[]'::jsonb);
  end if;
  if v_gain > 0 then
    select z."account_id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = revalue_accounting_currencies.tenant and z."role" = 'fx_gain' and y."archived_at" is null;
    if v_account is null then
      raise exception 'no account plays the fx_gain or fx_loss role an exchange difference needs' using errcode = 'P0002', hint = 'ACCOUNTING_FX_ACCOUNT_MISSING';
    end if;
    v_position := v_position + 1;
    insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency", "amount_currency", "description")
    values (revalue_accounting_currencies.tenant, v_entry."id", v_position, v_account, 0, v_gain, v_settings."functional_currency", -v_gain, 'Unrealized exchange gain');
  end if;
  if v_loss > 0 then
    select z."account_id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = revalue_accounting_currencies.tenant and z."role" = 'fx_loss' and y."archived_at" is null;
    if v_account is null then
      raise exception 'no account plays the fx_gain or fx_loss role an exchange difference needs' using errcode = 'P0002', hint = 'ACCOUNTING_FX_ACCOUNT_MISSING';
    end if;
    v_position := v_position + 1;
    insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency", "amount_currency", "description")
    values (revalue_accounting_currencies.tenant, v_entry."id", v_position, v_account, v_loss, 0, v_settings."functional_currency", v_loss, 'Unrealized exchange loss');
  end if;
  v_entry := "better_supabase"."accounting_post"(v_entry."id");
  v_reversal := "better_supabase"."accounting_reverse"(v_entry."id", v_reverse_on);
  return jsonb_build_object('organizationId', revalue_accounting_currencies.tenant, 'asOf', revalue_accounting_currencies.as_of,
    'reverseOn', v_reverse_on, 'entryId', v_entry."id", 'reversalId', v_reversal."id", 'created', true, 'adjustments', v_adjustments);
end;
$$;

create or replace function "api"."set_accounting_fx_rates"(tenant uuid, rates jsonb)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_accounting_fx_rates"($1, $2) $$;

create or replace function "api"."list_accounting_fx_targets"()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_accounting_fx_targets"() $$;

create or replace function "api"."revalue_accounting_currencies"(tenant uuid, as_of date, reverse_on date default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."revalue_accounting_currencies"($1, $2, $3) $$;

revoke execute on function "better_supabase"."set_accounting_fx_rates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_accounting_fx_rates"(uuid, jsonb) to authenticated, service_role;
revoke execute on function "api"."set_accounting_fx_rates"(uuid, jsonb) from public, anon;
grant execute on function "api"."set_accounting_fx_rates"(uuid, jsonb) to authenticated, service_role;
revoke execute on function "better_supabase"."list_accounting_fx_targets"() from public, anon, authenticated;
grant execute on function "better_supabase"."list_accounting_fx_targets"() to service_role;
revoke execute on function "api"."list_accounting_fx_targets"() from public, anon, authenticated;
grant execute on function "api"."list_accounting_fx_targets"() to service_role;
revoke execute on function "better_supabase"."revalue_accounting_currencies"(uuid, date, date) from public, anon;
grant execute on function "better_supabase"."revalue_accounting_currencies"(uuid, date, date) to authenticated, service_role;
revoke execute on function "api"."revalue_accounting_currencies"(uuid, date, date) from public, anon;
grant execute on function "api"."revalue_accounting_currencies"(uuid, date, date) to authenticated, service_role;
