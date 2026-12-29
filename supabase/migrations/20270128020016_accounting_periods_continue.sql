SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.accounting_booking_date (
  tenant     uuid,
  entry_date date
)
  RETURNS date
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_lock date;
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_next date;
begin
  perform "better_supabase"."accounting_continue_periods"(accounting_booking_date.tenant, accounting_booking_date.entry_date);
  select y."lock_date" into v_lock from "better_supabase"."accounting_settings" y where y."tenant_id" = accounting_booking_date.tenant;
  select * into v_period from "better_supabase"."accounting_periods" y where y."tenant_id" = accounting_booking_date.tenant
    and accounting_booking_date.entry_date >= y."starts_on" and accounting_booking_date.entry_date <= y."ends_on";
  if not found or (v_period."status" = 'open' and (v_lock is null or accounting_booking_date.entry_date > v_lock)) then
    return accounting_booking_date.entry_date;
  end if;
  perform "better_supabase"."accounting_continue_periods"(accounting_booking_date.tenant, current_date);
  select greatest(y."starts_on", v_lock + 1) into v_next from "better_supabase"."accounting_periods" y
  where y."tenant_id" = accounting_booking_date.tenant and y."status" = 'open'
    and y."ends_on" > accounting_booking_date.entry_date and (v_lock is null or y."ends_on" > v_lock)
  order by y."starts_on" limit 1;
  return coalesce(v_next, accounting_booking_date.entry_date);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.accounting_continue_periods (
  tenant     uuid,
  entry_date date
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_start date;
begin
  if accounting_continue_periods.entry_date > current_date + interval '1 year' then
    return;
  end if;
  loop
    select max(y."ends_on") + 1 into v_start from "better_supabase"."accounting_periods" y where y."tenant_id" = accounting_continue_periods.tenant;
    exit when v_start is null or accounting_continue_periods.entry_date < v_start;
    insert into "better_supabase"."accounting_periods" ("tenant_id", "fiscal_year", "number", "starts_on", "ends_on")
    select accounting_continue_periods.tenant, extract(year from v_start)::integer, n,
      (v_start + make_interval(months => n - 1))::date,
      (v_start + make_interval(months => n) - interval '1 day')::date
    from generate_series(1, 12) n
    on conflict ("tenant_id", "fiscal_year", "number") do nothing;
    exit when not found;
  end loop;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.accounting_post_source (
  source_type text,
  source_id   text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
  v_booked date;
  v_line record;
  v_amount bigint;
  v_functional bigint;
  v_rate numeric;
  v_snapshot numeric;
  v_settles boolean := false;
  v_fx uuid;
  v_currency text;
  v_account uuid;
  v_posting text;
  v_customer_group text;
  v_product_group text;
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
    or accounting_post_source.source_type not in ('stock_movement', 'invoice', 'invoice_payment', 'invoice_charge', 'invoice_discount', 'invoice_write_off', 'invoice_party_payment', 'invoice_credit_application', 'invoice_payment_reversal', 'asset_depreciation', 'asset_disposal', 'lease_rent', 'lease_payment', 'expense_report', 'expense_reimbursement', 'gift', 'production_order', 'bank_transaction', 'till_count', 'till_deposit', 'stored_value_issue', 'stored_value_release', 'stored_value_refund') then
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
    when 'stored_value_issue' then "better_supabase"."accounting_stored_value_issue_lines"(accounting_post_source.source_id)
    when 'stored_value_release' then "better_supabase"."accounting_stored_value_release_lines"(accounting_post_source.source_id)
    when 'stored_value_refund' then "better_supabase"."accounting_stored_value_refund_lines"(accounting_post_source.source_id)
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
    when 'stored_value_issue' then 'bank'
    when 'stored_value_release' then 'general'
    when 'stored_value_refund' then 'bank'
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
  v_booked := "better_supabase"."accounting_booking_date"(v_tenant, v_date);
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
    raise exception 'the organization has no journal of the type this document books in' using errcode = 'BSCFG', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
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
      -- A code without an account books to the account of the tax role.
      if v_account is null then
        select y."id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = v_line.value ->> 'role' and y."archived_at" is null;
      end if;
    elsif coalesce(v_line.value ->> 'accountId', '') ~ '^[0-9a-fA-F-]{36}$' then
      select y."id" into v_account from "better_supabase"."accounting_accounts" y where y."id" = (v_line.value ->> 'accountId')::uuid and y."tenant_id" = v_tenant and y."archived_at" is null;
    elsif v_line.value ->> 'accountCode' is not null then
      select y."id" into v_account from "better_supabase"."accounting_accounts" y where y."code" = v_line.value ->> 'accountCode' and y."tenant_id" = v_tenant and y."archived_at" is null;
    elsif v_line.value ->> 'role' is not null then
      -- The posting setup matrix decides the account of a sales, discount, cost
      -- of goods or purchase line; the role's account is the fallback.
      v_posting := coalesce(nullif(v_line.value ->> 'postingAccount', ''),
        case when v_line.value ->> 'role' = 'revenue' then 'sales'
          when v_line.value ->> 'role' = 'cogs' then 'cogs'
          when v_line.value ->> 'role' = 'expense' and v_journal."type" = 'purchase' then 'purchase' end);
      if v_posting in ('sales', 'sales_discount', 'cogs', 'purchase') then
        v_customer_group := coalesce(nullif(trim(v_line.value ->> 'customerGroup'), ''), nullif(trim(v_doc ->> 'customerGroup'), ''), '');
        v_product_group := coalesce(nullif(trim(v_line.value ->> 'productGroup'), ''), '');
        v_account := "better_supabase"."accounting_posting_account"(v_tenant, v_customer_group, v_product_group, v_posting);
        if v_account is null and (v_customer_group <> '' or v_product_group <> '') then
          perform "better_supabase"."accounting_posting_gap"(v_tenant, v_customer_group, v_product_group, v_posting);
          raise warning 'ACCOUNTING_POSTING_SETUP_MISSING: no posting setup names a % account for customer group "%" and product group "%"; the role account is used', v_posting, v_customer_group, v_product_group;
        end if;
      end if;
      if v_account is null then
        select y."id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = v_line.value ->> 'role' and y."archived_at" is null;
      end if;
    end if;
    if v_account is null then
      select y."id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = 'suspense' and y."archived_at" is null;
    end if;
    if v_account is null then
      raise exception 'no account plays the role a document line needs, and no account plays suspense' using errcode = 'BSCFG', hint = 'ACCOUNTING_ROLE_UNMAPPED';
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
      select y."id" into v_fx from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = 'suspense' and y."archived_at" is null;
    end if;
    if v_fx is null then
      raise exception 'no account plays the fx_gain or fx_loss role an exchange difference needs, and no account plays suspense' using errcode = 'BSCFG', hint = 'ACCOUNTING_FX_ACCOUNT_MISSING';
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
  values (v_tenant, v_journal."id", v_booked, left(nullif(trim(v_doc ->> 'reference'), ''), 200),
    accounting_post_source.source_type, accounting_post_source.source_id, v_original."id", left(nullif(trim(v_doc ->> 'memo'), ''), 2000), nullif(v_doc ->> 'memoKey', ''), case when jsonb_typeof(v_doc -> 'memoParams') = 'object' then v_doc -> 'memoParams' end, auth.uid(),
    (select y."id" from "better_supabase"."accounting_periods" y where y."tenant_id" = v_tenant and v_booked >= y."starts_on" and v_booked <= y."ends_on"))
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
    and (v_settings."lock_date" is null or v_booked > v_settings."lock_date") then
    perform "better_supabase"."accounting_post"(v_row."id");
  end if;
  return v_row."id";
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.accounting_reverse_source (
  tenant      uuid,
  source_type text,
  source_id   text,
  entry_date  date DEFAULT NULL::date
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_entries"%rowtype;
begin
  select * into v_row from "better_supabase"."accounting_entries" y
  where y."tenant_id" = accounting_reverse_source.tenant and y."source_type" = accounting_reverse_source.source_type
    and y."source_id" = accounting_reverse_source.source_id and y."status" <> 'reversed'
  for update;
  if not found then
    return null;
  end if;
  if v_row."status" = 'draft' then
    delete from "better_supabase"."accounting_entries" y where y."id" = v_row."id";
    return null;
  end if;
  return ("better_supabase"."accounting_reverse"(v_row."id",
    "better_supabase"."accounting_booking_date"(v_row."tenant_id", coalesce(accounting_reverse_source.entry_date, current_date))))."id";
end;
$function$;

REVOKE ALL ON FUNCTION "better_supabase"."accounting_booking_date"(uuid, date) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."accounting_continue_periods"(uuid, date) FROM PUBLIC;
