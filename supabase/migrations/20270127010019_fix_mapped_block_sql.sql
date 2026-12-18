-- max_level goes from numeric(18, 6) to numeric(20, 6): a wider precision at the same scale is binary coercible, so Postgres skips the table rewrite.
-- squawk-ignore-file changing-column-type

SET local check_function_bodies = off;

ALTER TABLE "better_supabase"."stock_levels"
  ALTER COLUMN "max_level" TYPE numeric(20,6) USING "max_level"::numeric(20,6);

CREATE OR REPLACE FUNCTION better_supabase.add_maintenance_request_blocker (
  task         uuid,
  kind         text,
  subject_type text,
  subject_id   text,
  note         text DEFAULT NULL::text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_title text;
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id", x."title" into v_tenant, v_title from "better_supabase"."maintenance_requests" x where x."id" = add_maintenance_request_blocker.task for update;
  if not found then
    raise exception 'task not found' using errcode = 'P0002', hint = 'TASKS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'facilities.read'), false)) then
    raise exception 'task not found' using errcode = 'P0002', hint = 'TASKS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'facilities.write'), false)) then
    raise exception 'not allowed to block tasks' using errcode = '42501', hint = 'TASK_FORBIDDEN';
  end if;
  select id into v_id
    from "better_supabase"."maintenance_request_blockers"
    where "maintenance_request_id" = add_maintenance_request_blocker.task
      and kind = add_maintenance_request_blocker.kind
      and subject_type = add_maintenance_request_blocker.subject_type
      and subject_id = add_maintenance_request_blocker.subject_id
      and released_at is null;
  if found then
    return v_id;
  end if;
  insert into "better_supabase"."maintenance_request_blockers" (tenant_id, "maintenance_request_id", kind, subject_type, subject_id, note)
  values (v_tenant, add_maintenance_request_blocker.task, add_maintenance_request_blocker.kind, add_maintenance_request_blocker.subject_type, add_maintenance_request_blocker.subject_id, add_maintenance_request_blocker.note)
  returning id into v_id;
  
  perform "better_supabase".emit_event('maintenance_request.blocker_added', jsonb_build_object('organizationId', v_tenant, 'maintenanceRequestId', add_maintenance_request_blocker.task, 'title', v_title, 'actorId', auth.uid(), 'actorKind', 'user', 'actorName', null, 'blockerId', v_id, 'kind', add_maintenance_request_blocker.kind, 'subjectType', add_maintenance_request_blocker.subject_type, 'subjectId', add_maintenance_request_blocker.subject_id), 'maintenance_requests/' || add_maintenance_request_blocker.task::text, (v_tenant)::text, 'task.blocker_added:' || v_id::text, 'better-supabase/facilities');
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.add_serial_cost (
  serial_id       uuid,
  amount          bigint,
  reason          text,
  idempotency_key text                     DEFAULT NULL::text,
  effective_at    timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row record;
  v_result jsonb;
  v_fp text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."id" as id, x."tenant_id" as tenant, x."variant_id" as variant, coalesce(x."unit_cost", 0) as unit_cost
    into v_row
    from "better_supabase"."stock_serials" x
    where x."id" = add_serial_cost.serial_id
    for update;
  if not found then
    raise exception 'serial not found' using errcode = 'P0002', hint = 'INVENTORY_SERIAL_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.read'), false)) then
    raise exception 'serial not found' using errcode = 'P0002', hint = 'INVENTORY_SERIAL_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row.tenant, 'inventory.manage'), false)) then
    raise exception 'not allowed to adjust serial cost' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  v_fp := md5(coalesce(add_serial_cost.serial_id::text, '') || '|' || coalesce(add_serial_cost.amount::text, '') || '|' || coalesce(add_serial_cost.reason, ''));
  
  if add_serial_cost.idempotency_key is not null then
    perform pg_advisory_xact_lock(hashtext('stock_req:' || v_row.tenant::text || ':' || add_serial_cost.idempotency_key));
    declare
      v_req record;
    begin
      select q.fn_name, q.fingerprint, q.result into v_req
        from "better_supabase"."stock_requests" q
        where q.tenant_id = v_row.tenant and q.request_key = add_serial_cost.idempotency_key;
      if found then
        if v_req.fn_name <> 'add_serial_cost' or v_req.fingerprint <> v_fp then
          raise exception 'idempotency key was already used with different arguments' using errcode = '23505', hint = 'STOCK_REQUEST_REUSED';
        end if;
        return v_req.result;
      end if;
    end;
  end if;
  
  if not "better_supabase"."period_is_open"(v_row.tenant, 'inventory', (coalesce(add_serial_cost.effective_at, now()) at time zone 'UTC')::date) then
    raise exception 'the inventory period for effective_at is closed' using errcode = '55000', hint = 'STOCK_PERIOD_CLOSED';
  end if;
  update "better_supabase"."stock_serials" set "unit_cost" = coalesce("unit_cost", 0) + add_serial_cost.amount where "id" = v_row.id;
  v_result := jsonb_build_object(
    'serialId', v_row.id,
    'amount', add_serial_cost.amount,
    'unitCost', v_row.unit_cost + add_serial_cost.amount,
    'reason', add_serial_cost.reason
  );
  
  if add_serial_cost.idempotency_key is not null then
    insert into "better_supabase"."stock_requests" (tenant_id, request_key, fn_name, fingerprint, result)
    values (v_row.tenant, add_serial_cost.idempotency_key, 'add_serial_cost', v_fp, v_result)
    on conflict (tenant_id, request_key) do nothing;
  end if;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.add_work_item_blocker (
  task         uuid,
  kind         text,
  subject_type text,
  subject_id   text,
  note         text DEFAULT NULL::text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_title text;
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id", x."title" into v_tenant, v_title from "better_supabase"."work_items" x where x."id" = add_work_item_blocker.task for update;
  if not found then
    raise exception 'task not found' using errcode = 'P0002', hint = 'TASKS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'tasks.read'), false)) then
    raise exception 'task not found' using errcode = 'P0002', hint = 'TASKS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'tasks.write'), false)) then
    raise exception 'not allowed to block tasks' using errcode = '42501', hint = 'TASK_FORBIDDEN';
  end if;
  select id into v_id
    from "better_supabase"."work_item_blockers"
    where "work_item_id" = add_work_item_blocker.task
      and kind = add_work_item_blocker.kind
      and subject_type = add_work_item_blocker.subject_type
      and subject_id = add_work_item_blocker.subject_id
      and released_at is null;
  if found then
    return v_id;
  end if;
  insert into "better_supabase"."work_item_blockers" (tenant_id, "work_item_id", kind, subject_type, subject_id, note)
  values (v_tenant, add_work_item_blocker.task, add_work_item_blocker.kind, add_work_item_blocker.subject_type, add_work_item_blocker.subject_id, add_work_item_blocker.note)
  returning id into v_id;
  
  perform "better_supabase".emit_event('work_item.blocker_added', jsonb_build_object('organizationId', v_tenant, 'workItemId', add_work_item_blocker.task, 'title', v_title, 'actorId', auth.uid(), 'actorKind', 'user', 'actorName', null, 'blockerId', v_id, 'kind', add_work_item_blocker.kind, 'subjectType', add_work_item_blocker.subject_type, 'subjectId', add_work_item_blocker.subject_id), 'work_items/' || add_work_item_blocker.task::text, (v_tenant)::text, 'task.blocker_added:' || v_id::text, 'better-supabase/tasks');
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.adjust_stock (
  variant         uuid,
  location        uuid,
  quantity        numeric,
  reason          text,
  note            text,
  detail          jsonb                    DEFAULT NULL::jsonb,
  idempotency_key text                     DEFAULT NULL::text,
  effective_at    timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
  v_active boolean;
  v_movement uuid;
  v_on_hand numeric;
  v_available numeric;
  v_fp text;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id", x."active" into v_tenant, v_active from "better_supabase"."inventory_locations" x where x."id" = adjust_stock.location;
  if v_tenant is null then
    raise exception 'location not found' using errcode = 'P0002', hint = 'INVENTORY_LOCATION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'inventory.read'), false)) then
    raise exception 'location not found' using errcode = 'P0002', hint = 'INVENTORY_LOCATION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'inventory.manage'), false)) then
    raise exception 'not allowed to change this inventory' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."product_variants" cv where cv."id" = adjust_stock.variant and cv."tenant_id" = v_tenant) then
    raise exception 'variant not found in this organization' using errcode = 'P0002', hint = 'INVENTORY_VARIANT_NOT_FOUND';
  end if;
  if adjust_stock.quantity is null or adjust_stock.quantity = 0 then
    raise exception 'the quantity must not be zero' using errcode = '22023', hint = 'INVENTORY_QUANTITY_INVALID';
  end if;
  if adjust_stock.reason is null or adjust_stock.reason not in ('adjustment', 'damage', 'loss', 'return', 'receipt', 'scrap') then
    raise exception 'the reason must be one of adjustment, damage, loss, return, receipt, scrap' using errcode = '22023', hint = 'INVENTORY_REASON_INVALID';
  end if;
  v_fp := md5(adjust_stock.variant::text || '|' || adjust_stock.location::text || '|' || adjust_stock.quantity::text || '|' || adjust_stock.reason || '|' || coalesce(adjust_stock.detail::text, ''));
  
  if adjust_stock.idempotency_key is not null then
    perform pg_advisory_xact_lock(hashtext('stock_req:' || v_tenant::text || ':' || adjust_stock.idempotency_key));
    declare
      v_req record;
    begin
      select q.fn_name, q.fingerprint, q.result into v_req
        from "better_supabase"."stock_requests" q
        where q.tenant_id = v_tenant and q.request_key = adjust_stock.idempotency_key;
      if found then
        if v_req.fn_name <> 'adjust_stock' or v_req.fingerprint <> v_fp then
          raise exception 'idempotency key was already used with different arguments' using errcode = '23505', hint = 'STOCK_REQUEST_REUSED';
        end if;
        return v_req.result;
      end if;
    end;
  end if;
  
  if not "better_supabase"."period_is_open"(v_tenant, 'inventory', (coalesce(adjust_stock.effective_at, now()) at time zone 'UTC')::date) then
    raise exception 'the inventory period for effective_at is closed' using errcode = '55000', hint = 'STOCK_PERIOD_CLOSED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stock_adjust"(uuid, uuid, numeric, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::numeric, $4::text)', v_hook::oid::regproc)
        using adjust_stock.variant, adjust_stock.location, adjust_stock.quantity, adjust_stock.reason;
    end if;
  end;
  v_movement := "better_supabase"."move_stock"(v_tenant, adjust_stock.variant, adjust_stock.location, adjust_stock.quantity, adjust_stock.reason, null, null, adjust_stock.note, adjust_stock.detail);
  select x."on_hand", x."available" into v_on_hand, v_available from "better_supabase"."stock_levels" x
  where x."variant_id" = adjust_stock.variant and x."location_id" = adjust_stock.location;
  perform "better_supabase".emit_event('stock.adjusted', jsonb_build_object('organizationId', v_tenant, 'id', v_movement, 'variantId', adjust_stock.variant, 'locationId', adjust_stock.location, 'quantity', adjust_stock.quantity::text, 'reason', adjust_stock.reason, 'available', v_available::text), 'stock-movements/' || v_movement::text, (v_tenant)::text, null, 'better-supabase/inventory');
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stock_adjust"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_movement;
    end if;
  end;
  v_result := jsonb_build_object('movementId', v_movement, 'onHand', v_on_hand, 'available', v_available);
  
  if adjust_stock.idempotency_key is not null then
    insert into "better_supabase"."stock_requests" (tenant_id, request_key, fn_name, fingerprint, result)
    values (v_tenant, adjust_stock.idempotency_key, 'adjust_stock', v_fp, v_result)
    on conflict (tenant_id, request_key) do nothing;
  end if;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_available_rental_assets (
  tenant    uuid,
  kind      text,
  starts_at timestamp with time zone,
  ends_at   timestamp with time zone,
  page_size integer                  DEFAULT 100
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_available_rental_assets.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_available_rental_assets.starts_at is null or list_available_rental_assets.ends_at is null
    or list_available_rental_assets.ends_at <= list_available_rental_assets.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'name', q."name", 'kind', q."kind") order by q."name"), '[]'::jsonb)
    from (
      select a.* from "better_supabase"."assets" a
      where a."tenant_id" = list_available_rental_assets.tenant
        and a."retired_at" is null and a."status" in ('active', 'maintenance')
        and (list_available_rental_assets.kind is null or a."kind" = list_available_rental_assets.kind)
        and not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = a."id" and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(list_available_rental_assets.starts_at, list_available_rental_assets.ends_at, '[)'))
      order by a."name"
      limit least(greatest(coalesce(list_available_rental_assets.page_size, 100), 1), 1000)
    ) q
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.maintenance_request_blockers_changed()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if tg_op = 'UPDATE' then
    perform "better_supabase"."recount_maintenance_request_needs"(array(select c."maintenance_request_id" from changed c union select p."maintenance_request_id" from previous p));
  else
    perform "better_supabase"."recount_maintenance_request_needs"(array(select distinct c."maintenance_request_id" from changed c));
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.recount_maintenance_request_needs (
  ids uuid[]
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."maintenance_requests";
  v_next integer;
  v_was integer;
begin
  for v_row in select * from "better_supabase"."maintenance_requests" x where x."id" = any (coalesce(recount_maintenance_request_needs.ids, '{}')) order by x."id" for update loop
    select count(*)::integer into v_next
    from "better_supabase"."relations" r
    join "better_supabase"."maintenance_requests" p on p."id"::text = r."source_id" and p."tenant_id" = v_row."tenant_id"
    where r."tenant_id" = v_row."tenant_id" and r."kind" = 'blocks'
      and r."source_type" = 'maintenance_request' and r."target_type" = 'maintenance_request'
      and r."target_id" = v_row."id"::text
      and not (p."state" in ('completed', 'canceled'));
    v_next := v_next + (select count(*)::integer from "better_supabase"."maintenance_request_blockers" b where b."maintenance_request_id" = v_row."id" and b.released_at is null);
    v_was := v_row."waiting_on";
    if v_next is distinct from v_was then
      update "better_supabase"."maintenance_requests" x set "waiting_on" = v_next where x."id" = v_row."id" returning * into v_row;
      if v_next = 0 and v_row."closed_at" is null then
        perform "better_supabase".emit_event('maintenance_request.unblocked', jsonb_build_object('organizationId', v_row."tenant_id", 'maintenanceRequestId', v_row."id", 'subjectType', 'maintenance_request', 'subjectId', v_row."id"::text, 'title', v_row."title", 'waitingOn', 0, 'actorId', auth.uid(), 'actorKind', "better_supabase"."maintenance_request_actor"(null) ->> 'kind', 'actorName', "better_supabase"."maintenance_request_actor"(null) ->> 'name'), 'maintenance_requests/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/facilities');
      end if;
    end if;
  end loop;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.recount_work_item_needs (
  ids uuid[]
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."work_items";
  v_next integer;
  v_was integer;
begin
  for v_row in select * from "better_supabase"."work_items" x where x."id" = any (coalesce(recount_work_item_needs.ids, '{}')) order by x."id" for update loop
    select count(*)::integer into v_next
    from "better_supabase"."relations" r
    join "better_supabase"."work_items" p on p."id"::text = r."source_id" and p."tenant_id" = v_row."tenant_id"
    where r."tenant_id" = v_row."tenant_id" and r."kind" = 'blocks'
      and r."source_type" = 'work_item' and r."target_type" = 'work_item'
      and r."target_id" = v_row."id"::text
      and not (p."state" in ('completed', 'canceled'));
    v_next := v_next + (select count(*)::integer from "better_supabase"."work_item_blockers" b where b."work_item_id" = v_row."id" and b.released_at is null);
    v_was := v_row."waiting_on";
    if v_next is distinct from v_was then
      update "better_supabase"."work_items" x set "waiting_on" = v_next where x."id" = v_row."id" returning * into v_row;
      if v_next = 0 and v_row."closed_at" is null then
        perform "better_supabase".emit_event('work_item.unblocked', jsonb_build_object('organizationId', v_row."tenant_id", 'workItemId', v_row."id", 'subjectType', 'work_item', 'subjectId', v_row."id"::text, 'title', v_row."title", 'waitingOn', 0, 'actorId', auth.uid(), 'actorKind', "better_supabase"."work_item_actor"(null) ->> 'kind', 'actorName', "better_supabase"."work_item_actor"(null) ->> 'name'), 'work_items/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/tasks');
      end if;
    end if;
  end loop;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.release_maintenance_request_blocker (
  blocker uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row record;
  v_title text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select id, tenant_id, "maintenance_request_id" as item_id, kind, subject_type, subject_id
    into v_row
    from "better_supabase"."maintenance_request_blockers"
    where id = release_maintenance_request_blocker.blocker and released_at is null
    for update;
  if not found then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row.tenant_id, 'facilities.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row.tenant_id, 'facilities.write'), false)) then
    raise exception 'not allowed to release task blockers' using errcode = '42501', hint = 'TASK_FORBIDDEN';
  end if;
  select x."title" into v_title from "better_supabase"."maintenance_requests" x where x."id" = v_row.item_id;
  update "better_supabase"."maintenance_request_blockers" set released_at = now() where id = v_row.id;
  
  perform "better_supabase".emit_event('maintenance_request.blocker_released', jsonb_build_object('organizationId', v_row.tenant_id, 'maintenanceRequestId', v_row.item_id, 'title', v_title, 'actorId', auth.uid(), 'actorKind', 'user', 'actorName', null, 'blockerId', v_row.id, 'kind', v_row.kind, 'subjectType', v_row.subject_type, 'subjectId', v_row.subject_id), 'maintenance_requests/' || v_row.item_id::text, (v_row.tenant_id)::text, 'task.blocker_released:' || v_row.id::text, 'better-supabase/facilities');
  
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.release_work_item_blocker (
  blocker uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row record;
  v_title text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select id, tenant_id, "work_item_id" as item_id, kind, subject_type, subject_id
    into v_row
    from "better_supabase"."work_item_blockers"
    where id = release_work_item_blocker.blocker and released_at is null
    for update;
  if not found then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row.tenant_id, 'tasks.read'), false)) then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row.tenant_id, 'tasks.write'), false)) then
    raise exception 'not allowed to release task blockers' using errcode = '42501', hint = 'TASK_FORBIDDEN';
  end if;
  select x."title" into v_title from "better_supabase"."work_items" x where x."id" = v_row.item_id;
  update "better_supabase"."work_item_blockers" set released_at = now() where id = v_row.id;
  
  perform "better_supabase".emit_event('work_item.blocker_released', jsonb_build_object('organizationId', v_row.tenant_id, 'workItemId', v_row.item_id, 'title', v_title, 'actorId', auth.uid(), 'actorKind', 'user', 'actorName', null, 'blockerId', v_row.id, 'kind', v_row.kind, 'subjectType', v_row.subject_type, 'subjectId', v_row.subject_id), 'work_items/' || v_row.item_id::text, (v_row.tenant_id)::text, 'task.blocker_released:' || v_row.id::text, 'better-supabase/tasks');
  
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.return_to_supplier (
  purchase_order_line uuid,
  quantity            numeric,
  bin                 uuid                     DEFAULT NULL::uuid,
  reason              text                     DEFAULT NULL::text,
  credit_invoice      uuid                     DEFAULT NULL::uuid,
  idempotency_key     text                     DEFAULT NULL::text,
  effective_at        timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_line record;
  v_fp text;
  v_movement uuid;
  v_return_id uuid;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if return_to_supplier.quantity is null or return_to_supplier.quantity <= 0 then
    raise exception 'return quantity must be positive' using errcode = '22023', hint = 'INVENTORY_QUANTITY_INVALID';
  end if;
  select l."id" as id, l."purchase_order_id" as order_id, l."variant_id" as variant,
    l."quantity_received" as received, o."tenant_id" as tenant, o."location_id" as location
    into v_line
    from "better_supabase"."purchase_order_lines" l
    join "better_supabase"."purchase_orders" o on o."id" = l."purchase_order_id"
    where l."id" = return_to_supplier.purchase_order_line
    for update;
  if not found then
    raise exception 'purchase order line not found' using errcode = 'P0002', hint = 'INVENTORY_LINE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_line.tenant, 'inventory.read'), false)) then
    raise exception 'purchase order line not found' using errcode = 'P0002', hint = 'INVENTORY_LINE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_line.tenant, 'inventory.purchase'), false)) then
    raise exception 'not allowed to return stock to supplier' using errcode = '42501', hint = 'INVENTORY_FORBIDDEN';
  end if;
  v_fp := md5(return_to_supplier.purchase_order_line::text || '|' || return_to_supplier.quantity::text || '|' || coalesce(return_to_supplier.bin::text, '') || '|' || coalesce(return_to_supplier.credit_invoice::text, ''));
  
  if return_to_supplier.idempotency_key is not null then
    perform pg_advisory_xact_lock(hashtext('stock_req:' || v_line.tenant::text || ':' || return_to_supplier.idempotency_key));
    declare
      v_req record;
    begin
      select q.fn_name, q.fingerprint, q.result into v_req
        from "better_supabase"."stock_requests" q
        where q.tenant_id = v_line.tenant and q.request_key = return_to_supplier.idempotency_key;
      if found then
        if v_req.fn_name <> 'return_to_supplier' or v_req.fingerprint <> v_fp then
          raise exception 'idempotency key was already used with different arguments' using errcode = '23505', hint = 'STOCK_REQUEST_REUSED';
        end if;
        return v_req.result;
      end if;
    end;
  end if;
  
  if not "better_supabase"."period_is_open"(v_line.tenant, 'inventory', (coalesce(return_to_supplier.effective_at, now()) at time zone 'UTC')::date) then
    raise exception 'the inventory period for effective_at is closed' using errcode = '55000', hint = 'STOCK_PERIOD_CLOSED';
  end if;
  if return_to_supplier.quantity > v_line.received then
    raise exception 'cannot return more than received on this line' using errcode = '22023', hint = 'INVENTORY_OVER_RETURN';
  end if;
  v_movement := "better_supabase"."move_stock"(
    v_line.tenant,
    v_line.variant,
    v_line.location,
    -return_to_supplier.quantity,
    'return',
    'supplier_return',
    v_line.id::text,
    return_to_supplier.reason,
    case when return_to_supplier.bin is not null then jsonb_build_object('binId', return_to_supplier.bin) else null end
  );
  update "better_supabase"."purchase_order_lines" set "quantity_returned" = "quantity_returned" + return_to_supplier.quantity where "id" = v_line.id;
  insert into "better_supabase"."supplier_returns" (tenant_id, "purchase_order_id", "purchase_order_line_id", movement_id, quantity, bin_id, reason, credit_invoice_id)
  values (v_line.tenant, v_line.order_id, v_line.id, v_movement, return_to_supplier.quantity, return_to_supplier.bin, return_to_supplier.reason, return_to_supplier.credit_invoice)
  returning id into v_return_id;
  perform "better_supabase".emit_event('purchase_order.returned', jsonb_build_object('organizationId', v_line.tenant, 'id', v_line.order_id, 'lineId', v_line.id, 'returnId', v_return_id, 'quantity', return_to_supplier.quantity, 'movementId', v_movement), 'purchase-orders/' || v_line.order_id::text, (v_line.tenant)::text, 'purchase_order.returned:' || v_return_id::text, 'better-supabase/inventory');
  perform better_supabase.audit_event(
    event_type => 'purchase_order.returned',
    category => 'data',
    target_type => 'purchase_order',
    record_id => v_line.order_id::text,
    summary => 'returned stock to supplier',
    tenant => (v_line.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', v_line.tenant, 'id', v_line.order_id, 'lineId', v_line.id, 'returnId', v_return_id, 'quantity', return_to_supplier.quantity, 'movementId', v_movement),
    idempotency_key => 'purchase_order.returned:' || v_return_id::text
  );
  v_result := jsonb_build_object(
    'id', v_return_id,
    'purchaseOrderId', v_line.order_id,
    'lineId', v_line.id,
    'movementId', v_movement,
    'quantity', return_to_supplier.quantity
  );
  
  if return_to_supplier.idempotency_key is not null then
    insert into "better_supabase"."stock_requests" (tenant_id, request_key, fn_name, fingerprint, result)
    values (v_line.tenant, return_to_supplier.idempotency_key, 'return_to_supplier', v_fp, v_result)
    on conflict (tenant_id, request_key) do nothing;
  end if;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.work_item_blockers_changed()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if tg_op = 'UPDATE' then
    perform "better_supabase"."recount_work_item_needs"(array(select c."work_item_id" from changed c union select p."work_item_id" from previous p));
  else
    perform "better_supabase"."recount_work_item_needs"(array(select distinct c."work_item_id" from changed c));
  end if;
  return null;
end;
$function$;

CREATE TRIGGER bsb_maintenance_request_blockers_delete
  AFTER DELETE ON better_supabase.maintenance_request_blockers REFERENCING OLD TABLE AS changed
  FOR EACH STATEMENT
  EXECUTE FUNCTION better_supabase.maintenance_request_blockers_changed();

CREATE TRIGGER bsb_maintenance_request_blockers_insert
  AFTER INSERT ON better_supabase.maintenance_request_blockers REFERENCING NEW TABLE AS changed
  FOR EACH STATEMENT
  EXECUTE FUNCTION better_supabase.maintenance_request_blockers_changed();

CREATE TRIGGER bsb_maintenance_request_blockers_update
  AFTER UPDATE ON better_supabase.maintenance_request_blockers REFERENCING OLD TABLE AS previous NEW TABLE AS changed
  FOR EACH STATEMENT
  EXECUTE FUNCTION better_supabase.maintenance_request_blockers_changed();

CREATE TRIGGER bsb_work_item_blockers_delete
  AFTER DELETE ON better_supabase.work_item_blockers REFERENCING OLD TABLE AS changed
  FOR EACH STATEMENT
  EXECUTE FUNCTION better_supabase.work_item_blockers_changed();

CREATE TRIGGER bsb_work_item_blockers_insert
  AFTER INSERT ON better_supabase.work_item_blockers REFERENCING NEW TABLE AS changed
  FOR EACH STATEMENT
  EXECUTE FUNCTION better_supabase.work_item_blockers_changed();

CREATE TRIGGER bsb_work_item_blockers_update
  AFTER UPDATE ON better_supabase.work_item_blockers REFERENCING OLD TABLE AS previous NEW TABLE AS changed
  FOR EACH STATEMENT
  EXECUTE FUNCTION better_supabase.work_item_blockers_changed();

REVOKE ALL ON FUNCTION "better_supabase"."maintenance_request_blockers_changed"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."work_item_blockers_changed"() FROM PUBLIC;
