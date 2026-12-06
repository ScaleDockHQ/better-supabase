SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.accounting_invoice_payment_lines (
  source_id text
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select jsonb_build_object(
    'organizationId', inv."tenant_id",
    'entryDate', (y."effective_at" at time zone 'UTC')::date,
    'currency', inv."currency",
    'reference', coalesce(y."metadata" ->> 'reference', inv."identifier"),
    'memo', 'Payment of ' || coalesce(inv."identifier", inv."title"), 'memoKey', 'accounting.invoice_payment', 'memoParams', jsonb_build_object('invoice', coalesce(inv."identifier", inv."title")),
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'bank', case when inv."direction" = 'purchase' then 'credit' else 'debit' end, p.amount::text),
      jsonb_strip_nulls(jsonb_build_object('role', case when inv."direction" = 'purchase' then 'payable' else 'receivable' end, case when inv."direction" = 'purchase' then 'debit' else 'credit' end, p.amount::text, 'partyId', inv."company_id"::text)))
  )
  from "better_supabase"."ledger_transactions" y
  join "better_supabase"."invoices" inv on inv."id" = (y."metadata" ->> 'invoiceId')::uuid
  cross join lateral (
    select sum(e."amount") as amount from "better_supabase"."ledger_entries" e
    join "better_supabase"."ledger_accounts" a on a."id" = e."account_id"
    where e."transaction_id" = y."id" and a."code" = case when inv."direction" = 'purchase' then 'invoices:paid:' || inv."currency" else 'invoices:cash:' || inv."currency" end
  ) p
  where y."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."ledger_transactions")."id") and y."reference_type" = 'invoices' and p.amount <> 0
$function$;

CREATE OR REPLACE FUNCTION better_supabase.accounting_invoice_payment_reversal_lines (
  source_id text
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select (o.doc - 'lines') || jsonb_build_object(
    'entryDate', (y."effective_at" at time zone 'UTC')::date,
    'memo', 'Reversal of payment of ' || coalesce(inv."identifier", inv."title"), 'memoKey', 'accounting.invoice_payment_reversal', 'memoParams', jsonb_build_object('invoice', coalesce(inv."identifier", inv."title")),
    'reverses', jsonb_build_object('sourceType', s.source_type, 'sourceId', y."reverses"::text),
    'lines', (select jsonb_agg((l.value - 'debit' - 'credit') || jsonb_strip_nulls(jsonb_build_object('debit', l.value -> 'credit', 'credit', l.value -> 'debit'))
      order by l.ordinality) from jsonb_array_elements(o.doc -> 'lines') with ordinality l))
  from "better_supabase"."ledger_transactions" y
  join "better_supabase"."invoices" inv on inv."id" = (y."metadata" ->> 'invoiceId')::uuid
  cross join lateral (select case when y."metadata" ->> 'method' = 'credit' then 'invoice_credit_application' else 'invoice_payment' end as source_type) s
  cross join lateral (select case s.source_type when 'invoice_credit_application' then "better_supabase"."accounting_invoice_credit_application_lines"(y."reverses"::text)
      else "better_supabase"."accounting_invoice_payment_lines"(y."reverses"::text) end as doc) o
  where y."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."ledger_transactions")."id") and y."reference_type" = 'invoices'
    and y."reverses" is not null and o.doc is not null
$function$;
