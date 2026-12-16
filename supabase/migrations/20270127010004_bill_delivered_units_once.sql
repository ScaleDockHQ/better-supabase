-- Invoices bill each delivered unit of an order once, and say which units they leave out.
set lock_timeout = '5s';

create or replace function "better_supabase"."invoice_from_sources"(tenant uuid, party jsonb, source_refs jsonb, options jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_refs jsonb := invoice_from_sources.source_refs;
  v_options jsonb := coalesce(invoice_from_sources.options, '{}'::jsonb);
  v_cand jsonb := '[]'::jsonb;
  v_time jsonb;
  v_time_seen integer := 0;
  v_time_ids jsonb;
  v_claimed jsonb;
  v_ref jsonb;
  v_group record;
  v_group_rows jsonb;
  v_lines jsonb;
  v_attrs jsonb;
  v_company jsonb;
  v_invoice jsonb;
  v_invoices jsonb := '[]'::jsonb;
  v_skipped jsonb := '[]'::jsonb;
  v_link record;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if better_supabase.import_run() is not null then
    raise exception 'sources are not invoiced in import mode; import the invoices instead' using errcode = '55000', hint = 'INVOICE_SOURCES_IMPORTING';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', invoice_from_sources.tenant, 'invoices.write'), false)) then
    raise exception 'not allowed to change invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if jsonb_typeof(invoice_from_sources.party) is distinct from 'object' or nullif(trim(invoice_from_sources.party ->> 'type'), '') is null
    or nullif(trim(invoice_from_sources.party ->> 'id'), '') is null then
    raise exception 'party is { type, id }' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  if jsonb_typeof(v_refs) is distinct from 'array' or jsonb_array_length(v_refs) not between 1 and 200 then
    raise exception 'source_refs is a list of 1 to 200 sources' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  if jsonb_typeof(v_options) is distinct from 'object' then
    raise exception 'options is an object' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  for v_ref in select e.value from jsonb_array_elements(v_refs) e loop
    if jsonb_typeof(v_ref) is distinct from 'object' or (v_ref ->> 'type') is null or (v_ref ->> 'type') not in ('order', 'shipment', 'time') then
      raise exception 'each source is an object with a type of order, shipment or time' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
    end if;
    if (v_ref ->> 'type') = 'time' then
      null;
    elsif (v_ref ->> 'id') is null or (v_ref ->> 'id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      raise exception 'an order or shipment source needs an id' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
    elsif (v_ref ->> 'type') = 'shipment' and false then
      raise exception 'this layout has no shipments with a subject to invoice' using errcode = '22023', hint = 'INVOICE_SOURCE_UNSUPPORTED';
    elsif v_ref -> 'lines' is not null and (jsonb_typeof(v_ref -> 'lines') is distinct from 'array' or (v_ref ->> 'type') <> 'order'
      or exists (select 1 from jsonb_array_elements(v_ref -> 'lines') w where jsonb_typeof(w) is distinct from 'object' or (w ->> 'id') is null
        or (w ->> 'quantity') is null or (w ->> 'quantity') !~ '^[0-9]{1,10}$' or (w ->> 'quantity')::numeric <= 0)) then
      raise exception 'lines is a list of { id, quantity } with a whole positive quantity, on an order source' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
    end if;
  end loop;
  if exists (select 1 from jsonb_array_elements(v_refs) e where e.value ->> 'type' in ('order', 'shipment') group by e.value ->> 'type', lower(e.value ->> 'id') having count(*) > 1) then
    raise exception 'each order or shipment is listed once; put every line of an order in its lines' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('invoice_sources:' || invoice_from_sources.tenant::text, 0));
  for v_ref in select e.value from jsonb_array_elements(v_refs) e where e.value ->> 'type' in ('order', 'shipment') loop
    if (v_ref ->> 'type') = 'order' then
      if not exists (select 1 from "better_supabase"."orders" o where o."id" = (v_ref ->> 'id')::uuid and o."tenant_id" = invoice_from_sources.tenant) then
        raise exception 'no such order in this organization' using errcode = 'P0002', hint = 'INVOICE_SOURCE_NOT_FOUND';
      end if;
      if not exists (select 1 from "better_supabase"."orders" o where o."id" = (v_ref ->> 'id')::uuid and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected") then
        raise exception 'an order is invoiced once it is confirmed or paid and wasn''t invoiced at checkout' using errcode = '55000', hint = 'INVOICE_SOURCE_NOT_READY';
      end if;
    else
      if not exists (select 1 from "better_supabase"."shipments" sh where sh."id" = (v_ref ->> 'id')::uuid and sh."tenant_id" = invoice_from_sources.tenant) then
        raise exception 'no such shipment in this organization' using errcode = 'P0002', hint = 'INVOICE_SOURCE_NOT_FOUND';
      end if;
      if not exists (select 1 from "better_supabase"."shipments" sh where sh."id" = (v_ref ->> 'id')::uuid
        and sh."status" = 'delivered' and sh."subject_type" = 'order') then
        raise exception 'a shipment is invoiced once it is delivered and belongs to an order' using errcode = '55000', hint = 'INVOICE_SOURCE_NOT_READY';
      end if;
      null;
    end if;
  end loop;
  select coalesce(jsonb_agg(to_jsonb(c) order by c."sourceType", c.ref, c."sourceId", c.pos), '[]'::jsonb) into v_cand
  from (
  with so as materialized (
    select o."id" as id from "better_supabase"."orders" o
    where o."tenant_id" = invoice_from_sources.tenant and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected" and o."id" = any (array((select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'order') union
      select case when sh."subject_id" ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then sh."subject_id"::uuid end from "better_supabase"."shipments" sh
      where sh."id" in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'shipment') and sh."tenant_id" = invoice_from_sources.tenant and sh."subject_type" = 'order'))
  ), sp as materialized (
    select sh."id" as source_id, coalesce(sh."reference", sh."id"::text) as ref, sl."id" as source_line, so.id as order_id,
      sl."variant_id"::text as item, sl."quantity"::numeric as quantity,
      greatest(sl."quantity"::numeric - coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."source" = 'shipment' and z."source_line_id" = sl."id" and zi."status" <> 'void'), 0)::numeric, 0) as left_over,
      al.order_line as order_line
    from so
    join "better_supabase"."shipments" sh on sh."tenant_id" = invoice_from_sources.tenant and sh."subject_id" = so.id::text and sh."subject_type" = 'order' and sh."status" = 'delivered'
    join "better_supabase"."shipment_lines" sl on sl."shipment_id" = sh."id" and sl."direction" = 'outbound'
    left join lateral (select case when al."line_id" ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then al."line_id"::uuid end as order_line from "better_supabase"."stock_allocations" al
      where al."id" = sl."allocation_id" and al."tenant_id" = invoice_from_sources.tenant and al."document_type" = 'order' and al."document_id" = so.id::text) al on true
  ), ln as (
    select l."id" as id, so.id as order_id, coalesce(l."variant_id", l."id")::text as item, l."position" as pos,
      l."quantity"::numeric as ordered, l."quantity_returned"::numeric as returned,
      (case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end)::numeric as fulfilled,
      coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."order_line_id" = l."id" and zi."status" <> 'void'), 0)::numeric as done,
      coalesce((select sum(sp.quantity) from sp where sp.order_line = l."id"), 0) as shipped,
      greatest(coalesce((select sum(al."fulfilled" - coalesce((select sum(xl."quantity") from "better_supabase"."shipment_lines" xl join "better_supabase"."shipments" xs on xs."id" = xl."shipment_id"
        where xl."allocation_id" = al."id" and xl."direction" = 'outbound' and xs."status" not in ('draft', 'cancelled')), 0))
        from "better_supabase"."stock_allocations" al where al."tenant_id" = invoice_from_sources.tenant and al."document_type" = 'order' and al."document_id" = so.id::text and al."line_id" = l."id"::text), 0), 0)::numeric as other_stock
    from so join "better_supabase"."order_lines" l on l."order_id" = so.id
  ), base as (
    select ln.*, least(ln.ordered, greatest(ln.fulfilled, ln.shipped + least(ln.fulfilled, ln.other_stock))) as sure,
      coalesce((select sum(sp.quantity) from sp where sp.order_id = ln.order_id and sp.item = ln.item), 0) as item_shipped
    from ln
  ), item as (
    select base.*, sum(base.ordered) over w as item_ordered, sum(base.fulfilled) over w as item_fulfilled, sum(base.sure) over w as item_sure,
      sum(base.returned + base.done) over w as item_gone,
      coalesce(sum(base.ordered - base.sure) over (w order by base.pos, base.id rows between unbounded preceding and 1 preceding), 0) as room_before
    from base window w as (partition by base.order_id, base.item)
  ), op as materialized (
    -- Units no order line is known for go to the lines of the variant in order.
    select item.*, v.units, item.item_shipped > item.item_ordered as over,
      greatest(item.sure + greatest(least(item.ordered - item.sure, v.units - item.item_sure - item.room_before), 0) - item.returned - item.done, 0) as line_open,
      greatest(v.units - item.item_gone, 0) as item_open,
      case when item.item_shipped > item.item_ordered then item.item_shipped - item.item_ordered
        else least(item.item_ordered, item.item_fulfilled + item.item_shipped) - v.units end as gap
    from item cross join lateral (select greatest(item.item_sure, least(item.item_ordered, item.item_shipped)) as units) v
  ), known as (
    select ''::text as part, 1 as rank, 'order'::text as source_type, op.order_id as source_id, op.id as source_line, null::text as ref, op.order_id, op.item, op.id as order_line,
      op.line_open, op.item_open, asked.qty as requested, least(op.line_open, op.item_open) as avail
    from op
    left join lateral (select x.value -> 'lines' as lines from jsonb_array_elements(v_refs) x
      where x.value ->> 'type' = 'order' and (x.value ->> 'id')::uuid = op.order_id) r0 on true
    left join lateral (select sum((w ->> 'quantity')::numeric) as qty from jsonb_array_elements(r0.lines) w
      where (w ->> 'id')::uuid = op.id) asked on true
    where op.order_id in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'order') and (r0.lines is null or asked.qty is not null)
    union all
    select ''::text, 2, 'shipment', sp.source_id, sp.source_line, sp.ref, sp.order_id, op.item, op.id, op.line_open, op.item_open, null, sp.left_over
    from sp join op on op.id = sp.order_line where true and sp.source_id in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'shipment')
  ), by_line as (
    select known.*, w.want, coalesce(sum(w.want) over (partition by known.part, known.order_line
      order by known.rank, known.source_id, known.source_line rows between unbounded preceding and 1 preceding), 0) as before
    from known cross join lateral (select least(coalesce(known.requested, known.avail), known.avail) as want) w
  ), by_item as (
    select by_line.*, g.granted, coalesce(sum(g.granted) over (partition by by_line.part, by_line.order_id, by_line.item
      order by by_line.rank, by_line.source_id, by_line.source_line rows between unbounded preceding and 1 preceding), 0) as item_before
    from by_line cross join lateral (select greatest(least(by_line.want, by_line.line_open - by_line.before), 0) as granted) g
  ), first as materialized (
    select by_item.*, greatest(least(by_item.granted, by_item.item_open - by_item.item_before), 0) as qty from by_item
  ), loose as (
    select ''::text as part, sp.source_id, sp.source_line, sp.ref, sp.order_id, sp.item, sp.left_over,
      coalesce(sum(sp.left_over) over (partition by sp.order_id, sp.item order by sp.source_id, sp.source_line rows between unbounded preceding and 1 preceding), 0) as lo
    from sp where not exists (select 1 from op where op.id = sp.order_line) and sp.source_id in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'shipment')
  ), room as (
    select p.part, op.order_id, op.item, op.id, op.pos, r.open,
      coalesce(sum(r.open) over (partition by p.part, op.order_id, op.item order by op.pos, op.id rows between unbounded preceding and 1 preceding), 0) as lo,
      op.item_open - coalesce((select sum(first.qty) from first where first.part = p.part and first.order_id = op.order_id and first.item = op.item), 0) as item_left
    from (select distinct loose.part, loose.order_id, loose.item from loose) p
    join op on op.order_id = p.order_id and op.item = p.item
    cross join lateral (select op.line_open - coalesce((select sum(first.qty) from first where first.part = p.part and first.order_line = op.id), 0) as open) r
  ), taken as materialized (
    select first.part, first.rank, first.source_type, first.source_id, first.source_line, first.ref, first.order_line, first.requested, first.avail, first.qty
    from first where first.qty > 0 or first.requested is not null
    union all
    select loose.part, 3, 'shipment', loose.source_id, loose.source_line, loose.ref, room.id, null, loose.left_over, q.qty
    from loose join room on room.part = loose.part and room.order_id = loose.order_id and room.item = loose.item
    cross join lateral (select least(loose.lo + loose.left_over, room.lo + room.open, room.item_left) - greatest(loose.lo, room.lo) as qty) q
    where q.qty > 0
  ), rest as (
    select 1 as rank, op.order_id as source_id, null::uuid as source_line, op.order_id, op.item, max(op.gap) as quantity, max(op.gap) as gap, bool_or(op.over) as over
    from op where op.order_id in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'order') and not exists (
      select 1 from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'order' and (x.value ->> 'id')::uuid = op.order_id and x.value -> 'lines' is not null)
    group by op.order_id, op.item
    union all
    select 2, sp.source_id, sp.source_line, sp.order_id, sp.item,
      greatest(sp.left_over - coalesce((select sum(x.qty) from taken x where x.source_type = 'shipment' and x.source_line = sp.source_line), 0), 0),
      coalesce(g.gap, sp.quantity), coalesce(g.over, true)
    from sp left join lateral (select max(op.gap) as gap, bool_or(op.over) as over from op where op.order_id = sp.order_id and op.item = sp.item) g on true
    where sp.source_id in (select (x.value ->> 'id')::uuid from jsonb_array_elements(v_refs) x where x.value ->> 'type' = 'shipment')
  ), gaps as (
    select case rest.rank when 1 then 'order' else 'shipment' end as source_type, rest.source_id, rest.over,
      greatest(least(rest.quantity, rest.gap - coalesce(sum(rest.quantity) over (partition by rest.order_id, rest.item
        order by rest.rank, rest.source_id, rest.source_line rows between unbounded preceding and 1 preceding), 0)), 0) as quantity
    from rest
  ), billable as (
    select taken.*, coalesce(sum(taken.qty) over (partition by taken.part, taken.order_line
      order by taken.rank, taken.source_id, taken.source_line rows between unbounded preceding and 1 preceding), 0) as earlier
    from taken
  )
  select r.source_type as "sourceType", r.source_id as "sourceId", r.source_line as "sourceLine", r.order_line as "orderLine",
    v.ref, l."position" as pos, l."title" || ' (' || v.ref || ')' as description, r.qty, r.avail, r.requested,
    l."unit_amount" as "unitAmount",
    (round(l."discount"::numeric * (op.done + r.earlier + r.qty) / op.ordered) - round(l."discount"::numeric * (op.done + r.earlier) / op.ordered))::bigint as "discountAmount",
    case when v.net > 0 then round(l."tax" * 10000.0 / v.net)::integer else 0 end as "taxRateBps",
    l."tax_code_id" as "taxCodeId", l."variant_id" as variant,
    l."billing_party" as "billingParty", l."billing_party_id" as "billingPartyId",
    l."billing_account_id" as "billingAccountId", l."unit_cost" as "unitCost",
    o."currency"::text as currency, o."tax_inclusive" as "taxInclusive", o."buyer" as buyer, null::text as reason
  from billable r
  join op on op.id = r.order_line
  join "better_supabase"."order_lines" l on l."id" = op.id
  join "better_supabase"."orders" o on o."id" = op.order_id
  cross join lateral (select coalesce(r.ref, o."number"::text) as ref, case when o."tax_inclusive" then l."total" - l."tax" else l."total" end as net) v
  union all
  select gaps.source_type, gaps.source_id, null, null, null, null, null, 0, sum(gaps.quantity), null, null, null, null, null, null, null, null, null, null, null, null, null,
    case when gaps.over then 'not_ordered' else 'overlap' end
  from gaps where gaps.quantity > 0 group by gaps.source_type, gaps.source_id, gaps.over) c;
  for v_ref in select e.value from jsonb_array_elements(v_refs) e where e.value ->> 'type' = 'time' loop
    v_time := "better_supabase"."time_lines_for_invoice"(invoice_from_sources.tenant, coalesce(v_ref -> 'scope', '{}'::jsonb), coalesce(coalesce(v_ref -> 'scope', '{}'::jsonb) ->> 'groupBy', 'subject'));
    v_cand := v_cand || coalesce((select jsonb_agg(jsonb_build_object(
        'sourceType', 'time', 'sourceId', null, 'description', x.value ->> 'description', 'qty', (x.value ->> 'quantity')::numeric,
        'avail', (x.value ->> 'quantity')::numeric, 'unitAmount', (x.value ->> 'unitAmount')::bigint, 'discountAmount', 0, 'taxRateBps', 0,
        'billingParty', 'customer', 'currency', x.value ->> 'currency', 'taxInclusive', false, 'entryIds', x.value -> 'entryIds')
        order by x.ordinality) from jsonb_array_elements(v_time) with ordinality x(value, ordinality)), '[]'::jsonb);
    v_time_seen := v_time_seen + 1;
  end loop;
  if v_time_seen > 1 and exists (
    select 1 from jsonb_array_elements(v_cand) e cross join lateral jsonb_array_elements_text(e.value -> 'entryIds') x(id)
    where e.value ->> 'sourceType' = 'time' group by x.id having count(*) > 1) then
    raise exception 'two time sources cover the same entry' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(v_cand) e where e.value ->> 'requested' is not null
    and (e.value ->> 'requested')::numeric > (e.value ->> 'avail')::numeric and (e.value ->> 'avail')::numeric > 0) then
    raise exception 'a line is invoiced for more than is delivered and not yet invoiced' using errcode = '22023', hint = 'INVOICE_SOURCE_QUANTITY';
  end if;
  if exists (select 1 from jsonb_array_elements(v_cand) e where jsonb_typeof(e.value -> 'buyer') = 'object' and e.value -> 'buyer' ->> 'id' is not null
    and (e.value -> 'buyer' ->> 'id') is distinct from (invoice_from_sources.party ->> 'id')
    and (e.value ->> 'qty')::numeric > 0) then
    raise exception 'an order was placed by another buyer than the party' using errcode = '22023', hint = 'INVOICE_SOURCE_PARTY';
  end if;
  select coalesce(jsonb_agg(x.entry), '[]'::jsonb) into v_skipped from (
    select jsonb_build_object('type', r.value ->> 'type', 'id', r.value ->> 'id', 'reason', 'invoiced') as entry
    from jsonb_array_elements(v_refs) r
    where r.value ->> 'type' in ('order', 'shipment') and not exists (
      select 1 from jsonb_array_elements(v_cand) e where e.value ->> 'sourceId' = lower(r.value ->> 'id')
        and ((e.value ->> 'qty')::numeric > 0 or e.value ->> 'reason' is not null))
    union all
    select jsonb_build_object('type', e.value ->> 'sourceType', 'id', e.value ->> 'sourceId', 'reason', e.value ->> 'reason', 'quantity', e.value ->> 'avail')
    from jsonb_array_elements(v_cand) e where e.value ->> 'reason' is not null
  ) x;
  for v_group in
    select distinct e.value ->> 'billingParty' as billing_party, e.value ->> 'billingPartyId' as billing_party_id,
      e.value ->> 'currency' as currency, (e.value ->> 'taxInclusive')::boolean as tax_inclusive
    from jsonb_array_elements(v_cand) e where (e.value ->> 'qty')::numeric > 0
    order by 1, 2 nulls first, 3, 4
  loop
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'description', e.value ->> 'description', 'quantity', (e.value ->> 'qty')::numeric,
        'unitAmount', (e.value ->> 'unitAmount'), 'discountAmount', (e.value ->> 'discountAmount'),
        'taxRateBps', (e.value ->> 'taxRateBps')::integer, 'taxCodeId', e.value ->> 'taxCodeId',
        'billingParty', e.value ->> 'billingParty', 'billingPartyId', e.value ->> 'billingPartyId',
        'billingAccountId', e.value ->> 'billingAccountId', 'unitCost', e.value ->> 'unitCost',
        'product', case when e.value ->> 'variant' is null then null else jsonb_build_object('type', 'product_variant', 'id', e.value ->> 'variant') end)) order by e.ordinality), jsonb_agg(e.value order by e.ordinality),
      coalesce(jsonb_agg(e.value -> 'entryIds') filter (where e.value ->> 'sourceType' = 'time'), '[]'::jsonb)
      into v_lines, v_group_rows, v_time_ids
    from jsonb_array_elements(v_cand) with ordinality e(value, ordinality)
    where (e.value ->> 'qty')::numeric > 0 and e.value ->> 'billingParty' = v_group.billing_party
      and e.value ->> 'billingPartyId' is not distinct from v_group.billing_party_id
      and e.value ->> 'currency' = v_group.currency and (e.value ->> 'taxInclusive')::boolean = v_group.tax_inclusive;
    select coalesce(jsonb_agg(z.id), '[]'::jsonb) into v_time_ids from (
      select distinct x.value as id from jsonb_array_elements(v_time_ids) g, jsonb_array_elements(g.value) x(value)) z;
    v_company := case when v_group.billing_party <> 'customer' and v_group.billing_party_id is not null
      then jsonb_build_object('type', invoice_from_sources.party ->> 'type', 'id', v_group.billing_party_id)
      else jsonb_build_object('type', invoice_from_sources.party ->> 'type', 'id', invoice_from_sources.party ->> 'id') end;
    v_attrs := (coalesce(v_options -> 'attrs', '{}'::jsonb) - 'origin' - 'currency' - 'company' - 'pricesIncludeTax')
      || jsonb_build_object('company', v_company, 'currency', v_group.currency,
        'title', coalesce(nullif(trim(v_options ->> 'title'), ''), nullif(trim(v_options -> 'attrs' ->> 'title'), ''), 'Delivered goods and services'))
      || case when v_group.tax_inclusive then jsonb_build_object('pricesIncludeTax', true) else '{}'::jsonb end;
    v_invoice := "better_supabase"."create_invoice"(invoice_from_sources.tenant, v_attrs, v_lines);
    insert into "better_supabase"."invoice_line_sources" ("tenant_id", "invoice_id", "position", "source", "source_id", "source_line_id", "order_line_id", "quantity")
    select invoice_from_sources.tenant, (v_invoice ->> 'id')::uuid, g.ordinality, g.value ->> 'sourceType', (g.value ->> 'sourceId')::uuid, (g.value ->> 'sourceLine')::uuid, (g.value ->> 'orderLine')::uuid, (g.value ->> 'qty')::numeric
    from jsonb_array_elements(v_group_rows) with ordinality g(value, ordinality)
    where g.value ->> 'sourceType' <> 'time';
    for v_link in
      select y."order_id"::text as id, jsonb_agg(jsonb_build_object('sourceLineId', z.line, 'quantity', z.quantity) order by y."position") as lines
      from (
        select (g.value ->> 'orderLine')::uuid as line, sum((g.value ->> 'qty')::numeric) as quantity
        from jsonb_array_elements(v_group_rows) g(value) where g.value ->> 'sourceType' <> 'time' group by 1
      ) z join "better_supabase"."order_lines" y on y."id" = z.line
      group by 1 order by 1
    loop
      perform "better_supabase"."record_document_flow"(invoice_from_sources.tenant, 'order', v_link.id, 'invoice', (v_invoice ->> 'id'), v_link.lines, 'copy', null);
    end loop;
    for v_link in
      select distinct g.value ->> 'sourceId' as id from jsonb_array_elements(v_group_rows) g(value) where g.value ->> 'sourceType' = 'shipment' order by 1
    loop
      perform "better_supabase"."record_document_flow"(invoice_from_sources.tenant, 'shipment', v_link.id, 'invoice', (v_invoice ->> 'id'), null, 'lineage', null);
    end loop;
    if jsonb_array_length(v_time_ids) > 0 then
      v_claimed := "better_supabase"."claim_time_for_invoice"(invoice_from_sources.tenant, (v_invoice ->> 'id')::uuid, v_time_ids);
      insert into "better_supabase"."invoice_line_sources" ("tenant_id", "invoice_id", "position", "source", "source_id", "quantity")
      select invoice_from_sources.tenant, (v_invoice ->> 'id')::uuid, g.ordinality, 'time', (x.value)::uuid,
        greatest(round(((c.value ->> 'seconds')::numeric) / 3600.0, 4), 0.0001)
      from jsonb_array_elements(v_group_rows) with ordinality g(value, ordinality)
      cross join lateral jsonb_array_elements_text(coalesce(g.value -> 'entryIds', '[]'::jsonb)) x(value)
      join jsonb_array_elements(v_claimed) c(value) on c.value ->> 'entryId' = x.value
      where g.value ->> 'sourceType' = 'time';
    end if;
    v_invoices := v_invoices || jsonb_build_array(v_invoice);
  end loop;
  return jsonb_build_object('invoices', v_invoices, 'skipped', v_skipped);
end;
$$;

create or replace function "better_supabase"."sources_ready_to_invoice"(tenant uuid, party jsonb default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', sources_ready_to_invoice.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('type', g."sourceType", 'id', g."sourceId", 'reference', g.ref, 'currency', g.currency,
      'lines', g.lines, 'quantity', g.quantity::text, 'amount', g.amount::text) order by g."sourceType", g.ref, g."sourceId")
    from (select c."sourceType", c."sourceId", min(c.ref) as ref, min(c.currency) as currency, count(*) as lines, sum(c.qty) as quantity,
        sum(round(c.qty * c."unitAmount") - c."discountAmount")::bigint as amount
      from (
  with so as materialized (
    select o."id" as id from "better_supabase"."orders" o
    where o."tenant_id" = sources_ready_to_invoice.tenant and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected" and (sources_ready_to_invoice.party is null or (o."buyer" @> sources_ready_to_invoice.party))
  ), sp as materialized (
    select sh."id" as source_id, coalesce(sh."reference", sh."id"::text) as ref, sl."id" as source_line, so.id as order_id,
      sl."variant_id"::text as item, sl."quantity"::numeric as quantity,
      greatest(sl."quantity"::numeric - coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."source" = 'shipment' and z."source_line_id" = sl."id" and zi."status" <> 'void'), 0)::numeric, 0) as left_over,
      al.order_line as order_line
    from so
    join "better_supabase"."shipments" sh on sh."tenant_id" = sources_ready_to_invoice.tenant and sh."subject_id" = so.id::text and sh."subject_type" = 'order' and sh."status" = 'delivered'
    join "better_supabase"."shipment_lines" sl on sl."shipment_id" = sh."id" and sl."direction" = 'outbound'
    left join lateral (select case when al."line_id" ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then al."line_id"::uuid end as order_line from "better_supabase"."stock_allocations" al
      where al."id" = sl."allocation_id" and al."tenant_id" = sources_ready_to_invoice.tenant and al."document_type" = 'order' and al."document_id" = so.id::text) al on true
  ), ln as (
    select l."id" as id, so.id as order_id, coalesce(l."variant_id", l."id")::text as item, l."position" as pos,
      l."quantity"::numeric as ordered, l."quantity_returned"::numeric as returned,
      (case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end)::numeric as fulfilled,
      coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."order_line_id" = l."id" and zi."status" <> 'void'), 0)::numeric as done,
      coalesce((select sum(sp.quantity) from sp where sp.order_line = l."id"), 0) as shipped,
      greatest(coalesce((select sum(al."fulfilled" - coalesce((select sum(xl."quantity") from "better_supabase"."shipment_lines" xl join "better_supabase"."shipments" xs on xs."id" = xl."shipment_id"
        where xl."allocation_id" = al."id" and xl."direction" = 'outbound' and xs."status" not in ('draft', 'cancelled')), 0))
        from "better_supabase"."stock_allocations" al where al."tenant_id" = sources_ready_to_invoice.tenant and al."document_type" = 'order' and al."document_id" = so.id::text and al."line_id" = l."id"::text), 0), 0)::numeric as other_stock
    from so join "better_supabase"."order_lines" l on l."order_id" = so.id
  ), base as (
    select ln.*, least(ln.ordered, greatest(ln.fulfilled, ln.shipped + least(ln.fulfilled, ln.other_stock))) as sure,
      coalesce((select sum(sp.quantity) from sp where sp.order_id = ln.order_id and sp.item = ln.item), 0) as item_shipped
    from ln
  ), item as (
    select base.*, sum(base.ordered) over w as item_ordered, sum(base.fulfilled) over w as item_fulfilled, sum(base.sure) over w as item_sure,
      sum(base.returned + base.done) over w as item_gone,
      coalesce(sum(base.ordered - base.sure) over (w order by base.pos, base.id rows between unbounded preceding and 1 preceding), 0) as room_before
    from base window w as (partition by base.order_id, base.item)
  ), op as materialized (
    -- Units no order line is known for go to the lines of the variant in order.
    select item.*, v.units, item.item_shipped > item.item_ordered as over,
      greatest(item.sure + greatest(least(item.ordered - item.sure, v.units - item.item_sure - item.room_before), 0) - item.returned - item.done, 0) as line_open,
      greatest(v.units - item.item_gone, 0) as item_open,
      case when item.item_shipped > item.item_ordered then item.item_shipped - item.item_ordered
        else least(item.item_ordered, item.item_fulfilled + item.item_shipped) - v.units end as gap
    from item cross join lateral (select greatest(item.item_sure, least(item.item_ordered, item.item_shipped)) as units) v
  ), known as (
    select op.order_id::text as part, 1 as rank, 'order'::text as source_type, op.order_id as source_id, op.id as source_line, null::text as ref, op.order_id, op.item, op.id as order_line,
      op.line_open, op.item_open, null::numeric as requested, least(op.line_open, op.item_open) as avail
    from op
    where true
    union all
    select sp.source_id::text, 2, 'shipment', sp.source_id, sp.source_line, sp.ref, sp.order_id, op.item, op.id, op.line_open, op.item_open, null, sp.left_over
    from sp join op on op.id = sp.order_line where true
  ), by_line as (
    select known.*, w.want, coalesce(sum(w.want) over (partition by known.part, known.order_line
      order by known.rank, known.source_id, known.source_line rows between unbounded preceding and 1 preceding), 0) as before
    from known cross join lateral (select least(coalesce(known.requested, known.avail), known.avail) as want) w
  ), by_item as (
    select by_line.*, g.granted, coalesce(sum(g.granted) over (partition by by_line.part, by_line.order_id, by_line.item
      order by by_line.rank, by_line.source_id, by_line.source_line rows between unbounded preceding and 1 preceding), 0) as item_before
    from by_line cross join lateral (select greatest(least(by_line.want, by_line.line_open - by_line.before), 0) as granted) g
  ), first as materialized (
    select by_item.*, greatest(least(by_item.granted, by_item.item_open - by_item.item_before), 0) as qty from by_item
  ), loose as (
    select sp.source_id::text as part, sp.source_id, sp.source_line, sp.ref, sp.order_id, sp.item, sp.left_over,
      coalesce(sum(sp.left_over) over (partition by sp.source_id, sp.order_id, sp.item order by sp.source_id, sp.source_line rows between unbounded preceding and 1 preceding), 0) as lo
    from sp where not exists (select 1 from op where op.id = sp.order_line)
  ), room as (
    select p.part, op.order_id, op.item, op.id, op.pos, r.open,
      coalesce(sum(r.open) over (partition by p.part, op.order_id, op.item order by op.pos, op.id rows between unbounded preceding and 1 preceding), 0) as lo,
      op.item_open - coalesce((select sum(first.qty) from first where first.part = p.part and first.order_id = op.order_id and first.item = op.item), 0) as item_left
    from (select distinct loose.part, loose.order_id, loose.item from loose) p
    join op on op.order_id = p.order_id and op.item = p.item
    cross join lateral (select op.line_open - coalesce((select sum(first.qty) from first where first.part = p.part and first.order_line = op.id), 0) as open) r
  ), taken as materialized (
    select first.part, first.rank, first.source_type, first.source_id, first.source_line, first.ref, first.order_line, first.requested, first.avail, first.qty
    from first where first.qty > 0 or first.requested is not null
    union all
    select loose.part, 3, 'shipment', loose.source_id, loose.source_line, loose.ref, room.id, null, loose.left_over, q.qty
    from loose join room on room.part = loose.part and room.order_id = loose.order_id and room.item = loose.item
    cross join lateral (select least(loose.lo + loose.left_over, room.lo + room.open, room.item_left) - greatest(loose.lo, room.lo) as qty) q
    where q.qty > 0
  ), billable as (
    select taken.*, coalesce(sum(taken.qty) over (partition by taken.part, taken.order_line
      order by taken.rank, taken.source_id, taken.source_line rows between unbounded preceding and 1 preceding), 0) as earlier
    from taken
  )
  select r.source_type as "sourceType", r.source_id as "sourceId", r.source_line as "sourceLine", r.order_line as "orderLine",
    v.ref, l."position" as pos, l."title" || ' (' || v.ref || ')' as description, r.qty, r.avail, r.requested,
    l."unit_amount" as "unitAmount",
    (round(l."discount"::numeric * (op.done + r.earlier + r.qty) / op.ordered) - round(l."discount"::numeric * (op.done + r.earlier) / op.ordered))::bigint as "discountAmount",
    case when v.net > 0 then round(l."tax" * 10000.0 / v.net)::integer else 0 end as "taxRateBps",
    l."tax_code_id" as "taxCodeId", l."variant_id" as variant,
    l."billing_party" as "billingParty", l."billing_party_id" as "billingPartyId",
    l."billing_account_id" as "billingAccountId", l."unit_cost" as "unitCost",
    o."currency"::text as currency, o."tax_inclusive" as "taxInclusive", o."buyer" as buyer, null::text as reason
  from billable r
  join op on op.id = r.order_line
  join "better_supabase"."order_lines" l on l."id" = op.id
  join "better_supabase"."orders" o on o."id" = op.order_id
  cross join lateral (select coalesce(r.ref, o."number"::text) as ref, case when o."tax_inclusive" then l."total" - l."tax" else l."total" end as net) v) c where c.qty > 0
      group by c."sourceType", c."sourceId") g), '[]'::jsonb)
    || coalesce((select jsonb_agg(jsonb_build_object('type', 'time', 'id', null, 'reference', x.value ->> 'description', 'currency', x.value ->> 'currency',
        'lines', 1, 'quantity', x.value ->> 'quantity', 'amount', round((x.value ->> 'quantity')::numeric * (x.value ->> 'unitAmount')::numeric)::bigint::text,
        'entryIds', x.value -> 'entryIds') order by x.ordinality)
      from jsonb_array_elements("better_supabase"."time_lines_for_invoice"(sources_ready_to_invoice.tenant, case when sources_ready_to_invoice.party is null then null else jsonb_build_object('subject', sources_ready_to_invoice.party) end, 'subject')) with ordinality x(value, ordinality)), '[]'::jsonb);
end;
$$;
