SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.document_totals_by_billing_party (
  document uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(g.row order by g.party, g.party_id, g.account_id), '[]'::jsonb)
  from (
    select l."billing_party" as party, l."billing_party_id" as party_id, l."billing_account_id"::text as account_id,
      jsonb_build_object(
        'billingParty', l."billing_party", 'billingPartyId', l."billing_party_id", 'billingAccountId', l."billing_account_id"::text,
        'lines', count(*), 'net', sum((round(l."quantity" * l."unit_amount") - (round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))))::text, 'cost', sum(round(l."quantity" * l."unit_cost"))::text
      ) as row
    from "better_supabase"."invoice_lines" l
    where l."parent_id" = document and true
    group by 1, 2, 3
  ) g
$function$;

CREATE OR REPLACE FUNCTION better_supabase.document_variables_invoice (
  tenant      uuid,
  document_id uuid,
  credit_note boolean
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."invoices"%rowtype;
  v_lines jsonb;
begin
  select * into v_row from "better_supabase"."invoices" x
    where x."id" = document_variables_invoice.document_id and x."tenant_id" = document_variables_invoice.tenant;
  if not found or v_row."kind" = 'credit_note' is distinct from document_variables_invoice.credit_note then
    raise exception 'document not found' using errcode = 'P0002', hint = 'DOCUMENT_NOT_FOUND';
  end if;
  v_lines := (select coalesce(jsonb_agg(jsonb_build_object(
      'position', l.n,
      'description', l."description",
      'sku', null::text,
      'reference', null::text,
      'date', null::text,
      'dueOn', null::text,
      'quantity', trim_scale((l."quantity")::numeric)::text,
      'unitAmount', (l."unit_amount")::bigint::text,
      'discountBps', l."discount_bps",
      'discountAmount', (l."discount_amount")::bigint::text,
      'taxRateBps', l."tax_rate_bps",
      'taxCode', l."tax_code",
      'amount', (round(l."quantity" * l."unit_amount") - (round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0))))::bigint::text
    ) order by l.n), '[]'::jsonb)
      from (
        select x.*, row_number() over (order by x."position", x."id") as n
        from "better_supabase"."invoice_lines" x
        where x."parent_id" = v_row."id"
      ) l
      where true);
  return jsonb_build_object(
    'document', jsonb_build_object('id', v_row."id"::text, 'type', case when document_variables_invoice.credit_note then 'credit_note' else 'invoice' end, 'number', coalesce(v_row."identifier", v_row."number"::text), 'title', v_row."title", 'status', v_row."status"::text, 'date', to_char(v_row."issued_on", 'YYYY-MM-DD'), 'currency', trim(v_row."currency"), 'language', null::text, 'note', v_row."note", 'reference', null::text, 'dueOn', to_char(v_row."due_on", 'YYYY-MM-DD'), 'originalNumber', case when document_variables_invoice.credit_note then (select coalesce(o."identifier", o."number"::text) from "better_supabase"."invoices" o where o."id" = v_row."original_id") end),
    'entity', "better_supabase"."document_entity"(document_variables_invoice.tenant, v_row.legal_entity_id),
    'buyer', "better_supabase"."document_party"(document_variables_invoice.tenant, v_row."company_id"::text, v_row."contact_id"::text, v_row."buyer"),
    'lines', v_lines,
    'tax_lines', (select case when count(*) = 0 then "better_supabase"."document_tax_summary"(v_lines) else jsonb_agg(jsonb_build_object(
      'taxRateBps', x."tax_rate_bps",
      'taxCode', x."tax_code",
      'net', (x."net")::bigint::text,
      'tax', (x."tax")::bigint::text,
      'gross', (x."gross")::bigint::text
    ) order by x."tax_rate_bps", x."tax_code") end
    from "better_supabase"."invoice_tax_lines" x
    where x."invoice_id" = v_row."id"),
    'totals', jsonb_build_object('listTotal', (v_row."list_total")::bigint::text, 'discountTotal', (v_row."discount_total")::bigint::text, 'subtotal', (v_row."subtotal")::bigint::text, 'taxTotal', (v_row."tax_total")::bigint::text, 'total', (v_row."total")::bigint::text, 'paidTotal', (v_row."paid_total")::bigint::text, 'creditedTotal', (v_row."credited_total")::bigint::text, 'shippingTotal', null::text, 'fee', null::text, 'balance', case when document_variables_invoice.credit_note then null else (v_row."total" - v_row."paid_total" - v_row."credited_total")::bigint::text end),
    'payment_terms', jsonb_build_object('code', (select "code"::text from "better_supabase"."payment_terms" x where x."id" = v_row."payment_terms_id"), 'name', (select "name"::text from "better_supabase"."payment_terms" x where x."id" = v_row."payment_terms_id"), 'days', v_row."terms_days", 'dueOn', to_char(v_row."due_on", 'YYYY-MM-DD'), 'discountBps', (select "discount_bps" from "better_supabase"."payment_terms" x where x."id" = v_row."payment_terms_id"), 'discountDays', (select "discount_days" from "better_supabase"."payment_terms" x where x."id" = v_row."payment_terms_id"), 'discountDueOn', to_char(v_row."discount_due_on", 'YYYY-MM-DD'), 'discountAmount', (v_row."discount_amount_early")::bigint::text)
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.document_variables_quote (
  tenant      uuid,
  document_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."quotes"%rowtype;
  v_lines jsonb;
begin
  select * into v_row from "better_supabase"."quotes" x
    where x."id" = document_variables_quote.document_id and x."tenant_id" = document_variables_quote.tenant;
  if not found then
    raise exception 'document not found' using errcode = 'P0002', hint = 'DOCUMENT_NOT_FOUND';
  end if;
  v_lines := (select coalesce(jsonb_agg(jsonb_build_object(
      'position', l.n,
      'description', l."description",
      'sku', null::text,
      'reference', null::text,
      'date', null::text,
      'dueOn', null::text,
      'quantity', trim_scale((l."quantity")::numeric)::text,
      'unitAmount', (l."unit_amount")::bigint::text,
      'discountBps', l."discount_bps",
      'discountAmount', (l."discount_amount")::bigint::text,
      'taxRateBps', l."tax_rate_bps",
      'taxCode', l."tax_code",
      'amount', (round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - (round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0))))::bigint::text
    ) order by l.n), '[]'::jsonb)
      from (
        select x.*, row_number() over (order by x."position", x."id") as n
        from "better_supabase"."quote_lines" x
        where x."parent_id" = v_row."id"
      ) l
      where (not l."optional" or l."selected"));
  return jsonb_build_object(
    'document', jsonb_build_object('id', v_row."id"::text, 'type', 'quote', 'number', coalesce(v_row."identifier", v_row."number"::text), 'title', v_row."title", 'status', v_row."status"::text, 'date', to_char(coalesce(v_row."sent_at", v_row."created_at") at time zone 'UTC', 'YYYY-MM-DD'), 'currency', trim(v_row."currency"), 'language', null::text, 'note', v_row."note", 'reference', null::text, 'validUntil', to_char(v_row."valid_until", 'YYYY-MM-DD'), 'revision', v_row."revision"),
    'entity', "better_supabase"."document_entity"(document_variables_quote.tenant, v_row.legal_entity_id),
    'buyer', "better_supabase"."document_party"(document_variables_quote.tenant, v_row."company_id"::text, v_row."contact_id"::text, v_row."buyer"),
    'lines', v_lines,
    'tax_lines', (select case when count(*) = 0 then "better_supabase"."document_tax_summary"(v_lines) else jsonb_agg(jsonb_build_object(
      'taxRateBps', x."tax_rate_bps",
      'taxCode', x."tax_code",
      'net', (x."net")::bigint::text,
      'tax', (x."tax")::bigint::text,
      'gross', (x."gross")::bigint::text
    ) order by x."tax_rate_bps", x."tax_code") end
    from "better_supabase"."quote_tax_lines" x
    where x."parent_id" = v_row."id"),
    'totals', jsonb_build_object('listTotal', (v_row."list_total")::bigint::text, 'discountTotal', (v_row."discount_total")::bigint::text, 'subtotal', (v_row."subtotal")::bigint::text, 'taxTotal', (v_row."tax_total")::bigint::text, 'total', (v_row."total")::bigint::text, 'paidTotal', null::text, 'creditedTotal', null::text, 'shippingTotal', null::text, 'fee', null::text, 'balance', null::text),
    'payment_terms', jsonb_build_object('code', null::text, 'name', v_row."terms", 'days', null::text, 'dueOn', null::text, 'discountBps', null::text, 'discountDays', null::text, 'discountDueOn', null::text, 'discountAmount', null::text)
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_from_quote (
  quote               uuid,
  deposit_bps         integer,
  deposit_amount      bigint  DEFAULT NULL::bigint,
  deposit_description text    DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_quote "better_supabase"."quotes";
  v_row "better_supabase"."invoices";
  v_lines jsonb;
  v_taken jsonb;
  v_header jsonb := '{}'::jsonb;
begin
  select * into v_quote from "better_supabase"."quotes" x where x."id" = invoice_from_quote.quote;
  if v_quote."id" is null or not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'invoices.write'), false)) then
    raise exception 'no such quote you can invoice' using errcode = 'P0002', hint = 'INVOICE_ORIGIN_NOT_FOUND';
  end if;
  if v_quote."status" <> 'accepted' then
    raise exception 'only an accepted quote is invoiced' using errcode = '55000', hint = 'INVOICE_QUOTE_NOT_ACCEPTED';
  end if;
  if (v_quote."variant_of" is not null or exists (select 1 from "better_supabase"."quotes" s where s."variant_of" = v_quote."id"))
    and not v_quote."is_selected" then
    raise exception 'this quote is one of several variants; select a variant first' using errcode = '55000', hint = 'QUOTE_VARIANT_NOT_SELECTED';
  end if;
  if invoice_from_quote.deposit_bps is not null and (invoice_from_quote.deposit_bps <= 0 or invoice_from_quote.deposit_bps >= 10000) then
    raise exception 'a deposit is between 0 and 100 percent' using errcode = '22023', hint = 'INVOICE_DEPOSIT_INVALID';
  end if;
  if invoice_from_quote.deposit_bps is not null and invoice_from_quote.deposit_amount is not null then
    raise exception 'a deposit is a share (deposit_bps) or an amount (deposit_amount), not both' using errcode = '22023', hint = 'INVOICE_DEPOSIT_INVALID';
  end if;
  if invoice_from_quote.deposit_amount is not null and (invoice_from_quote.deposit_amount <= 0 or invoice_from_quote.deposit_amount > v_quote."total") then
    raise exception 'a deposit amount is positive and at most the quote''s total' using errcode = '22023', hint = 'INVOICE_DEPOSIT_INVALID';
  end if;
  if invoice_from_quote.deposit_bps is null and invoice_from_quote.deposit_amount is null then
    select * into v_row from "better_supabase"."invoices" x
    where x."origin_type" = 'quote' and x."origin_id"::text = v_quote."id"::text
      and x."deposit_bps" is null and x."deposit_amount" is null and x."status" <> 'void' and x."kind" = 'invoice' and x."archived_at" is null and not (x."total" > 0 and x."credited_total" >= x."total")
    limit 1;
    if v_row."id" is not null then
      return to_jsonb(v_row) || jsonb_build_object('number', v_row."number"::text, 'paid_total', v_row."paid_total"::text, 'credited_total', v_row."credited_total"::text, 'list_total', v_row."list_total"::text, 'discount_total', v_row."discount_total"::text, 'subtotal', v_row."subtotal"::text, 'tax_total', v_row."tax_total"::text, 'total', v_row."total"::text, 'deposit_amount', v_row."deposit_amount"::text, 'discount_amount', v_row."discount_amount"::text, 'discount_amount_early', v_row."discount_amount_early"::text) || jsonb_build_object(
      'balance', (v_row."total" + coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0) - v_row."credited_total" - v_row."paid_total")::text,
      'charged_total', coalesce((select sum(y."amount") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), 0)::text,
      'charges', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', y."amount"::text, 'description', y."description", 'createdAt', y."created_at") order by y."created_at") from "better_supabase"."invoice_charges" y where y."invoice_id" = v_row."id"), '[]'::jsonb),
      'overdue', v_row."status" in ('issued', 'partially_paid') and v_row."due_on" < current_date,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', il."description", 'quantity', il."quantity", 'unitAmount', il."unit_amount"::text, 'discountBps', il."discount_bps", 'taxRateBps', il."tax_rate_bps", 'taxCode', il."tax_code", 'taxCodeId', il."tax_code_id", 'unitCost', il."unit_cost"::text, 'dimensions', il."dimensions", 'unit', il."unit") order by il."position") from "better_supabase"."invoice_lines" il where il."parent_id" = v_row."id"), '[]'::jsonb),
      'payments', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'amount', (-e."amount")::text, 'paidAt', y."effective_at", 'method', y."metadata" ->> 'method', 'reference', y."metadata" ->> 'reference', 'note', y."metadata" ->> 'note', 'recordedBy', y."actor_id") order by y."effective_at", y."created_at")
        from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
        where e."account_id" = (select a."id" from "better_supabase"."ledger_accounts" a where a."tenant_id" = v_row."tenant_id" and a."code" = 'invoice:' || v_row."id"::text)), '[]'::jsonb));
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('description', x."description", 'quantity', x."quantity" * coalesce(x."periods", 1), 'unitAmount', x."unit_amount"::text,
        'discountBps', x."discount_bps", 'taxRateBps', x."tax_rate_bps", 'taxCode', x."tax_code",
        'discountAmount', x."discount_amount", 'taxCodeId', x."tax_code_id", 'unitCost', x."unit_cost", 'costSource', x."cost_source", 'locationId', x."location_id", 'binId', x."bin_id", 'billingParty', x."billing_party", 'billingPartyId', x."billing_party_id", 'billingAccountId', x."billing_account_id",
        'product', case when x."product_type" is null then null else jsonb_build_object('type', x."product_type", 'id', x."product_id") end
      ) || case when x."unit" is null then '{}'::jsonb else jsonb_build_object('unit', x."unit"::text) end order by x."position"), '[]'::jsonb) into v_lines
    from "better_supabase"."quote_lines" x where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and not exists (select 1 from "better_supabase"."quote_line_terms" ct where ct."line_id" = x."id" and not ct."continues");
    select jsonb_agg(jsonb_build_object('sourceLineId', x."id", 'quantity', x."quantity") order by x."position") into v_taken
    from "better_supabase"."quote_lines" x where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and not exists (select 1 from "better_supabase"."quote_line_terms" ct where ct."line_id" = x."id" and not ct."continues") and x."quantity" > 0;
    if not exists (select 1 from "better_supabase"."invoices" d where d."origin_type" = 'quote' and d."origin_id"::text = v_quote."id"::text and (d."deposit_bps" is not null or d."deposit_amount" is not null) and d."status" not in ('draft', 'void') and d."archived_at" is null and not (d."total" > 0 and d."credited_total" >= d."total")) then
      v_header := jsonb_build_object('discountBps', v_quote."discount_bps", 'discountAmount', v_quote."discount_amount"::text);
    else
      select v_lines || coalesce(jsonb_agg(jsonb_build_object('description', 'Discount', 'quantity', 1, 'unitAmount', (-x."discount")::text,
          'taxRateBps', x."tax_rate_bps", 'taxCode', x."tax_code") order by x."tax_rate_bps"), '[]'::jsonb)
        into v_lines
      from "better_supabase"."quote_tax_lines" x where x."parent_id" = v_quote."id" and x."discount" <> 0;
    end if;
    with deposits as (
      select d."id" as id, d."identifier" as identifier, to_char(d."issued_on", 'YYYY-MM-DD') as issued
      from "better_supabase"."invoices" d where d."origin_type" = 'quote' and d."origin_id"::text = v_quote."id"::text and (d."deposit_bps" is not null or d."deposit_amount" is not null) and d."status" not in ('draft', 'void') and d."archived_at" is null and not (d."total" > 0 and d."credited_total" >= d."total")
    ), amounts as (
      select e.id as deposit, y.rate, sum(y.net)::bigint as net, sum(y.tax)::bigint as tax
      from deposits e
      cross join lateral (
        select tl."tax_rate_bps" as rate, 1 * sum(tl."net") as net, 1 * sum(tl."tax") as tax
        from "better_supabase"."invoice_tax_lines" tl where tl."invoice_id" = e.id
        group by 1
        union all
        select w.rate, w.net, w.tax from (select (g ->> 'rate')::integer as rate, 1 * sum((g ->> 'net')::bigint) as net, 1 * sum((g ->> 'tax')::bigint) as tax
        from jsonb_array_elements("better_supabase"."invoice_totals_by_rate"(e.id) -> 'groups') g
        group by 1) w where not exists (select 1 from "better_supabase"."invoice_tax_lines" tl where tl."invoice_id" = e.id)
        union all
        select k.rate, k.net, k.tax
        from "better_supabase"."invoices" c
        cross join lateral (select tl."tax_rate_bps" as rate, -1 * sum(tl."net") as net, -1 * sum(tl."tax") as tax
        from "better_supabase"."invoice_tax_lines" tl where tl."invoice_id" = c."id"
        group by 1
        union all
        select w.rate, w.net, w.tax from (select (g ->> 'rate')::integer as rate, -1 * sum((g ->> 'net')::bigint) as net, -1 * sum((g ->> 'tax')::bigint) as tax
        from jsonb_array_elements("better_supabase"."invoice_totals_by_rate"(c."id") -> 'groups') g
        group by 1) w where not exists (select 1 from "better_supabase"."invoice_tax_lines" tl where tl."invoice_id" = c."id")) k
        where c."original_id" = e.id and c."kind" = 'credit_note' and c."status" not in ('draft', 'void')
      ) y
      group by 1, 2
    )
    select v_lines || coalesce(jsonb_agg(jsonb_build_object('description', replace(replace(coalesce(nullif(trim(invoice_from_quote.deposit_description), ''), 'Deposit {identifier}'), '{identifier}', coalesce(e.identifier, '')), '{date}', coalesce(e.issued, '')), 'quantity', 1,
        'unitAmount', (-(case when v_quote."prices_include_tax" then a.net + a.tax else a.net end))::text, 'taxRateBps', a.rate) order by e.identifier, a.rate), '[]'::jsonb)
      into v_lines
    from amounts a join deposits e on e.id = a.deposit
    where a.net <> 0 or a.tax <> 0;
  elsif invoice_from_quote.deposit_amount is not null then
    v_lines := jsonb_build_array(jsonb_build_object(
      'description', 'Deposit of ' || v_quote."identifier",
      'quantity', 1,
      'unitAmount', (case when v_quote."prices_include_tax" or v_quote."total" = 0 then invoice_from_quote.deposit_amount
        else round(invoice_from_quote.deposit_amount::numeric * v_quote."subtotal" / v_quote."total")::bigint end)::text,
      'taxRateBps', case when v_quote."subtotal" = 0 then 0 else round(v_quote."tax_total" * 10000.0 / v_quote."subtotal")::integer end));
  else
    v_lines := jsonb_build_array(jsonb_build_object(
      'description', 'Deposit ' || (invoice_from_quote.deposit_bps / 100.0)::text || '% of ' || v_quote."identifier",
      'quantity', 1,
      'unitAmount', round(case when v_quote."prices_include_tax" then v_quote."total" else v_quote."subtotal" end::numeric * invoice_from_quote.deposit_bps / 10000)::bigint::text,
      'taxRateBps', case when v_quote."subtotal" = 0 then 0 else round(v_quote."tax_total" * 10000.0 / v_quote."subtotal")::integer end));
  end if;
  v_row := null;
  return "better_supabase"."create_invoice"(v_quote."tenant_id", jsonb_build_object(
    'title', v_quote."title", 'currency', v_quote."currency", 'depositBps', invoice_from_quote.deposit_bps, 'depositAmount', invoice_from_quote.deposit_amount::text, 'pricesIncludeTax', v_quote."prices_include_tax",
    'company', case when v_quote."company_id" is null then null else jsonb_build_object('type', v_quote."company_type", 'id', v_quote."company_id") end,
    'contact', case when v_quote."contact_id" is null then null else jsonb_build_object('type', v_quote."contact_type", 'id', v_quote."contact_id") end,
    'origin', jsonb_build_object('type', 'quote', 'id', v_quote."id"::text) || case when v_taken is null then '{}'::jsonb else jsonb_build_object('lines', v_taken) end) || v_header, v_lines);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_match_result (
  invoice uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."invoices";
  v_result jsonb;
begin
  select * into v_row from "better_supabase"."invoices" x where x."id" = invoice_match_result.invoice;
  if v_row."purchase_order_id" is null then
    return jsonb_build_object('invoiceId', v_row."id", 'currency', v_row."currency", 'purchaseOrderId', null, 'status', 'not_applicable', 'lines', '[]'::jsonb);
  end if;
  with billed as (
    select il."parent_id" as bill, (il."product_id")::text as variant, sum(il."quantity") as quantity,
      sum(case when b."prices_include_tax" then round((round(il."quantity" * il."unit_amount") - (round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0) + sign(round(il."quantity" * il."unit_amount") - round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0)) * least(abs(round(il."quantity" * il."unit_amount") - round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0)), coalesce(il."discount_amount", 0)))) * 10000.0 / (10000 + il."tax_rate_bps")) else round(il."quantity" * il."unit_amount") - (round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0) + sign(round(il."quantity" * il."unit_amount") - round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0)) * least(abs(round(il."quantity" * il."unit_amount") - round(round(il."quantity" * il."unit_amount") * il."discount_bps" / 10000.0)), coalesce(il."discount_amount", 0))) end) as net
    from "better_supabase"."invoice_lines" il join "better_supabase"."invoices" b on b."id" = il."parent_id"
    where b."purchase_order_id" = v_row."purchase_order_id" and b."direction" = 'purchase'
      and b."kind" = 'invoice' and (b."id" = v_row."id" or b."status" in ('issued', 'partially_paid', 'paid'))
      and il."product_id" is not null
    group by 1, 2
  ),
  ordered as (
    select y."variant_id"::text as variant, sum(y."quantity_ordered") as ordered, sum(y."quantity_received") as received,
      sum(y."quantity_ordered" * y."unit_cost") / nullif(sum(y."quantity_ordered"), 0) as unit_cost
    from "better_supabase"."purchase_order_lines" y where y."purchase_order_id" = v_row."purchase_order_id"
    group by 1
  ),
  checked as (
    select x.variant, x.quantity, x.net, coalesce(o.ordered, 0) as ordered, coalesce(o.received, 0) as received,
      round(x.quantity * coalesce(o.unit_cost, 0)) as expected,
      (select coalesce(sum(e.quantity), 0) from billed e where e.variant = x.variant) as billed_total
    from billed x left join ordered o on o.variant = x.variant
    where x.bill = v_row."id"
  ),
  rated as (
    select c.*, case
      when c.received <= 0 then 'not_received'
      when c.billed_total > c.received then 'quantity_variance'
      when abs(c.net - c.expected) > greatest(round(c.expected * 100 / 10000.0), 500) then 'price_variance'
      else 'matched' end as status
    from checked c
  )
  select jsonb_build_object('invoiceId', v_row."id", 'currency', v_row."currency", 'purchaseOrderId', v_row."purchase_order_id",
    'status', coalesce((select r.status from rated r order by array_position(array['not_received', 'quantity_variance', 'price_variance', 'matched'], r.status) limit 1), 'matched'),
    'lines', coalesce((select jsonb_agg(jsonb_build_object('variantId', r.variant, 'quantity', r.quantity::text, 'billedQuantity', r.billed_total::text,
      'orderedQuantity', r.ordered::text, 'receivedQuantity', r.received::text, 'amount', r.net::bigint::text, 'expectedAmount', r.expected::bigint::text, 'status', r.status) order by r.variant) from rated r), '[]'::jsonb))
  into v_result;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_totals_by_rate (
  parent uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
  v_inclusive boolean;
  v_record_bps integer;
  v_record_amount bigint;
  v_restriction integer;
  v_list bigint;
  v_line_discount bigint;
  v_net bigint;
  v_record_discount bigint;
  v_groups jsonb;
  v_discount bigint;
  v_subtotal bigint;
  v_tax bigint;
  v_total bigint;
  v_document record;
begin
  select x."tenant_id", x."prices_include_tax", x."discount_bps", x."discount_amount", coalesce((select z."credit_restriction_bps" from "better_supabase"."payment_terms" z where z."id" = x."payment_terms_id"), 0)
    into v_tenant, v_inclusive, v_record_bps, v_record_amount, v_restriction
  from "better_supabase"."invoices" x where x."id" = invoice_totals_by_rate.parent;
  select coalesce(sum(round(l."quantity" * l."unit_amount")), 0), coalesce(sum((round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))), 0)
    into v_list, v_line_discount
  from "better_supabase"."invoice_lines" l where l."parent_id" = invoice_totals_by_rate.parent and true;
  v_net := v_list - v_line_discount;
  v_record_discount := case
    when v_net > 0 then least(v_net, round(v_net * coalesce(v_record_bps, 0) / 10000.0)::bigint + coalesce(v_record_amount, 0))
    else 0
  end;
  for v_document in select x."kind" as kind, coalesce(x."discount_bps", 0) as bps, coalesce(x."amount", 0) as amount
    from "better_supabase"."document_discounts" x
    where x."subject_id" = invoice_totals_by_rate.parent and x."subject_type" = 'invoice'
    order by x."sequence", x."created_at", x."id" loop
    exit when v_record_discount >= v_net;
    v_record_discount := v_record_discount + least(v_net - v_record_discount, case v_document.kind
      when 'percentage' then round((v_net - v_record_discount) * v_document.bps / 10000.0)::bigint
      else v_document.amount
    end);
  end loop;
  with grouped as (
    select l."tax_rate_bps" as rate, l."tax_code" as code, sum(round(l."quantity" * l."unit_amount") - (round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))) as amount,
      0 as fixed
    from "better_supabase"."invoice_lines" l where l."parent_id" = invoice_totals_by_rate.parent and true
    group by 1, 2
  ), shared as (
    select g.rate, g.code, g.amount, g.fixed, g.amount as base,
      case when v_net > 0
        then round(v_record_discount * sum(g.amount) over w / v_net) - round(v_record_discount * (sum(g.amount) over w - g.amount) / v_net)
        else 0
      end as share
    from grouped g
    window w as (order by g.rate, g.code nulls first rows between unbounded preceding and current row)
  ), taxed as (
    select s.rate, s.code, s.share, s.amount - s.share as amount,
      s.fixed + round((s.base - s.share) * (10000 - v_restriction) * s.rate / (10000.0 * (case when v_inclusive then 10000.0 + s.rate else 10000.0 end))) as tax
    from shared s
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'rate', x.rate,
      'code', x.code,
      'net', case when v_inclusive then x.amount - x.tax else x.amount end,
      'tax', x.tax,
      'discount', x.share,
      'gross', case when v_inclusive then x.amount else x.amount + x.tax end
    ) order by x.rate, x.code nulls first), '[]'::jsonb)
    into v_groups
  from taxed x;
  select coalesce(sum(r.net), 0), coalesce(sum(r.tax), 0), coalesce(sum(r.gross), 0)
    into v_subtotal, v_tax, v_total
  from jsonb_to_recordset(v_groups) r(net bigint, tax bigint, gross bigint);
  v_discount := v_line_discount + v_record_discount;
  return jsonb_build_object('tenant', v_tenant, 'list', v_list, 'discount', v_discount, 'subtotal', v_subtotal, 'tax', v_tax, 'total', v_total, 'groups', v_groups);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.order_from_quote (
  quote uuid,
  attrs jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_quote record;
  v_lines jsonb;
  v_taken jsonb;
  v_attrs jsonb := coalesce(order_from_quote.attrs, '{}'::jsonb);
begin
  select * into v_quote from "better_supabase"."quotes" x where x."id" = order_from_quote.quote;
  if v_quote."id" is null or not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'orders.manage'), false)) then
    raise exception 'no such quote you can order' using errcode = 'P0002', hint = 'ORDERS_QUOTE_NOT_FOUND';
  end if;
  if v_quote."status" <> 'accepted' then
    raise exception 'only an accepted quote becomes an order' using errcode = '55000', hint = 'ORDERS_QUOTE_NOT_ACCEPTED';
  end if;
  if (v_attrs ? 'orderDiscount' and coalesce(v_attrs ->> 'orderDiscount', '') !~ '^[0-9]{1,18}$') or (v_attrs ? 'deposit' and coalesce(v_attrs ->> 'deposit', '') !~ '^[0-9]{1,18}$') then
    raise exception 'amounts are minor units of zero or more' using errcode = '22023', hint = 'ORDERS_AMOUNT_INVALID';
  end if;
  if nullif(v_attrs ->> 'externalId', '') is not null and nullif(v_attrs ->> 'source', '') is null then
    raise exception 'attrs.externalId needs attrs.source, the system the id comes from' using errcode = '22023', hint = 'ORDERS_SOURCE_REQUIRED';
  end if;
  if v_attrs -> 'party' is not null and (nullif(v_attrs #>> '{party,type}', '') is null or nullif(v_attrs #>> '{party,id}', '') is null) then
    raise exception 'attrs.party is { type, id }' using errcode = '22023', hint = 'ORDERS_PARTY_INVALID';
  end if;
  if v_attrs ? 'orderDiscount' then
    raise exception 'an order from a quote takes the quote''s discounts, not attrs.orderDiscount' using errcode = '22023', hint = 'ORDERS_FIELD_UNSUPPORTED';
  end if;
  if (v_quote."variant_of" is not null or exists (select 1 from "better_supabase"."quotes" s where s."variant_of" = v_quote."id"))
    and not v_quote."is_selected" then
    raise exception 'this quote is one of several variants; select a variant first' using errcode = '55000', hint = 'QUOTE_VARIANT_NOT_SELECTED';
  end if;
  if exists (select 1 from "better_supabase"."quote_lines" x where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and not exists (select 1 from "better_supabase"."quote_line_terms" ct where ct."line_id" = x."id" and not ct."continues")
    and x."quantity" <> round(x."quantity", 0)) then
    raise exception 'an order line has at most 0 decimals (options.quantityScale); the quote has a line with more' using errcode = '22023', hint = 'ORDERS_QUANTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'variantId', cv."id", 'productId', cp."id", 'sku', coalesce(cv."sku", ''), 'title', x."description",
      'quantity', x."quantity", 'unitAmount', x."unit_amount"::text,
      'subtotal', s.subtotal::text, 'discount', s.discount::text,
      'tax', (case when v_quote."prices_include_tax" then (s.subtotal - s.discount) - round((s.subtotal - s.discount) * 10000.0 / (10000 + s.rate))
        else round((s.subtotal - s.discount) * s.rate / 10000.0) end)::bigint::text,
      'total', (s.subtotal - s.discount)::text,
      'requiresShipping', coalesce(cp."kind" = 'physical', false)) || case when x."unit" is null then '{}'::jsonb else jsonb_build_object('unit', x."unit"::text) end order by x."position", x."id"), '[]'::jsonb)
  into v_lines
  from "better_supabase"."quote_lines" x
  cross join lateral (select round(x."quantity" * x."unit_amount")::bigint as subtotal,
    (round(round(x."quantity" * x."unit_amount") * x."discount_bps" / 10000.0) + sign(round(x."quantity" * x."unit_amount") - round(round(x."quantity" * x."unit_amount") * x."discount_bps" / 10000.0)) * least(abs(round(x."quantity" * x."unit_amount") - round(round(x."quantity" * x."unit_amount") * x."discount_bps" / 10000.0)), coalesce(x."discount_amount", 0)))::bigint as discount,
    x."tax_rate_bps" as rate) s
  left join "better_supabase"."product_variants" cv on x."product_type"::text = 'product_variant' and x."product_id" ~* '^[0-9a-f-]{36}$' and cv."id" = x."product_id"::uuid and cv."tenant_id" = v_quote."tenant_id"
  left join "better_supabase"."products" cp on cp."id" = cv."product_id"
  where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and not exists (select 1 from "better_supabase"."quote_line_terms" ct where ct."line_id" = x."id" and not ct."continues") and x."quantity" > 0;

  select jsonb_agg(jsonb_build_object('sourceLineId', y.id, 'quantity', y.quantity, 'position', y.n)) into v_taken
  from (
    select x."id" as id, x."quantity" as quantity, row_number() over (order by x."position", x."id") as n
    from "better_supabase"."quote_lines" x
    where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and not exists (select 1 from "better_supabase"."quote_line_terms" ct where ct."line_id" = x."id" and not ct."continues") and x."quantity" > 0
  ) y;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'the quote has no lines to order' using errcode = '55000', hint = 'ORDERS_LINES_INVALID';
  end if;
  return "better_supabase"."order_from_document"(v_quote."tenant_id", v_attrs || jsonb_build_object(
    'currency', v_quote."currency", 'taxInclusive', v_quote."prices_include_tax",
    'subtotal', v_quote."list_total"::text, 'discountTotal', v_quote."discount_total"::text, 'shippingTotal', '0',
    'taxTotal', v_quote."tax_total"::text, 'total', v_quote."total"::text,
    'origin', jsonb_build_object('type', 'quote', 'id', v_quote."id"::text, 'lines', v_taken), 'quoteId', v_quote."id"),
    v_lines, nullif(v_attrs ->> 'locationId', '')::uuid);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.quote_totals_by_billing_party (
  quote uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(g.row order by g.party, g.party_id, g.account_id), '[]'::jsonb)
  from (
    select l."billing_party" as party, l."billing_party_id" as party_id, l."billing_account_id"::text as account_id,
      jsonb_build_object(
        'billingParty', l."billing_party", 'billingPartyId', l."billing_party_id", 'billingAccountId', l."billing_account_id"::text,
        'lines', count(*), 'net', sum((round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - (round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))))::text, 'cost', sum(round(l."quantity" * l."unit_cost"))::text
      ) as row
    from "better_supabase"."quote_lines" l
    where l."parent_id" = quote and (not l."optional" or l."selected")
    group by 1, 2, 3
  ) g
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_deal_lines_recount (
  parent uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_list bigint;
  v_discount bigint;
  v_tax bigint;
begin
  select coalesce(sum(g.list), 0), coalesce(sum(g.discount), 0), coalesce(sum(g.tax), 0)
    into v_list, v_discount, v_tax
  from (select sum(round(l."quantity" * l."unit_amount")) as list, sum(round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0)) as discount, round(sum((round(l."quantity" * l."unit_amount") - round(round(l."quantity" * l."unit_amount") * l."discount_bps" / 10000.0))) * l."tax_rate_bps" / 10000.0) as tax
    from "better_supabase"."deal_lines" l where l."parent_id" = set_deal_lines_recount.parent
    group by l."tax_rate_bps", l."tax_code") g;
  update "better_supabase"."deals" x set
    "list_total" = v_list,
    "discount_total" = v_discount,
    "subtotal" = v_list - v_discount,
    "tax_total" = v_tax,
    "total" = v_list - v_discount + v_tax,
    "amount" = case when x."amount_source" = 'line_items' then v_list - v_discount else x."amount" end
  where x."id" = set_deal_lines_recount.parent;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_invoice_lines_recount (
  parent uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
  v_inclusive boolean;
  v_record_bps integer;
  v_record_amount bigint;
  v_restriction integer;
  v_list bigint;
  v_line_discount bigint;
  v_net bigint;
  v_record_discount bigint;
  v_groups jsonb;
  v_discount bigint;
  v_subtotal bigint;
  v_tax bigint;
  v_total bigint;
  v_document record;
  v_values jsonb;
begin
  v_values := "better_supabase"."invoice_totals_by_rate"(set_invoice_lines_recount.parent);
  if v_values is null then
    return;
  end if;
  v_tenant := (v_values ->> 'tenant')::uuid;
  v_list := (v_values ->> 'list')::bigint;
  v_discount := (v_values ->> 'discount')::bigint;
  v_subtotal := (v_values ->> 'subtotal')::bigint;
  v_tax := (v_values ->> 'tax')::bigint;
  v_total := (v_values ->> 'total')::bigint;
  v_groups := v_values -> 'groups';

  update "better_supabase"."invoices" x set
    "list_total" = v_list,
    "discount_total" = v_discount,
    "subtotal" = v_subtotal,
    "tax_total" = v_tax,
    "total" = v_total
  where x."id" = set_invoice_lines_recount.parent;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_quote_lines_recount (
  parent uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
  v_inclusive boolean;
  v_record_bps integer;
  v_record_amount bigint;
  v_restriction integer;
  v_list bigint;
  v_line_discount bigint;
  v_net bigint;
  v_record_discount bigint;
  v_groups jsonb;
  v_discount bigint;
  v_subtotal bigint;
  v_tax bigint;
  v_total bigint;
  v_document record;
begin
  select x."tenant_id", x."prices_include_tax", x."discount_bps", x."discount_amount", 0
    into v_tenant, v_inclusive, v_record_bps, v_record_amount, v_restriction
  from "better_supabase"."quotes" x where x."id" = set_quote_lines_recount.parent;
  select coalesce(sum(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount")), 0), coalesce(sum((round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))), 0)
    into v_list, v_line_discount
  from "better_supabase"."quote_lines" l where l."parent_id" = set_quote_lines_recount.parent and (not l."optional" or l."selected");
  v_net := v_list - v_line_discount;
  v_record_discount := case
    when v_net > 0 then least(v_net, round(v_net * coalesce(v_record_bps, 0) / 10000.0)::bigint + coalesce(v_record_amount, 0))
    else 0
  end;
  for v_document in select x."kind" as kind, coalesce(x."discount_bps", 0) as bps, coalesce(x."amount", 0) as amount
    from "better_supabase"."document_discounts" x
    where x."subject_id" = set_quote_lines_recount.parent and x."subject_type" = 'quote'
    order by x."sequence", x."created_at", x."id" loop
    exit when v_record_discount >= v_net;
    v_record_discount := v_record_discount + least(v_net - v_record_discount, case v_document.kind
      when 'percentage' then round((v_net - v_record_discount) * v_document.bps / 10000.0)::bigint
      else v_document.amount
    end);
  end loop;
  with grouped as (
    select l."tax_rate_bps" as rate, l."tax_code" as code, sum(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - (round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0) + sign(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0)) * least(abs(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") - round(round(l."quantity" * coalesce(l."periods", 1) * l."unit_amount") * l."discount_bps" / 10000.0)), coalesce(l."discount_amount", 0)))) as amount,
      0 as fixed
    from "better_supabase"."quote_lines" l where l."parent_id" = set_quote_lines_recount.parent and (not l."optional" or l."selected")
    group by 1, 2
  ), shared as (
    select g.rate, g.code, g.amount, g.fixed, g.amount as base,
      case when v_net > 0
        then round(v_record_discount * sum(g.amount) over w / v_net) - round(v_record_discount * (sum(g.amount) over w - g.amount) / v_net)
        else 0
      end as share
    from grouped g
    window w as (order by g.rate, g.code nulls first rows between unbounded preceding and current row)
  ), taxed as (
    select s.rate, s.code, s.share, s.amount - s.share as amount,
      s.fixed + round((s.base - s.share) * (10000 - v_restriction) * s.rate / (10000.0 * (case when v_inclusive then 10000.0 + s.rate else 10000.0 end))) as tax
    from shared s
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'rate', x.rate,
      'code', x.code,
      'net', case when v_inclusive then x.amount - x.tax else x.amount end,
      'tax', x.tax,
      'discount', x.share,
      'gross', case when v_inclusive then x.amount else x.amount + x.tax end
    ) order by x.rate, x.code nulls first), '[]'::jsonb)
    into v_groups
  from taxed x;
  select coalesce(sum(r.net), 0), coalesce(sum(r.tax), 0), coalesce(sum(r.gross), 0)
    into v_subtotal, v_tax, v_total
  from jsonb_to_recordset(v_groups) r(net bigint, tax bigint, gross bigint);
  v_discount := v_line_discount + v_record_discount;
  delete from "better_supabase"."quote_tax_lines" x where x."parent_id" = set_quote_lines_recount.parent;
  insert into "better_supabase"."quote_tax_lines" ("tenant_id", "parent_id", "tax_rate_bps", "tax_code", "net", "tax", "gross", "discount")
  select v_tenant, set_quote_lines_recount.parent, r.rate, r.code, r.net, r.tax, r.gross, r.discount
  from jsonb_to_recordset(v_groups) r(rate integer, code text, net bigint, tax bigint, gross bigint, discount bigint);
  update "better_supabase"."quotes" x set
    "list_total" = v_list,
    "discount_total" = v_discount,
    "subtotal" = v_subtotal,
    "tax_total" = v_tax,
    "total" = v_total,
    "deposit_due" = case when x."deposit_amount" is not null then least(greatest(v_total, 0), x."deposit_amount") when x."deposit_bps" is not null then round(v_total * x."deposit_bps" / 10000.0)::bigint else 0 end
  where x."id" = set_quote_lines_recount.parent;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.tax_compute_lines (
  lines                  jsonb,
  on_date                date,
  prices_include_tax     boolean,
  credit_restriction_bps integer,
  discount_bps           integer,
  discount_amount        bigint
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_inclusive boolean := coalesce(tax_compute_lines.prices_include_tax, false);
  v_restriction integer := coalesce(tax_compute_lines.credit_restriction_bps, 0);
  v_on date := coalesce(tax_compute_lines.on_date, current_date);
  v_bps integer := coalesce(tax_compute_lines.discount_bps, 0);
  v_amount bigint := coalesce(tax_compute_lines.discount_amount, 0);
  v_lines jsonb;
  v_groups jsonb;
  v_net bigint;
  v_line_discount bigint;
  v_record_discount bigint;
begin
  if jsonb_typeof(tax_compute_lines.lines) is distinct from 'array' then
    raise exception 'lines must be a list' using errcode = '22023', hint = 'TAX_COMPUTE_INVALID';
  end if;
  if v_restriction < 0 or v_restriction > 10000 then
    raise exception 'a credit restriction is 0 to 10000 basis points' using errcode = '22023', hint = 'TAX_COMPUTE_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(tax_compute_lines.lines) x where jsonb_typeof(x.value) <> 'object') then
    raise exception 'every line must be an object' using errcode = '22023', hint = 'TAX_COMPUTE_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(tax_compute_lines.lines) x
    where x.value ->> 'taxCodeId' is not null
      and not exists (select 1 from "better_supabase"."tax_codes" y where y."id" = better_supabase.try_column_type(x.value ->> 'taxCodeId', (null::"better_supabase"."tax_codes")."id"))
  ) then
    raise exception 'no such tax code' using errcode = 'P0002', hint = 'TAX_CODE_NOT_FOUND';
  end if;
  if exists (
    select 1 from jsonb_array_elements(tax_compute_lines.lines) x
    join "better_supabase"."tax_codes" y on y."id" = better_supabase.try_column_type(x.value ->> 'taxCodeId', (null::"better_supabase"."tax_codes")."id")
    where y."type" = 'margin' and x.value ->> 'unitCost' is null
  ) then
    raise exception 'a margin scheme line needs the unitCost of what it was bought for' using errcode = '22023', hint = 'TAX_MARGIN_COST_REQUIRED';
  end if;
  with src as (
    select x.ordinality as pos,
      coalesce((x.value ->> 'quantity')::numeric, 1) as qty,
      (x.value ->> 'unitAmount')::bigint as unit,
      coalesce((x.value ->> 'discountBps')::integer, 0) as disc_bps,
      coalesce((x.value ->> 'discountAmount')::bigint, 0) as disc_amount,
      coalesce((x.value ->> 'unitCost')::bigint, 0) as unit_cost,
      (x.value ->> 'fixedTax')::bigint as fixed,
      y."id" as code_id,
      y."code" as code,
      coalesce(y."type", 'sales') as type,
      case
        when y."id" is null then coalesce((x.value ->> 'taxRateBps')::integer, 0)
        when y."type" not in ('sales', 'purchase', 'margin') then 0
        else coalesce("better_supabase"."tax_rate_on"(y."id", v_on), (x.value ->> 'taxRateBps')::integer, -1)
      end as rate
    from jsonb_array_elements(tax_compute_lines.lines) with ordinality x
    left join "better_supabase"."tax_codes" y on y."id" = better_supabase.try_column_type(x.value ->> 'taxCodeId', (null::"better_supabase"."tax_codes")."id")
  ), priced as (
    select s.*, round(s.qty * s.unit) as amount from src s
  ), discounted as (
    select p.*, (round(p.amount * p.disc_bps / 10000.0) + sign(p.amount - round(p.amount * p.disc_bps / 10000.0)) * least(abs(p.amount - round(p.amount * p.disc_bps / 10000.0)), coalesce(p.disc_amount, 0))) as disc from priced p
  ), counted as (
    select d.*, d.amount - d.disc as after, round(d.qty * d.unit_cost) as cost from discounted d
  ), taxed as (
    select n.pos, n.rate, n.code_id, n.code, n.type, n.after, n.disc, n.fixed,
      case when n.fixed is not null and n.rate > 0 then n.fixed else 0 end as tax,
      case when n.type = 'margin' then greatest(n.after - n.cost, 0) else n.after end as taxable
    from counted n
  )
  select coalesce(jsonb_agg(jsonb_build_object('pos', t.pos, 'rate', t.rate, 'codeId', t.code_id, 'code', t.code, 'type', t.type,
      'after', t.after::bigint, 'disc', t.disc::bigint, 'tax', t.tax::bigint, 'taxable', t.taxable::bigint, 'fixed', t.fixed is not null) order by t.pos), '[]'::jsonb)
    into v_lines
  from taxed t;
  if exists (select 1 from jsonb_to_recordset(v_lines) r(rate integer) where r.rate < 0) then
    raise exception 'no rate of a line''s tax code covers the date, and the line gives no taxRateBps' using errcode = '22023', hint = 'TAX_RATE_INVALID';
  end if;
  select coalesce(sum(r.after) filter (where not r.fixed), 0), coalesce(sum(r.disc), 0) into v_net, v_line_discount
  from jsonb_to_recordset(v_lines) r(after bigint, disc bigint, fixed boolean);
  v_record_discount := case
    when v_net > 0 then least(v_net, round(v_net * v_bps / 10000.0)::bigint + v_amount)
    else 0
  end;
  with grouped as (
    select r.rate, r."codeId" as code_id, r.code, r.type, sum(r.after) as amount, sum(r.tax) as tax,
      coalesce(sum(r.after) filter (where not r.fixed), 0) as base,
      coalesce(sum(r.taxable) filter (where not r.fixed), 0) as taxable
    from jsonb_to_recordset(v_lines) r(rate integer, "codeId" uuid, code text, type text, after bigint, tax bigint, taxable bigint, fixed boolean)
    group by 1, 2, 3, 4
  ), shared as (
    select g.rate, g.code_id, g.code, g.type, g.amount, g.tax, g.taxable,
      case when v_net > 0
        then round(v_record_discount * sum(g.base) over w / v_net) - round(v_record_discount * (sum(g.base) over w - g.base) / v_net)
        else 0
      end as share
    from grouped g
    window w as (order by g.rate, g.code nulls first, g.code_id nulls first rows between unbounded preceding and current row)
  ), reduced as (
    select s.rate, s.code_id, s.code, s.type, s.share, s.amount - s.share as amount,
      s.tax + case
        when s.rate <= 0 then 0
        when s.type = 'margin' then round((s.taxable - s.share) * s.rate / (10000.0 + s.rate))
        else round((s.taxable - s.share) * (10000 - v_restriction) * s.rate / (10000.0 * (case when v_inclusive then 10000.0 + s.rate else 10000.0 end)))
      end as tax
    from shared s
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'taxCodeId', x.code_id,
      'code', x.code,
      'type', x.type,
      'rateBps', x.rate,
      'net', (case when v_inclusive or x.type = 'margin' then x.amount - x.tax else x.amount end)::text,
      'tax', x.tax::text,
      'gross', (case when v_inclusive or x.type = 'margin' then x.amount else x.amount + x.tax end)::text,
      'discount', x.share::text,
      'showTax', x.type <> 'margin'
    ) order by x.rate, x.code nulls first, x.code_id nulls first), '[]'::jsonb)
    into v_groups
  from reduced x;
  return jsonb_build_object(
    'groups', v_groups,
    'subtotal', (select coalesce(sum((g ->> 'net')::bigint), 0) from jsonb_array_elements(v_groups) g)::text,
    'taxTotal', (select coalesce(sum((g ->> 'tax')::bigint), 0) from jsonb_array_elements(v_groups) g)::text,
    'total', (select coalesce(sum((g ->> 'gross')::bigint), 0) from jsonb_array_elements(v_groups) g)::text,
    'discountTotal', (v_line_discount + v_record_discount)::text,
    'showTaxAmount', not exists (select 1 from jsonb_array_elements(v_groups) g where g ->> 'type' = 'margin')
  );
exception
  when invalid_text_representation or numeric_value_out_of_range or datatype_mismatch then
    raise exception 'quantity, unitAmount, discountBps, unitCost and taxRateBps must be numbers and taxCodeId a uuid' using errcode = '22023', hint = 'TAX_COMPUTE_INVALID';
end;
$function$;

REVOKE ALL ON FUNCTION "better_supabase"."invoice_totals_by_rate"(uuid) FROM PUBLIC;
