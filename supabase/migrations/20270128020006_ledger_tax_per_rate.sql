SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.accounting_invoice_lines (
  source_id text
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  with inv as (
    select x."id" as id, x."tenant_id" as tenant, x."issued_on" as issued_on, x."currency" as currency,
      x."identifier" as identifier, x."title" as title, x."subtotal" as subtotal, x."tax_total" as tax_total,
      x."total" as total, x."company_id"::text as party,
      case when x."kind" = 'credit_note' then -1 else 1 end as sign,
      x."direction" = 'purchase' as purchase, nullif(x."dimensions", '{}'::jsonb) as dimensions,
      x."purchase_order_id" is not null as ordered
    from "better_supabase"."invoices" x
    where x."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."invoices")."id") and x."status" not in ('draft', 'void')
  ),
  counted as (
    select (g.value ->> 'rate')::integer as rate, g.value ->> 'code' as code, (g.value ->> 'net')::bigint as net, (g.value ->> 'tax')::bigint as tax
    from inv cross join lateral jsonb_array_elements("better_supabase"."invoice_totals_by_rate"(inv.id) -> 'groups') g
  ),
  rates as (
    select g.rate, g.code,
      case when sum(g.net) over () = inv.subtotal then g.net else case when coalesce(sum(g.net) over (), 0) = 0
        then case when row_number() over w = count(*) over () then inv.subtotal else 0 end
        else round(inv.subtotal * sum(g.net) over w / sum(g.net) over ()) - round(inv.subtotal * (sum(g.net) over w - g.net) / sum(g.net) over ())
      end end as net,
      case when sum(g.tax) over () = inv.tax_total then g.tax else case when coalesce(sum(g.tax) over (), 0) = 0
        then case when row_number() over w = count(*) over () then inv.tax_total else 0 end
        else round(inv.tax_total * sum(g.tax) over w / sum(g.tax) over ()) - round(inv.tax_total * (sum(g.tax) over w - g.tax) / sum(g.tax) over ())
      end end as tax
    from counted g cross join inv
    window w as (order by g.rate, g.code nulls first rows between unbounded preceding and current row)
  ),
  parts as (
    select l."tax_rate_bps" as rate, l."tax_code"::text as code, (inv.purchase and inv.ordered and l."product_id" is not null) as clearing, case when inv.purchase then coalesce(l."dimensions", '{}'::jsonb) else '{}'::jsonb end as dim, sum(round(l."quantity" * l."unit_amount") - (round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))) as net
    from "better_supabase"."invoice_lines" l cross join inv
    where l."parent_id" = inv.id and inv.purchase and true
    group by 1, 2, 3, 4
  ),
  shares as (
    select r.rate, r.code, coalesce(p.clearing, false) as clearing, coalesce(p.dim, '{}'::jsonb) as dim,
      case when coalesce(sum(p.net) over (partition by r.rate, r.code), 0) = 0
        then case when row_number() over w = count(*) over (partition by r.rate, r.code) then r.net else 0 end
        else round(r.net * sum(p.net) over w / sum(p.net) over (partition by r.rate, r.code)) - round(r.net * (sum(p.net) over w - p.net) / sum(p.net) over (partition by r.rate, r.code))
      end as net
    from rates r left join parts p on p.rate = r.rate and p.code is not distinct from r.code
    window w as (partition by r.rate, r.code order by p.clearing, p.dim::text rows between unbounded preceding and current row)
  )
  select jsonb_build_object(
    'organizationId', inv.tenant,
    'entryDate', inv.issued_on,
    'currency', inv.currency,
    'reference', inv.identifier,
    'memo', inv.title,
    'lines', case when inv.purchase then jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('role', 'payable', 'credit', (inv.sign * inv.total)::text, 'partyId', inv.party)))
      || coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('role', case when s.clearing then 'payable' else 'expense' end, 'debit', (inv.sign * s.net)::text, 'taxCode', s.code, 'taxRateBps', s.rate, 'dimensions', case when not s.clearing then nullif(coalesce(inv.dimensions, '{}'::jsonb) || s.dim, '{}'::jsonb) end))) from shares s where s.net <> 0), '[]'::jsonb)
      || coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('role', 'tax_receivable', 'debit', (inv.sign * s.tax)::text, 'taxCode', s.code, 'taxRateBps', s.rate, 'partyId', inv.party))) from rates s where s.tax <> 0), '[]'::jsonb) else jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('role', 'receivable', 'debit', (inv.sign * inv.total)::text, 'partyId', inv.party)))
      || coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('role', 'revenue', 'credit', (inv.sign * s.net)::text, 'taxCode', s.code, 'taxRateBps', s.rate, 'partyId', inv.party))) from shares s where s.net <> 0), '[]'::jsonb)
      || coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('role', 'tax_payable', 'credit', (inv.sign * s.tax)::text, 'taxCode', s.code, 'taxRateBps', s.rate, 'partyId', inv.party))) from rates s where s.tax <> 0), '[]'::jsonb) end
  ) || case when inv.purchase then jsonb_build_object('journal', 'purchase') else '{}'::jsonb end
  from inv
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.accounting_tax_report (
  tenant uuid,
  since  date,
  until  date
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  with booked as (
    select y."tax_code_id" as tax_code, y."credit" - y."debit" as net,
      coalesce(y."account_id" = (case when w."type" = 'purchase' then w."purchase_account_id" else coalesce(w."sales_account_id", w."purchase_account_id") end),
        exists (select 1 from "better_supabase"."accounting_account_roles" q where q."tenant_id" = z."tenant_id" and q."account_id" = y."account_id" and q."role" in ('tax_payable', 'tax_receivable'))) as is_tax
    from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    join "better_supabase"."tax_codes" w on w."id" = y."tax_code_id"
    where z."tenant_id" = accounting_tax_report.tenant and z."status" in ('posted', 'reversed')
      and z."entry_date" >= accounting_tax_report.since and z."entry_date" <= accounting_tax_report.until
  ),
  codes as (
    select w."id" as id, w."code" as code, w."name" as name,
      (case when w."type" = 'purchase' then 'purchase' else 'sales' end) as kind,
      coalesce("better_supabase"."tax_rate_on"(w."id", accounting_tax_report.until), 0) as rate_bps, w."return_boxes" as boxes,
      (case when w."type" = 'purchase' then -1 else 1 end) * coalesce(sum(b.net) filter (where not b.is_tax), 0) as base,
      (case when w."type" = 'purchase' then -1 else 1 end) * coalesce(sum(b.net) filter (where b.is_tax), 0) as tax
    from booked b join "better_supabase"."tax_codes" w on w."id" = b.tax_code
    group by w."id"
  )
  select jsonb_build_object(
    'organizationId', accounting_tax_report.tenant,
    'since', accounting_tax_report.since,
    'until', accounting_tax_report.until,
    'currency', (select st."functional_currency" from "better_supabase"."accounting_settings" st where st."tenant_id" = accounting_tax_report.tenant),
    'codes', coalesce((select jsonb_agg(jsonb_build_object('taxCodeId', c.id, 'code', c.code, 'name', c.name, 'kind', c.kind,
      'rateBps', c.rate_bps, 'reportBoxes', to_jsonb(c.boxes), 'base', c.base::text, 'tax', c.tax::text) order by c.code) from codes c), '[]'::jsonb),
    'boxes', coalesce((select jsonb_agg(jsonb_build_object('box', x.box, 'base', x.base::text, 'tax', x.tax::text) order by x.box)
      from (select q.box, sum(c.base) as base, sum(c.tax) as tax from codes c cross join unnest(c.boxes) q(box) group by q.box) x), '[]'::jsonb),
    'salesTax', coalesce((select sum(c.tax) from codes c where c.kind = 'sales'), 0)::text,
    'purchaseTax', coalesce((select sum(c.tax) from codes c where c.kind = 'purchase'), 0)::text,
    'netTax', coalesce((select sum(case when c.kind = 'sales' then c.tax else -c.tax end) from codes c), 0)::text
  )
$function$;
