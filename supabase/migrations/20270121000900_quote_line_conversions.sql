SET local check_function_bodies = off;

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
  if exists (select 1 from "better_supabase"."quote_lines" x where x."parent_id" = v_quote."id" and (not x."optional" or x."selected")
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
      'requiresShipping', coalesce(cp."kind" = 'physical', false)) || case when x."unit" is null then '{}'::jsonb else jsonb_build_object('unit', x."unit"::text) end order by x."position"), '[]'::jsonb)
  into v_lines
  from "better_supabase"."quote_lines" x
  cross join lateral (select round(x."quantity" * x."unit_amount")::bigint as subtotal,
    (round(round(x."quantity" * x."unit_amount") * x."discount_bps" / 10000.0) + least(coalesce(x."discount_amount", 0), greatest(round(x."quantity" * x."unit_amount") - round(round(x."quantity" * x."unit_amount") * x."discount_bps" / 10000.0), 0)))::bigint as discount,
    x."tax_rate_bps" as rate) s
  left join "better_supabase"."product_variants" cv on x."product_type"::text = 'product_variant' and x."product_id" ~* '^[0-9a-f-]{36}$' and cv."id" = x."product_id"::uuid and cv."tenant_id" = v_quote."tenant_id"
  left join "better_supabase"."products" cp on cp."id" = cv."product_id"
  where x."parent_id" = v_quote."id" and (not x."optional" or x."selected") and x."quantity" > 0;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'the quote has no lines to order' using errcode = '55000', hint = 'ORDERS_LINES_INVALID';
  end if;
  return "better_supabase"."order_from_document"(v_quote."tenant_id", v_attrs || jsonb_build_object(
    'currency', v_quote."currency", 'taxInclusive', v_quote."prices_include_tax",
    'subtotal', v_quote."list_total"::text, 'discountTotal', v_quote."discount_total"::text, 'shippingTotal', '0',
    'taxTotal', v_quote."tax_total"::text, 'total', v_quote."total"::text,
    'origin', jsonb_build_object('type', 'quote', 'id', v_quote."id"::text), 'quoteId', v_quote."id"),
    v_lines, nullif(v_attrs ->> 'locationId', '')::uuid);
end;
$function$;
