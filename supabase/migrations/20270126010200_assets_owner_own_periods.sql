SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.get_asset (
  asset_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."assets"%rowtype;
begin
  select * into v_row from "better_supabase"."assets" x where x."id" = get_asset.asset_id;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'assets.read'), false)) or (v_row."assignee_type" = 'member' and coalesce(v_row."assignee_id" = auth.uid()::text, false))) then
    raise exception 'asset not found' using errcode = 'P0002', hint = 'ASSETS_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'locationId', v_row."location_id", 'parentId', v_row."parent_id", 'kind', v_row."kind", 'name', v_row."name", 'tag', v_row."tag", 'serialNumber', v_row."serial_number", 'ownership', v_row."ownership", 'status', v_row."status", 'assigneeType', v_row."assignee_type", 'assigneeId', v_row."assignee_id", 'latitude', v_row."latitude", 'longitude', v_row."longitude", 'metadata', v_row."metadata", 'retiredAt', v_row."retired_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('acquisitionCost', v_row."acquisition_cost"::text, 'currency', v_row."currency", 'acquiredOn', v_row."acquired_on", 'usefulLifeMonths', v_row."useful_life_months", 'residualValue', v_row."residual_value"::text, 'depreciationMethod', v_row."depreciation_method", 'depreciationRateBps', v_row."depreciation_rate_bps", 'disposedOn', v_row."disposed_on", 'disposalAmount', v_row."disposal_amount"::text) || (select jsonb_build_object('accumulatedDepreciation', q.total::text, 'bookValue', case when v_row."acquisition_cost" is null then null else (v_row."acquisition_cost" - q.total)::text end) from (select coalesce(sum(y."amount"), 0) as total from "better_supabase"."asset_depreciations" y where y."asset_id" = v_row."id") q) || jsonb_build_object(
    'locationPath', case when v_row."location_id" is null then '[]'::jsonb else coalesce((
    with recursive up as (
      select y."id" as id, y."parent_id" as parent, y."kind" as kind, y."name" as name, 0 as depth from "better_supabase"."asset_locations" y where y."id" = v_row."location_id"
      union all
      select y."id", y."parent_id", y."kind", y."name", up.depth + 1 from "better_supabase"."asset_locations" y join up on y."id" = up.parent where up.depth < 64
    )
    select jsonb_agg(jsonb_build_object('id', up.id, 'kind', up.kind, 'name', up.name) order by up.depth desc) from up
  ), '[]'::jsonb) end,
    'links', jsonb_build_object('bookingResources', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name") order by y."name") from "better_supabase"."booking_resources" y where y."asset_id" = v_row."id"), '[]'::jsonb), 'tasks', coalesce((select jsonb_agg(jsonb_build_object('id', z.id, 'title', z.title) order by z.created_at desc) from (select y."id" as id, y."title" as title, y."created_at" as created_at from "better_supabase"."work_items" y where y."asset_id" = v_row."id" and y."closed_at" is null order by y."created_at" desc limit 50) z), '[]'::jsonb), 'orderLines', coalesce((select jsonb_agg(jsonb_build_object('id', z.id, 'documentId', z.document)) from (select y."id" as id, y."order_id" as document from "better_supabase"."order_lines" y where y."asset_id" = v_row."id" order by y."id" limit 50) z), '[]'::jsonb), 'invoiceLines', coalesce((select jsonb_agg(jsonb_build_object('id', z.id, 'documentId', z.document)) from (select y."id" as id, y."parent_id" as document from "better_supabase"."invoice_lines" y where y."asset_id" = v_row."id" order by y."id" limit 50) z), '[]'::jsonb), 'quoteLines', coalesce((select jsonb_agg(jsonb_build_object('id', z.id, 'documentId', z.document)) from (select y."id" as id, y."parent_id" as document from "better_supabase"."quote_lines" y where y."asset_id" = v_row."id" order by y."id" limit 50) z), '[]'::jsonb)),
    'parts', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'locationId', y."location_id", 'parentId', y."parent_id", 'kind', y."kind", 'name', y."name", 'tag', y."tag", 'serialNumber', y."serial_number", 'ownership', y."ownership", 'status', y."status", 'assigneeType', y."assignee_type", 'assigneeId', y."assignee_id", 'latitude', y."latitude", 'longitude', y."longitude", 'metadata', y."metadata", 'retiredAt', y."retired_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") || jsonb_build_object('acquisitionCost', y."acquisition_cost"::text, 'currency', y."currency", 'acquiredOn', y."acquired_on", 'usefulLifeMonths', y."useful_life_months", 'residualValue', y."residual_value"::text, 'depreciationMethod', y."depreciation_method", 'depreciationRateBps', y."depreciation_rate_bps", 'disposedOn', y."disposed_on", 'disposalAmount', y."disposal_amount"::text) order by y."name", y."id") from "better_supabase"."assets" y where y."parent_id" = v_row."id"), '[]'::jsonb));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_asset_link (
  target_type text,
  target_id   uuid,
  asset_id    uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  case set_asset_link.target_type
  when 'order_line' then
    select y."tenant_id" into v_tenant from "better_supabase"."order_lines" y where y."id" = set_asset_link.target_id;
  when 'invoice_line' then
    select y."tenant_id" into v_tenant from "better_supabase"."invoice_lines" y where y."id" = set_asset_link.target_id;
  when 'quote_line' then
    select y."tenant_id" into v_tenant from "better_supabase"."quote_lines" y where y."id" = set_asset_link.target_id;
  when 'booking_resource' then
    select y."tenant_id" into v_tenant from "better_supabase"."booking_resources" y where y."id" = set_asset_link.target_id;
  when 'task' then
    select y."tenant_id" into v_tenant from "better_supabase"."work_items" y where y."id" = set_asset_link.target_id;
  else
    raise exception 'target_type must be one of booking_resource, task, order_line, invoice_line, quote_line' using errcode = '22023', hint = 'ASSETS_LINK_UNSUPPORTED';
  end case;
  if v_tenant is null then
    raise exception 'the record to link doesn''t exist' using errcode = 'P0002', hint = 'ASSETS_LINK_TARGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'assets.read'), false)) then
    raise exception 'the record to link doesn''t exist' using errcode = 'P0002', hint = 'ASSETS_LINK_TARGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'assets.manage'), false)) then
    raise exception 'not allowed to manage assets' using errcode = '42501', hint = 'ASSETS_FORBIDDEN';
  end if;
  if set_asset_link.asset_id is not null and not exists (
    select 1 from "better_supabase"."assets" y where y."id" = set_asset_link.asset_id and y."tenant_id" = v_tenant
  ) then
    raise exception 'asset not found' using errcode = 'P0002', hint = 'ASSETS_NOT_FOUND';
  end if;
  if set_asset_link.target_type = 'order_line' then
    update "better_supabase"."order_lines" y set "asset_id" = set_asset_link.asset_id where y."id" = set_asset_link.target_id;
  end if;
  if set_asset_link.target_type = 'invoice_line' then
    update "better_supabase"."invoice_lines" y set "asset_id" = set_asset_link.asset_id where y."id" = set_asset_link.target_id;
  end if;
  if set_asset_link.target_type = 'quote_line' then
    update "better_supabase"."quote_lines" y set "asset_id" = set_asset_link.asset_id where y."id" = set_asset_link.target_id;
  end if;
  if set_asset_link.target_type = 'booking_resource' then
    update "better_supabase"."booking_resources" y set "asset_id" = set_asset_link.asset_id where y."id" = set_asset_link.target_id;
  end if;
  if set_asset_link.target_type in ('task') then
    update "better_supabase"."work_items" y set "asset_id" = set_asset_link.asset_id where y."id" = set_asset_link.target_id;
  end if;
  return jsonb_build_object('targetType', set_asset_link.target_type, 'targetId', set_asset_link.target_id, 'assetId', set_asset_link.asset_id);
end;
$function$;
