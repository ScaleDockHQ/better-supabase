-- assign_asset and release_asset take new trailing arguments with defaults; the old overloads would make a named call ambiguous, and the same migration creates the new ones.
-- squawk-ignore-file ban-drop-function
-- The two checks are on columns this migration adds, so every row is null and the scan is trivial.
-- squawk-ignore-file constraint-missing-not-valid

SET local check_function_bodies = off;

DROP FUNCTION "api"."assign_asset"(uuid, text, text, text);

DROP FUNCTION "api"."release_asset"(uuid);

DROP FUNCTION "better_supabase"."assign_asset"(uuid, text, text, text);

DROP FUNCTION "better_supabase"."release_asset"(uuid);

ALTER TABLE "better_supabase"."asset_assignments"
  ADD COLUMN "expected_return_on" date;

ALTER TABLE "better_supabase"."asset_assignments"
  ADD COLUMN "condition_out" text;

ALTER TABLE "better_supabase"."asset_assignments"
  ADD COLUMN "condition_in" text;

ALTER TABLE "better_supabase"."asset_assignments"
  ADD COLUMN "acknowledged_at" timestamp WITH time zone;

CREATE OR REPLACE FUNCTION api.acknowledge_asset_assignment (
  asset_id uuid
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."acknowledge_asset_assignment"($1) $function$;

CREATE OR REPLACE FUNCTION api.asset_ownership_history (
  asset_id  uuid,
  page_size integer DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."asset_ownership_history"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.assets_owned_by (
  owner_id   text,
  owner_type text                     DEFAULT NULL::text,
  at         timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  page_size  integer                  DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."assets_owned_by"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.assign_asset (
  asset_id           uuid,
  assignee_type      text,
  assignee_id        text,
  note               text DEFAULT NULL::text,
  expected_return_on date DEFAULT NULL::date,
  condition_out      text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."assign_asset"($1, $2, $3, $4, $5, $6) $function$;

CREATE OR REPLACE FUNCTION api.release_asset (
  asset_id     uuid,
  condition_in text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."release_asset"($1, $2) $function$;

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

CREATE OR REPLACE FUNCTION better_supabase.asset_assignment_history (
  asset_id  uuid,
  page_size integer DEFAULT 50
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
  select * into v_row from "better_supabase"."assets" x where x."id" = asset_assignment_history.asset_id;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'assets.read'), false)) or (v_row."assignee_type" = 'member' and coalesce(v_row."assignee_id" = auth.uid()::text, false))) then
    raise exception 'asset not found' using errcode = 'P0002', hint = 'ASSETS_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.assigned_at desc, z.id)
    from (
      select jsonb_build_object('id', y."id", 'assetId', y."asset_id", 'assigneeType', y."assignee_type", 'assigneeId', y."assignee_id", 'note', y."note", 'ownership', y."ownership", 'assignedBy', y."assigned_by", 'assignedAt', y."assigned_at", 'releasedAt', y."released_at", 'expectedReturnOn', y."expected_return_on", 'conditionOut', y."condition_out", 'conditionIn', y."condition_in", 'acknowledgedAt', y."acknowledged_at") as item, y."assigned_at" as assigned_at, y."id" as id
      from "better_supabase"."asset_assignments" y where y."asset_id" = v_row."id"
      order by y."assigned_at" desc, y."id"
      limit least(greatest(coalesce(asset_assignment_history.page_size, 50), 1), 500)
    ) z
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.asset_ownership_history (
  asset_id  uuid,
  page_size integer DEFAULT 50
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
  select * into v_row from "better_supabase"."assets" x where x."id" = asset_ownership_history.asset_id;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'assets.read'), false)) or (v_row."assignee_type" = 'member' and coalesce(v_row."assignee_id" = auth.uid()::text, false))) then
    raise exception 'asset not found' using errcode = 'P0002', hint = 'ASSETS_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', z.id, 'assetId', z.asset, 'ownerType', z.owner_type, 'ownerId', z.owner_id, 'ownership', z.ownership, 'note', z.note, 'changedBy', z.changed_by, 'startedAt', z.started_at, 'endedAt', z.ended_at) order by z.started_at desc, z.id)
    from (
      select p.* from (select y."id" as id, y."asset_id" as asset, y."assignee_type" as owner_type, y."assignee_id" as owner_id, y."ownership"::text as ownership, y."note" as note, y."assigned_by" as changed_by, y."assigned_at" as started_at, y."released_at" as ended_at from "better_supabase"."asset_assignments" y where y."ownership" is not null) p where p.asset = v_row."id"
      order by p.started_at desc, p.id
      limit least(greatest(coalesce(asset_ownership_history.page_size, 50), 1), 500)
    ) z
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.assets_owned_by (
  owner_id   text,
  owner_type text                     DEFAULT NULL::text,
  at         timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  page_size  integer                  DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_at timestamptz := coalesce(assets_owned_by.at, now());
begin
  if assets_owned_by.owner_id is null or assets_owned_by.owner_type is null then
    raise exception 'an owner needs a type and an id' using errcode = '22023', hint = 'ASSETS_OWNER_INVALID';
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.started_at desc, z.id)
    from (
      select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'locationId', x."location_id", 'parentId', x."parent_id", 'kind', x."kind", 'name', x."name", 'tag', x."tag", 'serialNumber', x."serial_number", 'ownership', x."ownership", 'status', x."status", 'assigneeType', x."assignee_type", 'assigneeId', x."assignee_id", 'latitude', x."latitude", 'longitude', x."longitude", 'metadata', x."metadata", 'retiredAt', x."retired_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object('acquisitionCost', x."acquisition_cost"::text, 'currency', x."currency", 'acquiredOn', x."acquired_on", 'usefulLifeMonths', x."useful_life_months", 'residualValue', x."residual_value"::text, 'depreciationMethod', x."depreciation_method", 'depreciationRateBps', x."depreciation_rate_bps", 'disposedOn', x."disposed_on", 'disposalAmount', x."disposal_amount"::text) || jsonb_build_object('period', jsonb_build_object('id', p.id, 'assetId', p.asset, 'ownerType', p.owner_type, 'ownerId', p.owner_id, 'ownership', p.ownership, 'note', p.note, 'changedBy', p.changed_by, 'startedAt', p.started_at, 'endedAt', p.ended_at)) as item, p.started_at, x."id" as id
      from (select y."id" as id, y."asset_id" as asset, y."assignee_type" as owner_type, y."assignee_id" as owner_id, y."ownership"::text as ownership, y."note" as note, y."assigned_by" as changed_by, y."assigned_at" as started_at, y."released_at" as ended_at from "better_supabase"."asset_assignments" y where y."ownership" is not null) p
      join "better_supabase"."assets" x on x."id" = p.asset
      where p.id in (
        select y."id" from "better_supabase"."asset_assignments" y
        where y."assignee_type" = assets_owned_by.owner_type and y."assignee_id" = assets_owned_by.owner_id
          and y."assigned_at" <= v_at
          and (y."released_at" is null or y."released_at" > v_at)
      )
        and ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', x."tenant_id", 'assets.read'), false)) or (x."assignee_type" = 'member' and coalesce(x."assignee_id" = auth.uid()::text, false)))
      order by p.started_at desc, x."id"
      limit least(greatest(coalesce(assets_owned_by.page_size, 50), 1), 500)
    ) z
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.assign_asset (
  asset_id           uuid,
  assignee_type      text,
  assignee_id        text,
  note               text DEFAULT NULL::text,
  expected_return_on date DEFAULT NULL::date,
  condition_out      text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."assets"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."assets" x where x."id" = assign_asset.asset_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'assets.read'), false)) or (v_row."assignee_type" = 'member' and coalesce(v_row."assignee_id" = auth.uid()::text, false))) then
    raise exception 'asset not found' using errcode = 'P0002', hint = 'ASSETS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'assets.assign'), false)) then
    raise exception 'not allowed to assign assets' using errcode = '42501', hint = 'ASSETS_FORBIDDEN';
  end if;
  if v_row."status" = 'retired' then
    raise exception 'a retired asset can''t be assigned' using errcode = '55000', hint = 'ASSETS_RETIRED';
  end if;
  if coalesce(assign_asset.assignee_type, '') !~ '^[a-z][a-z0-9_-]{0,62}$' or coalesce(assign_asset.assignee_id, '') = '' then
    raise exception 'an assignee needs a lowercase type and an id' using errcode = '22023', hint = 'ASSETS_ASSIGNEE_INVALID';
  end if;
  if assign_asset.assignee_type = 'member' and (
    assign_asset.assignee_id !~ '^[0-9a-fA-F-]{36}$'
    or not coalesce(better_supabase.can_user(assign_asset.assignee_id::uuid, 'tenant', v_row."tenant_id", 'assets.read'), false)
  ) then
    raise exception 'the member can''t see this organization''s assets' using errcode = '22023', hint = 'ASSETS_ASSIGNEE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_asset_assign"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using v_row."id", assign_asset.assignee_type, assign_asset.assignee_id;
    end if;
  end;
  update "better_supabase"."asset_assignments" y set "released_at" = now()
    where y."asset_id" = v_row."id" and y."released_at" is null;
  insert into "better_supabase"."asset_assignments" ("tenant_id", "asset_id", "assignee_type", "assignee_id", "note", "assigned_by", "expected_return_on", "condition_out")
  values (v_row."tenant_id", v_row."id", assign_asset.assignee_type, assign_asset.assignee_id, nullif(trim(assign_asset.note), ''), auth.uid(), assign_asset.expected_return_on, nullif(trim(assign_asset.condition_out), ''));
  update "better_supabase"."assets" x set "assignee_type" = assign_asset.assignee_type, "assignee_id" = assign_asset.assignee_id, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('asset.assigned', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'name', v_row."name", 'status', v_row."status", 'locationId', v_row."location_id", 'assigneeType', v_row."assignee_type", 'assigneeId', v_row."assignee_id"), 'assets/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/assets');
  perform better_supabase.audit_event(
    event_type => 'asset.assigned',
    category => 'data',
    target_type => 'asset',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'assigned asset',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'name', v_row."name", 'status', v_row."status", 'locationId', v_row."location_id", 'assigneeType', v_row."assignee_type", 'assigneeId', v_row."assignee_id")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_asset_assign"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'locationId', v_row."location_id", 'parentId', v_row."parent_id", 'kind', v_row."kind", 'name', v_row."name", 'tag', v_row."tag", 'serialNumber', v_row."serial_number", 'ownership', v_row."ownership", 'status', v_row."status", 'assigneeType', v_row."assignee_type", 'assigneeId', v_row."assignee_id", 'latitude', v_row."latitude", 'longitude', v_row."longitude", 'metadata', v_row."metadata", 'retiredAt', v_row."retired_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('acquisitionCost', v_row."acquisition_cost"::text, 'currency', v_row."currency", 'acquiredOn', v_row."acquired_on", 'usefulLifeMonths', v_row."useful_life_months", 'residualValue', v_row."residual_value"::text, 'depreciationMethod', v_row."depreciation_method", 'depreciationRateBps', v_row."depreciation_rate_bps", 'disposedOn', v_row."disposed_on", 'disposalAmount', v_row."disposal_amount"::text);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.release_asset (
  asset_id     uuid,
  condition_in text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."assets"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."assets" x where x."id" = release_asset.asset_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'assets.read'), false)) or (v_row."assignee_type" = 'member' and coalesce(v_row."assignee_id" = auth.uid()::text, false))) then
    raise exception 'asset not found' using errcode = 'P0002', hint = 'ASSETS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'assets.assign'), false)) then
    raise exception 'not allowed to assign assets' using errcode = '42501', hint = 'ASSETS_FORBIDDEN';
  end if;
  if v_row."assignee_type" is not null then
    update "better_supabase"."asset_assignments" y set "condition_in" = nullif(trim(release_asset.condition_in), '')
      where y."asset_id" = v_row."id" and y."released_at" is null;
    update "better_supabase"."asset_assignments" y set "released_at" = now()
    where y."asset_id" = v_row."id" and y."released_at" is null;
    update "better_supabase"."assets" x set "assignee_type" = null, "assignee_id" = null, "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
    perform "better_supabase".emit_event('asset.released', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'name', v_row."name", 'status', v_row."status", 'locationId', v_row."location_id", 'assigneeType', v_row."assignee_type", 'assigneeId', v_row."assignee_id"), 'assets/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/assets');
  perform better_supabase.audit_event(
    event_type => 'asset.released',
    category => 'data',
    target_type => 'asset',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'released asset',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'name', v_row."name", 'status', v_row."status", 'locationId', v_row."location_id", 'assigneeType', v_row."assignee_type", 'assigneeId', v_row."assignee_id")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'locationId', v_row."location_id", 'parentId', v_row."parent_id", 'kind', v_row."kind", 'name', v_row."name", 'tag', v_row."tag", 'serialNumber', v_row."serial_number", 'ownership', v_row."ownership", 'status', v_row."status", 'assigneeType', v_row."assignee_type", 'assigneeId', v_row."assignee_id", 'latitude', v_row."latitude", 'longitude', v_row."longitude", 'metadata', v_row."metadata", 'retiredAt', v_row."retired_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('acquisitionCost', v_row."acquisition_cost"::text, 'currency', v_row."currency", 'acquiredOn', v_row."acquired_on", 'usefulLifeMonths', v_row."useful_life_months", 'residualValue', v_row."residual_value"::text, 'depreciationMethod', v_row."depreciation_method", 'depreciationRateBps', v_row."depreciation_rate_bps", 'disposedOn', v_row."disposed_on", 'disposalAmount', v_row."disposal_amount"::text);
end;
$function$;

ALTER TABLE "better_supabase"."asset_assignments"
  ADD CONSTRAINT "bsb_asset_assignments_condition_in_check" CHECK (((condition_in IS NULL) OR (length(condition_in) <= 2000)));

ALTER TABLE "better_supabase"."asset_assignments"
  ADD CONSTRAINT "bsb_asset_assignments_condition_out_check" CHECK (((condition_out IS NULL) OR (length(condition_out) <= 2000)));

CREATE INDEX asset_assignments_assignee_idx ON better_supabase.asset_assignments USING btree (assignee_type, assignee_id, assigned_at DESC);

REVOKE ALL ON FUNCTION "api"."acknowledge_asset_assignment"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."acknowledge_asset_assignment"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."asset_ownership_history"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."asset_ownership_history"(uuid, integer) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."assets_owned_by"(text, text, timestamp WITH time zone, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."assets_owned_by"(text, text, timestamp WITH time zone, integer) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."assign_asset"(uuid, text, text, text, date, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."assign_asset"(uuid, text, text, text, date, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."release_asset"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."release_asset"(uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."acknowledge_asset_assignment"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."acknowledge_asset_assignment"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."asset_ownership_history"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."asset_ownership_history"(uuid, integer) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."assets_owned_by"(text, text, timestamp WITH time zone, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."assets_owned_by"(text, text, timestamp WITH time zone, integer) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."assign_asset"(uuid, text, text, text, date, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."assign_asset"(uuid, text, text, text, date, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."release_asset"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."release_asset"(uuid, text) TO "authenticated", "service_role";
