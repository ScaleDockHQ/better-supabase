SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.acknowledge_asset_assignment (
  asset_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."assets"%rowtype;
  v_assignment "better_supabase"."asset_assignments"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."assets" x where x."id" = acknowledge_asset_assignment.asset_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'assets.read'), false)) or (v_row."assignee_type" = 'member' and coalesce(v_row."assignee_id" = auth.uid()::text, false))) then
    raise exception 'asset not found' using errcode = 'P0002', hint = 'ASSETS_NOT_FOUND';
  end if;
  select * into v_assignment from "better_supabase"."asset_assignments" y where y."asset_id" = v_row."id" and y."released_at" is null for update;
  if not found then
    raise exception 'the asset isn''t assigned to anyone' using errcode = '55000', hint = 'ASSETS_NOT_ASSIGNED';
  end if;
  if not (
    (v_assignment."assignee_type" = 'member' and coalesce(v_assignment."assignee_id" = auth.uid()::text, false))
    or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'assets.assign'), false))
  ) then
    raise exception 'only the holder or a member who may assign assets can acknowledge' using errcode = '42501', hint = 'ASSETS_FORBIDDEN';
  end if;
  if v_assignment."acknowledged_at" is null then
    update "better_supabase"."asset_assignments" y set "acknowledged_at" = now()
      where y."id" = v_assignment."id"
      returning * into v_assignment;
    perform "better_supabase".emit_event('asset.acknowledged', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'name', v_row."name", 'status', v_row."status", 'locationId', v_row."location_id", 'assigneeType', v_assignment."assignee_type", 'assigneeId', v_assignment."assignee_id", 'assignmentId', v_assignment."id", 'acknowledgedAt', v_assignment."acknowledged_at"), 'assets/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/assets');
  perform better_supabase.audit_event(
    event_type => 'asset.acknowledged',
    category => 'data',
    target_type => 'asset',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'acknowledged asset',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'name', v_row."name", 'status', v_row."status", 'locationId', v_row."location_id", 'assigneeType', v_assignment."assignee_type", 'assigneeId', v_assignment."assignee_id", 'assignmentId', v_assignment."id", 'acknowledgedAt', v_assignment."acknowledged_at")
  );
  end if;
  return jsonb_build_object('id', v_assignment."id", 'assetId', v_assignment."asset_id", 'assigneeType', v_assignment."assignee_type", 'assigneeId', v_assignment."assignee_id", 'note', v_assignment."note", 'ownership', v_assignment."ownership", 'assignedBy', v_assignment."assigned_by", 'assignedAt', v_assignment."assigned_at", 'releasedAt', v_assignment."released_at", 'expectedReturnOn', v_assignment."expected_return_on", 'conditionOut', v_assignment."condition_out", 'conditionIn', v_assignment."condition_in", 'acknowledgedAt', v_assignment."acknowledged_at");
end;
$function$;
