SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.cancel_purchase_order (
  purchase_order uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row record;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" as tenant, x."location_id" as location, x."status" as status,
    x."supplier_type" as supplier_type, x."supplier_id" as supplier_id, x."currency" as currency
  into v_row from "better_supabase"."purchase_orders" x where x."id" = cancel_purchase_order.purchase_order for update;
  if not found then
    raise exception 'purchase order not found' using errcode = 'P0002', hint = 'INVENTORY_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.purchase'), false)) then
    raise exception 'not allowed to change this inventory' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  if v_row.status not in ('draft', 'ordered', 'partially_received') then
    raise exception 'the purchase order can''t do this in its current status' using errcode = '55000', hint = 'INVENTORY_PURCHASE_ORDER_STATUS';
  end if;
  if v_row.status <> 'draft' then
    update "better_supabase"."stock_levels" x set "incoming" = greatest(x."incoming" - y.owed, 0), "updated_at" = now()
    from (select z."variant_id" as variant, sum(z."quantity_ordered" - z."quantity_canceled" - z."quantity_received") as owed
      from "better_supabase"."purchase_order_lines" z where z."purchase_order_id" = cancel_purchase_order.purchase_order group by z."variant_id") y
    where x."variant_id" = y.variant and x."location_id" = v_row.location;
  end if;
  update "better_supabase"."purchase_orders" x set "status" = 'cancelled', "updated_at" = now()
  where x."id" = cancel_purchase_order.purchase_order;
  perform "better_supabase".emit_event('purchase_order.cancelled', jsonb_build_object('organizationId', v_row.tenant, 'id', cancel_purchase_order.purchase_order, 'locationId', v_row.location, 'status', 'cancelled', 'supplierType', v_row.supplier_type, 'supplierId', v_row.supplier_id), 'purchase-orders/' || cancel_purchase_order.purchase_order::text, (v_row.tenant)::text, null, 'better-supabase/inventory');
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_inventory_level (
  level_id text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_row jsonb;
begin
  select jsonb_build_object(
      'id', x."variant_id"::text || ':' || x."location_id"::text,
      'variantId', x."variant_id",
      'locationId', x."location_id",
      'onHand', x."on_hand"::text,
      'allocated', x."reserved"::text,
      'available', x."available"::text,
      'incoming', x."incoming"::text,
      'reorderPoint', x."reorder_point"::text,
      'reorderQuantity', x."reorder_quantity"::text, 'maxLevel', x."max_level"::text,
    'supplierType', x."reorder_supplier_type", 'supplierId', x."reorder_supplier_id",
    'suggestedQuantity', (case when x."reorder_point" is not null and x."available" <= x."reorder_point"
      then case when x."max_level" is not null then greatest(x."max_level" - x."available" - x."incoming", 0) else x."reorder_quantity" end end)::text,
      'status', case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end) into v_row
  from "better_supabase"."stock_levels" x
  where x."variant_id"::text || ':' || x."location_id"::text = get_inventory_level.level_id;
  if v_row is null then
    raise exception 'no such stock level' using errcode = 'P0002', hint = 'INVENTORY_LEVEL_NOT_FOUND';
  end if;
  return v_row;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.inventory_levels (
  tenant      uuid,
  variant_ids uuid[] DEFAULT NULL::uuid[],
  location_id uuid   DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(jsonb_build_object(
    'variantId', y."variant_id",
    'locationId', y."location_id",
    'onHand', y."on_hand"::text,
    'allocated', y."reserved"::text,
    'available', y."available"::text,
    'incoming', y."incoming"::text,
    'reorderPoint', y."reorder_point"::text,
    'reorderQuantity', y."reorder_quantity"::text, 'maxLevel', y."max_level"::text,
    'supplierType', y."reorder_supplier_type", 'supplierId', y."reorder_supplier_id",
    'suggestedQuantity', (case when y."reorder_point" is not null and y."available" <= y."reorder_point"
      then case when y."max_level" is not null then greatest(y."max_level" - y."available" - y."incoming", 0) else y."reorder_quantity" end end)::text,
    'status', case
      when y."available" <= 0 then 'out'
      when y."reorder_point" is not null and y."available" <= y."reorder_point" then 'low'
      else 'in_stock'
    end
  )), '[]'::jsonb)
  from "better_supabase"."stock_levels" y
  where y."tenant_id" = inventory_levels.tenant
    and (inventory_levels.variant_ids is null or y."variant_id" = any (inventory_levels.variant_ids))
    and (inventory_levels.location_id is null or y."location_id" = inventory_levels.location_id)
$function$;

CREATE OR REPLACE FUNCTION better_supabase.inventory_overview (
  tenant      uuid,
  row_limit   integer DEFAULT 20,
  expiry_days integer DEFAULT 30
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_low jsonb;
  v_low_count integer;
  v_level_count integer;
  v_low_variants jsonb;
  v_low_variant_count integer;
  v_expiring jsonb;
begin
  select count(*)::integer into v_level_count
  from "better_supabase"."stock_levels" y where y."tenant_id" = inventory_overview.tenant;

  select count(*)::integer into v_low_count
  from "better_supabase"."stock_levels" y
  where y."tenant_id" = inventory_overview.tenant
    and y."reorder_point" is not null and y."available" <= y."reorder_point";

  select coalesce(jsonb_agg(jsonb_build_object(
      'variantId', x."variant_id", 'locationId', x."location_id",
      'onHand', x."on_hand"::text, 'available', x."available"::text,
      'reorderPoint', x."reorder_point"::text, 'reorderQuantity', x."reorder_quantity"::text, 'maxLevel', x."max_level"::text,
    'supplierType', x."reorder_supplier_type", 'supplierId', x."reorder_supplier_id",
    'suggestedQuantity', (case when x."reorder_point" is not null and x."available" <= x."reorder_point"
      then case when x."max_level" is not null then greatest(x."max_level" - x."available" - x."incoming", 0) else x."reorder_quantity" end end)::text)
    order by x."available" - x."reorder_point", x."variant_id", x."location_id"), '[]'::jsonb)
  into v_low
  from (
    select * from "better_supabase"."stock_levels" y
    where y."tenant_id" = inventory_overview.tenant
      and y."reorder_point" is not null and y."available" <= y."reorder_point"
    order by y."available" - y."reorder_point", y."variant_id", y."location_id"
    limit greatest(coalesce(inventory_overview.row_limit, 20), 0)
  ) x;

  v_low_variant_count := 0;
  v_low_variants := '[]'::jsonb;

  select coalesce(jsonb_agg(jsonb_build_object(
      'lotId', e ->> 'lotId', 'code', e ->> 'code', 'variantId', e ->> 'variantId',
      'locationId', e ->> 'locationId', 'expiresOn', e ->> 'expiresOn', 'onHand', e ->> 'onHand')), '[]'::jsonb)
  into v_expiring
  from jsonb_array_elements("better_supabase"."expiring_lots"(inventory_overview.tenant,
    current_date + greatest(coalesce(inventory_overview.expiry_days, 30), 0))) e;

  return jsonb_build_object('levelCount', v_level_count, 'lowStockCount', v_low_count,
    'lowStock', v_low, 'lowVariantCount', v_low_variant_count, 'lowVariants', v_low_variants,
    'expiring', v_expiring);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.page_inventory_levels (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_inventory_levels.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_offset integer := greatest(coalesce((v_filters ->> 'offset')::integer, 0), 0);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'after' and v_filters ? 'offset' then
    raise exception 'after and offset are two ways to page; pass one' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'locationId') then
      raise exception 'facet is one of status, locationId' using errcode = '22023', hint = 'INVENTORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text when 'locationId' then (x."location_id"::text)::text end) as v
      from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('available', 'onHand', 'variantId') then
    raise exception 'sort is one of available, onHand, variantId' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
      'id', x."variant_id"::text || ':' || x."location_id"::text,
      'variantId', x."variant_id",
      'locationId', x."location_id",
      'onHand', x."on_hand"::text,
      'allocated', x."reserved"::text,
      'available', x."available"::text,
      'incoming', x."incoming"::text,
      'reorderPoint', x."reorder_point"::text,
      'reorderQuantity', x."reorder_quantity"::text, 'maxLevel', x."max_level"::text,
    'supplierType', x."reorder_supplier_type", 'supplierId', x."reorder_supplier_id",
    'suggestedQuantity', (case when x."reorder_point" is not null and x."available" <= x."reorder_point"
      then case when x."max_level" is not null then greatest(x."max_level" - x."available" - x."incoming", 0) else x."reorder_quantity" end end)::text,
      'status', case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end) as j, jsonb_build_array((x."available")::text, ((x."variant_id"::text || ':' || x."location_id"::text))::text) as k
    from (
      select * from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
        and (v_after is null or (x."available", (x."variant_id"::text || ':' || x."location_id"::text)) > ((v_after ->> 0)::numeric, (v_after ->> 1)::text))
      order by x."available" asc, (x."variant_id"::text || ':' || x."location_id"::text) asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
      'id', x."variant_id"::text || ':' || x."location_id"::text,
      'variantId', x."variant_id",
      'locationId', x."location_id",
      'onHand', x."on_hand"::text,
      'allocated', x."reserved"::text,
      'available', x."available"::text,
      'incoming', x."incoming"::text,
      'reorderPoint', x."reorder_point"::text,
      'reorderQuantity', x."reorder_quantity"::text, 'maxLevel', x."max_level"::text,
    'supplierType', x."reorder_supplier_type", 'supplierId', x."reorder_supplier_id",
    'suggestedQuantity', (case when x."reorder_point" is not null and x."available" <= x."reorder_point"
      then case when x."max_level" is not null then greatest(x."max_level" - x."available" - x."incoming", 0) else x."reorder_quantity" end end)::text,
      'status', case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end) as j, jsonb_build_array((x."available")::text, ((x."variant_id"::text || ':' || x."location_id"::text))::text) as k
    from (
      select * from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
        and (v_after is null or (x."available" <= (v_after ->> 0)::numeric and ((x."available" < (v_after ->> 0)::numeric) or (x."available" = (v_after ->> 0)::numeric and (x."variant_id"::text || ':' || x."location_id"::text) > (v_after ->> 1)::text))))
      order by x."available" desc, (x."variant_id"::text || ':' || x."location_id"::text) asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'available' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
      'id', x."variant_id"::text || ':' || x."location_id"::text,
      'variantId', x."variant_id",
      'locationId', x."location_id",
      'onHand', x."on_hand"::text,
      'allocated', x."reserved"::text,
      'available', x."available"::text,
      'incoming', x."incoming"::text,
      'reorderPoint', x."reorder_point"::text,
      'reorderQuantity', x."reorder_quantity"::text, 'maxLevel', x."max_level"::text,
    'supplierType', x."reorder_supplier_type", 'supplierId', x."reorder_supplier_id",
    'suggestedQuantity', (case when x."reorder_point" is not null and x."available" <= x."reorder_point"
      then case when x."max_level" is not null then greatest(x."max_level" - x."available" - x."incoming", 0) else x."reorder_quantity" end end)::text,
      'status', case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end) as j, jsonb_build_array((x."available")::text, ((x."variant_id"::text || ':' || x."location_id"::text))::text) as k
    from (
      select * from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
        and (v_after is null or (x."available", (x."variant_id"::text || ':' || x."location_id"::text)) > ((v_after ->> 0)::numeric, (v_after ->> 1)::text))
      order by x."available" asc, (x."variant_id"::text || ':' || x."location_id"::text) asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'available' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
      'id', x."variant_id"::text || ':' || x."location_id"::text,
      'variantId', x."variant_id",
      'locationId', x."location_id",
      'onHand', x."on_hand"::text,
      'allocated', x."reserved"::text,
      'available', x."available"::text,
      'incoming', x."incoming"::text,
      'reorderPoint', x."reorder_point"::text,
      'reorderQuantity', x."reorder_quantity"::text, 'maxLevel', x."max_level"::text,
    'supplierType', x."reorder_supplier_type", 'supplierId', x."reorder_supplier_id",
    'suggestedQuantity', (case when x."reorder_point" is not null and x."available" <= x."reorder_point"
      then case when x."max_level" is not null then greatest(x."max_level" - x."available" - x."incoming", 0) else x."reorder_quantity" end end)::text,
      'status', case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end) as j, jsonb_build_array((x."available")::text, ((x."variant_id"::text || ':' || x."location_id"::text))::text) as k
    from (
      select * from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
        and (v_after is null or (x."available" <= (v_after ->> 0)::numeric and ((x."available" < (v_after ->> 0)::numeric) or (x."available" = (v_after ->> 0)::numeric and (x."variant_id"::text || ':' || x."location_id"::text) > (v_after ->> 1)::text))))
      order by x."available" desc, (x."variant_id"::text || ':' || x."location_id"::text) asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'onHand' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
      'id', x."variant_id"::text || ':' || x."location_id"::text,
      'variantId', x."variant_id",
      'locationId', x."location_id",
      'onHand', x."on_hand"::text,
      'allocated', x."reserved"::text,
      'available', x."available"::text,
      'incoming', x."incoming"::text,
      'reorderPoint', x."reorder_point"::text,
      'reorderQuantity', x."reorder_quantity"::text, 'maxLevel', x."max_level"::text,
    'supplierType', x."reorder_supplier_type", 'supplierId', x."reorder_supplier_id",
    'suggestedQuantity', (case when x."reorder_point" is not null and x."available" <= x."reorder_point"
      then case when x."max_level" is not null then greatest(x."max_level" - x."available" - x."incoming", 0) else x."reorder_quantity" end end)::text,
      'status', case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end) as j, jsonb_build_array((x."on_hand")::text, ((x."variant_id"::text || ':' || x."location_id"::text))::text) as k
    from (
      select * from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
        and (v_after is null or (x."on_hand", (x."variant_id"::text || ':' || x."location_id"::text)) > ((v_after ->> 0)::numeric, (v_after ->> 1)::text))
      order by x."on_hand" asc, (x."variant_id"::text || ':' || x."location_id"::text) asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'onHand' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
      'id', x."variant_id"::text || ':' || x."location_id"::text,
      'variantId', x."variant_id",
      'locationId', x."location_id",
      'onHand', x."on_hand"::text,
      'allocated', x."reserved"::text,
      'available', x."available"::text,
      'incoming', x."incoming"::text,
      'reorderPoint', x."reorder_point"::text,
      'reorderQuantity', x."reorder_quantity"::text, 'maxLevel', x."max_level"::text,
    'supplierType', x."reorder_supplier_type", 'supplierId', x."reorder_supplier_id",
    'suggestedQuantity', (case when x."reorder_point" is not null and x."available" <= x."reorder_point"
      then case when x."max_level" is not null then greatest(x."max_level" - x."available" - x."incoming", 0) else x."reorder_quantity" end end)::text,
      'status', case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end) as j, jsonb_build_array((x."on_hand")::text, ((x."variant_id"::text || ':' || x."location_id"::text))::text) as k
    from (
      select * from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
        and (v_after is null or (x."on_hand" <= (v_after ->> 0)::numeric and ((x."on_hand" < (v_after ->> 0)::numeric) or (x."on_hand" = (v_after ->> 0)::numeric and (x."variant_id"::text || ':' || x."location_id"::text) > (v_after ->> 1)::text))))
      order by x."on_hand" desc, (x."variant_id"::text || ':' || x."location_id"::text) asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'variantId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
      'id', x."variant_id"::text || ':' || x."location_id"::text,
      'variantId', x."variant_id",
      'locationId', x."location_id",
      'onHand', x."on_hand"::text,
      'allocated', x."reserved"::text,
      'available', x."available"::text,
      'incoming', x."incoming"::text,
      'reorderPoint', x."reorder_point"::text,
      'reorderQuantity', x."reorder_quantity"::text, 'maxLevel', x."max_level"::text,
    'supplierType', x."reorder_supplier_type", 'supplierId', x."reorder_supplier_id",
    'suggestedQuantity', (case when x."reorder_point" is not null and x."available" <= x."reorder_point"
      then case when x."max_level" is not null then greatest(x."max_level" - x."available" - x."incoming", 0) else x."reorder_quantity" end end)::text,
      'status', case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end) as j, jsonb_build_array((x."variant_id"::text)::text, ((x."variant_id"::text || ':' || x."location_id"::text))::text) as k
    from (
      select * from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
        and (v_after is null or (x."variant_id"::text, (x."variant_id"::text || ':' || x."location_id"::text)) > ((v_after ->> 0)::text, (v_after ->> 1)::text))
      order by x."variant_id"::text asc, (x."variant_id"::text || ':' || x."location_id"::text) asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'variantId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
      'id', x."variant_id"::text || ':' || x."location_id"::text,
      'variantId', x."variant_id",
      'locationId', x."location_id",
      'onHand', x."on_hand"::text,
      'allocated', x."reserved"::text,
      'available', x."available"::text,
      'incoming', x."incoming"::text,
      'reorderPoint', x."reorder_point"::text,
      'reorderQuantity', x."reorder_quantity"::text, 'maxLevel', x."max_level"::text,
    'supplierType', x."reorder_supplier_type", 'supplierId', x."reorder_supplier_id",
    'suggestedQuantity', (case when x."reorder_point" is not null and x."available" <= x."reorder_point"
      then case when x."max_level" is not null then greatest(x."max_level" - x."available" - x."incoming", 0) else x."reorder_quantity" end end)::text,
      'status', case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end) as j, jsonb_build_array((x."variant_id"::text)::text, ((x."variant_id"::text || ':' || x."location_id"::text))::text) as k
    from (
      select * from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
        and (v_after is null or (x."variant_id"::text <= (v_after ->> 0)::text and ((x."variant_id"::text < (v_after ->> 0)::text) or (x."variant_id"::text = (v_after ->> 0)::text and (x."variant_id"::text || ':' || x."location_id"::text) > (v_after ->> 1)::text))))
      order by x."variant_id"::text desc, (x."variant_id"::text || ':' || x."location_id"::text) asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."stock_levels" x
      where x."tenant_id" = page_inventory_levels.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (case when x."available" <= 0 then 'out' when x."reorder_point" is not null and x."available" <= x."reorder_point" then 'low' else 'in_stock' end)::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'variantId' is not null and jsonb_typeof(v_filters -> 'variantId') <> 'null' and not (jsonb_typeof(v_filters -> 'variantId') = 'array' and jsonb_array_length(v_filters -> 'variantId') = 0)) or x."variant_id" = any((case when jsonb_typeof(v_filters -> 'variantId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'variantId')) else array[v_filters ->> 'variantId'] end)::uuid[]))
        and (not (v_filters -> 'locationId' is not null and jsonb_typeof(v_filters -> 'locationId') <> 'null' and not (jsonb_typeof(v_filters -> 'locationId') = 'array' and jsonb_array_length(v_filters -> 'locationId') = 0)) or x."location_id" = any((case when jsonb_typeof(v_filters -> 'locationId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locationId')) else array[v_filters ->> 'locationId'] end)::uuid[]))
        and (v_search is null or x."variant_id"::text ilike v_search or x."location_id"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.page_stock_variants (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_stock_variants.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_offset integer := greatest(coalesce((v_filters ->> 'offset')::integer, 0), 0);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'after' and v_filters ? 'offset' then
    raise exception 'after and offset are two ways to page; pass one' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."product_variants" x
      where x."tenant_id" = page_stock_variants.tenant
        and (not (v_filters -> 'productId' is not null and jsonb_typeof(v_filters -> 'productId') <> 'null' and not (jsonb_typeof(v_filters -> 'productId') = 'array' and jsonb_array_length(v_filters -> 'productId') = 0)) or x."product_id" = any((case when jsonb_typeof(v_filters -> 'productId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'productId')) else array[v_filters ->> 'productId'] end)::uuid[]))
        and (v_search is null or x."sku" ilike v_search or coalesce(x."title", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('sku', 'title') then
    raise exception 'sort is one of sku, title' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'productId', x."product_id", 'sku', x."sku", 'title', x."title") || (
      select jsonb_build_object('onHand', t.on_hand::text, 'allocated', t.allocated::text,
        'available', t.available::text, 'incoming', t.incoming::text, 'reorderPoint', null, 'reorderQuantity', null, 'maxLevel', null,
    'supplierType', null, 'supplierId', null, 'suggestedQuantity', null,
    'status', case when t.available <= 0 then 'out' else 'in_stock' end)
      from (select coalesce(sum(s."on_hand"), 0) as on_hand, coalesce(sum(s."reserved"), 0) as allocated,
        coalesce(sum(s."available"), 0) as available, coalesce(sum(s."incoming"), 0) as incoming
        from "better_supabase"."stock_levels" s where s."tenant_id" = x."tenant_id" and s."variant_id" = x."id") t) as j, jsonb_build_array((x."sku")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."product_variants" x
      where x."tenant_id" = page_stock_variants.tenant
        and (not (v_filters -> 'productId' is not null and jsonb_typeof(v_filters -> 'productId') <> 'null' and not (jsonb_typeof(v_filters -> 'productId') = 'array' and jsonb_array_length(v_filters -> 'productId') = 0)) or x."product_id" = any((case when jsonb_typeof(v_filters -> 'productId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'productId')) else array[v_filters ->> 'productId'] end)::uuid[]))
        and (v_search is null or x."sku" ilike v_search or coalesce(x."title", '') ilike v_search)
        and (v_after is null or (x."sku", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."sku" asc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'productId', x."product_id", 'sku', x."sku", 'title', x."title") || (
      select jsonb_build_object('onHand', t.on_hand::text, 'allocated', t.allocated::text,
        'available', t.available::text, 'incoming', t.incoming::text, 'reorderPoint', null, 'reorderQuantity', null, 'maxLevel', null,
    'supplierType', null, 'supplierId', null, 'suggestedQuantity', null,
    'status', case when t.available <= 0 then 'out' else 'in_stock' end)
      from (select coalesce(sum(s."on_hand"), 0) as on_hand, coalesce(sum(s."reserved"), 0) as allocated,
        coalesce(sum(s."available"), 0) as available, coalesce(sum(s."incoming"), 0) as incoming
        from "better_supabase"."stock_levels" s where s."tenant_id" = x."tenant_id" and s."variant_id" = x."id") t) as j, jsonb_build_array((x."sku")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."product_variants" x
      where x."tenant_id" = page_stock_variants.tenant
        and (not (v_filters -> 'productId' is not null and jsonb_typeof(v_filters -> 'productId') <> 'null' and not (jsonb_typeof(v_filters -> 'productId') = 'array' and jsonb_array_length(v_filters -> 'productId') = 0)) or x."product_id" = any((case when jsonb_typeof(v_filters -> 'productId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'productId')) else array[v_filters ->> 'productId'] end)::uuid[]))
        and (v_search is null or x."sku" ilike v_search or coalesce(x."title", '') ilike v_search)
        and (v_after is null or (x."sku" <= (v_after ->> 0)::text and ((x."sku" < (v_after ->> 0)::text) or (x."sku" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."sku" desc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'sku' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'productId', x."product_id", 'sku', x."sku", 'title', x."title") || (
      select jsonb_build_object('onHand', t.on_hand::text, 'allocated', t.allocated::text,
        'available', t.available::text, 'incoming', t.incoming::text, 'reorderPoint', null, 'reorderQuantity', null, 'maxLevel', null,
    'supplierType', null, 'supplierId', null, 'suggestedQuantity', null,
    'status', case when t.available <= 0 then 'out' else 'in_stock' end)
      from (select coalesce(sum(s."on_hand"), 0) as on_hand, coalesce(sum(s."reserved"), 0) as allocated,
        coalesce(sum(s."available"), 0) as available, coalesce(sum(s."incoming"), 0) as incoming
        from "better_supabase"."stock_levels" s where s."tenant_id" = x."tenant_id" and s."variant_id" = x."id") t) as j, jsonb_build_array((x."sku")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."product_variants" x
      where x."tenant_id" = page_stock_variants.tenant
        and (not (v_filters -> 'productId' is not null and jsonb_typeof(v_filters -> 'productId') <> 'null' and not (jsonb_typeof(v_filters -> 'productId') = 'array' and jsonb_array_length(v_filters -> 'productId') = 0)) or x."product_id" = any((case when jsonb_typeof(v_filters -> 'productId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'productId')) else array[v_filters ->> 'productId'] end)::uuid[]))
        and (v_search is null or x."sku" ilike v_search or coalesce(x."title", '') ilike v_search)
        and (v_after is null or (x."sku", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."sku" asc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'sku' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'productId', x."product_id", 'sku', x."sku", 'title', x."title") || (
      select jsonb_build_object('onHand', t.on_hand::text, 'allocated', t.allocated::text,
        'available', t.available::text, 'incoming', t.incoming::text, 'reorderPoint', null, 'reorderQuantity', null, 'maxLevel', null,
    'supplierType', null, 'supplierId', null, 'suggestedQuantity', null,
    'status', case when t.available <= 0 then 'out' else 'in_stock' end)
      from (select coalesce(sum(s."on_hand"), 0) as on_hand, coalesce(sum(s."reserved"), 0) as allocated,
        coalesce(sum(s."available"), 0) as available, coalesce(sum(s."incoming"), 0) as incoming
        from "better_supabase"."stock_levels" s where s."tenant_id" = x."tenant_id" and s."variant_id" = x."id") t) as j, jsonb_build_array((x."sku")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."product_variants" x
      where x."tenant_id" = page_stock_variants.tenant
        and (not (v_filters -> 'productId' is not null and jsonb_typeof(v_filters -> 'productId') <> 'null' and not (jsonb_typeof(v_filters -> 'productId') = 'array' and jsonb_array_length(v_filters -> 'productId') = 0)) or x."product_id" = any((case when jsonb_typeof(v_filters -> 'productId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'productId')) else array[v_filters ->> 'productId'] end)::uuid[]))
        and (v_search is null or x."sku" ilike v_search or coalesce(x."title", '') ilike v_search)
        and (v_after is null or (x."sku" <= (v_after ->> 0)::text and ((x."sku" < (v_after ->> 0)::text) or (x."sku" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."sku" desc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'productId', x."product_id", 'sku', x."sku", 'title', x."title") || (
      select jsonb_build_object('onHand', t.on_hand::text, 'allocated', t.allocated::text,
        'available', t.available::text, 'incoming', t.incoming::text, 'reorderPoint', null, 'reorderQuantity', null, 'maxLevel', null,
    'supplierType', null, 'supplierId', null, 'suggestedQuantity', null,
    'status', case when t.available <= 0 then 'out' else 'in_stock' end)
      from (select coalesce(sum(s."on_hand"), 0) as on_hand, coalesce(sum(s."reserved"), 0) as allocated,
        coalesce(sum(s."available"), 0) as available, coalesce(sum(s."incoming"), 0) as incoming
        from "better_supabase"."stock_levels" s where s."tenant_id" = x."tenant_id" and s."variant_id" = x."id") t) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."product_variants" x
      where x."tenant_id" = page_stock_variants.tenant
        and (not (v_filters -> 'productId' is not null and jsonb_typeof(v_filters -> 'productId') <> 'null' and not (jsonb_typeof(v_filters -> 'productId') = 'array' and jsonb_array_length(v_filters -> 'productId') = 0)) or x."product_id" = any((case when jsonb_typeof(v_filters -> 'productId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'productId')) else array[v_filters ->> 'productId'] end)::uuid[]))
        and (v_search is null or x."sku" ilike v_search or coalesce(x."title", '') ilike v_search)
        and (v_after is null or (x."title", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."title" asc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'INVENTORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'productId', x."product_id", 'sku', x."sku", 'title', x."title") || (
      select jsonb_build_object('onHand', t.on_hand::text, 'allocated', t.allocated::text,
        'available', t.available::text, 'incoming', t.incoming::text, 'reorderPoint', null, 'reorderQuantity', null, 'maxLevel', null,
    'supplierType', null, 'supplierId', null, 'suggestedQuantity', null,
    'status', case when t.available <= 0 then 'out' else 'in_stock' end)
      from (select coalesce(sum(s."on_hand"), 0) as on_hand, coalesce(sum(s."reserved"), 0) as allocated,
        coalesce(sum(s."available"), 0) as available, coalesce(sum(s."incoming"), 0) as incoming
        from "better_supabase"."stock_levels" s where s."tenant_id" = x."tenant_id" and s."variant_id" = x."id") t) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."product_variants" x
      where x."tenant_id" = page_stock_variants.tenant
        and (not (v_filters -> 'productId' is not null and jsonb_typeof(v_filters -> 'productId') <> 'null' and not (jsonb_typeof(v_filters -> 'productId') = 'array' and jsonb_array_length(v_filters -> 'productId') = 0)) or x."product_id" = any((case when jsonb_typeof(v_filters -> 'productId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'productId')) else array[v_filters ->> 'productId'] end)::uuid[]))
        and (v_search is null or x."sku" ilike v_search or coalesce(x."title", '') ilike v_search)
        and (v_after is null or (x."title" <= (v_after ->> 0)::text and ((x."title" < (v_after ->> 0)::text) or (x."title" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."title" desc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."product_variants" x
      where x."tenant_id" = page_stock_variants.tenant
        and (not (v_filters -> 'productId' is not null and jsonb_typeof(v_filters -> 'productId') <> 'null' and not (jsonb_typeof(v_filters -> 'productId') = 'array' and jsonb_array_length(v_filters -> 'productId') = 0)) or x."product_id" = any((case when jsonb_typeof(v_filters -> 'productId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'productId')) else array[v_filters ->> 'productId'] end)::uuid[]))
        and (v_search is null or x."sku" ilike v_search or coalesce(x."title", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.place_purchase_order (
  purchase_order uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row record;
  v_number text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" as tenant, x."location_id" as location, x."status" as status,
    x."supplier_type" as supplier_type, x."supplier_id" as supplier_id, x."currency" as currency
  into v_row from "better_supabase"."purchase_orders" x where x."id" = place_purchase_order.purchase_order for update;
  if not found then
    raise exception 'purchase order not found' using errcode = 'P0002', hint = 'INVENTORY_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.purchase'), false)) then
    raise exception 'not allowed to change this inventory' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  if v_row.status <> 'draft' then
    raise exception 'the purchase order can''t do this in its current status' using errcode = '55000', hint = 'INVENTORY_PURCHASE_ORDER_STATUS';
  end if;
  if v_row.supplier_id is not null and exists (select 1 from (select p."supplier_status" from "better_supabase"."companies" p where p."id"::text = v_row.supplier_id and p."tenant_id" = v_row.tenant and p."merged_into" is null union all select p."supplier_status" from "better_supabase"."people" p where p."id"::text = v_row.supplier_id and p."tenant_id" = v_row.tenant and p."merged_into" is null) s(status) where s.status = 'blocked') then
    raise exception 'the supplier is blocked and can''t get a purchase order' using errcode = '55000', hint = 'PURCHASE_ORDER_SUPPLIER_BLOCKED';
  end if;
  select x."number" into v_number from "better_supabase"."purchase_orders" x where x."id" = place_purchase_order.purchase_order;
  if v_number is null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_row.tenant::text || ':inventory:purchase_order', 0));
    select (coalesce(max(case when y."number" ~ '^[0-9]{1,15}$' then y."number"::bigint end), 0) + 1)::text into v_number
    from "better_supabase"."purchase_orders" y where y."tenant_id" = v_row.tenant;
  end if;
  insert into "better_supabase"."stock_levels" as x ("tenant_id", "variant_id", "location_id", "incoming")
  select v_row.tenant, y."variant_id", v_row.location, sum(y."quantity_ordered")
  from "better_supabase"."purchase_order_lines" y where y."purchase_order_id" = place_purchase_order.purchase_order
  group by y."variant_id"
  on conflict ("variant_id", "location_id") do update
    set "incoming" = x."incoming" + excluded."incoming", "updated_at" = now();
  update "better_supabase"."purchase_orders" x set "status" = 'ordered', "placed_at" = now(), "number" = v_number, "updated_at" = now()
  where x."id" = place_purchase_order.purchase_order;
  perform "better_supabase".emit_event('purchase_order.placed', jsonb_build_object('organizationId', v_row.tenant, 'id', place_purchase_order.purchase_order, 'locationId', v_row.location, 'status', 'ordered', 'supplierType', v_row.supplier_type, 'supplierId', v_row.supplier_id), 'purchase-orders/' || place_purchase_order.purchase_order::text, (v_row.tenant)::text, null, 'better-supabase/inventory');
  return true;
end;
$function$;
