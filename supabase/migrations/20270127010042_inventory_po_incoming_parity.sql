SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.available_to_promise (
  tenant   uuid,
  variant  uuid,
  location uuid DEFAULT NULL::uuid,
  until    date DEFAULT NULL::date
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_on_hand numeric := 0;
  v_buckets jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', available_to_promise.tenant, 'inventory.read'), false)) then
    raise exception 'not allowed to read inventory' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  select coalesce(sum(x."on_hand" - x."reserved"), 0)
    into v_on_hand
    from "better_supabase"."stock_levels" x
    where x."tenant_id" = available_to_promise.tenant
      and x."variant_id" = available_to_promise.variant
      and (available_to_promise.location is null or x."location_id" = available_to_promise.location);
  
  with raw_events as (
      select coalesce(l."expected_at"::date, o."expected_at"::date, current_date) as bucket_date,
        greatest(l."quantity_ordered" - l."quantity_canceled" - l."quantity_received", 0) as incoming,
        0::numeric as demand
      from "better_supabase"."purchase_order_lines" l
      join "better_supabase"."purchase_orders" o on o."id" = l."purchase_order_id"
      where o."tenant_id" = available_to_promise.tenant
        and l."variant_id" = available_to_promise.variant
        and o."status" in ('ordered', 'partially_received')
        and greatest(l."quantity_ordered" - l."quantity_canceled" - l."quantity_received", 0) > 0
        and (available_to_promise.location is null or o."location_id" = available_to_promise.location)
      union all
      select coalesce(a."due_at"::date, current_date) as bucket_date,
        0::numeric as incoming,
        greatest(a."quantity" - a."fulfilled", 0) as demand
      from "better_supabase"."stock_allocations" a
      where a."tenant_id" = available_to_promise.tenant
        and a."variant_id" = available_to_promise.variant
        and a."status" = 'open'
        and (available_to_promise.location is null or a."location_id" = available_to_promise.location)
  ),
  daily as (
    select bucket_date, sum(incoming) as incoming, sum(demand) as demand
    from raw_events
    where available_to_promise.until is null or bucket_date <= available_to_promise.until
    group by bucket_date
  ),
  running as (
    select bucket_date, incoming, demand,
      v_on_hand + sum(incoming - demand) over (order by bucket_date) as available
    from daily
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'date', bucket_date,
    'incoming', incoming,
    'demand', demand,
    'available', available
  ) order by bucket_date), '[]'::jsonb)
  into v_buckets
  from running;
  return jsonb_build_object('onHand', v_on_hand, 'buckets', v_buckets);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.reconcile_incoming (
  tenant  uuid,
  variant uuid DEFAULT NULL::uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_updated integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', reconcile_incoming.tenant, 'inventory.manage'), false)) then
    raise exception 'not allowed to reconcile incoming stock' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  with open_lines as (
    select l."variant_id" as variant_id,
      o."location_id" as location_id,
      sum(greatest(l."quantity_ordered" - l."quantity_canceled" - l."quantity_received", 0)) as qty
    from "better_supabase"."purchase_order_lines" l
    join "better_supabase"."purchase_orders" o on o."id" = l."purchase_order_id"
    where o."tenant_id" = reconcile_incoming.tenant
      and o."status" in ('ordered', 'partially_received')
      and (reconcile_incoming.variant is null or l."variant_id" = reconcile_incoming.variant)
      and o."location_id" is not null
    group by l."variant_id", o."location_id"
  ), expected as (
    select open_lines.variant_id, open_lines.location_id, open_lines.qty
    from open_lines
    where open_lines.qty > 0
    union all
    select x."variant_id", x."location_id", 0::numeric
    from "better_supabase"."stock_levels" x
    where x."tenant_id" = reconcile_incoming.tenant
      and (reconcile_incoming.variant is null or x."variant_id" = reconcile_incoming.variant)
      and x."incoming" <> 0
      and not exists (
        select 1
        from open_lines
        where open_lines.variant_id = x."variant_id"
          and open_lines.location_id = x."location_id"
          and open_lines.qty > 0
      )
  )
  insert into "better_supabase"."stock_levels" as x ("tenant_id", "variant_id", "location_id", "incoming")
  select reconcile_incoming.tenant, expected.variant_id, expected.location_id, expected.qty
  from expected
  order by expected.variant_id, expected.location_id
  on conflict ("variant_id", "location_id") do update
    set "incoming" = excluded."incoming",
        "updated_at" = now()
    where x."tenant_id" = reconcile_incoming.tenant
      and x."incoming" is distinct from excluded."incoming";
  get diagnostics v_updated = row_count;
  return v_updated;
end;
$function$;
