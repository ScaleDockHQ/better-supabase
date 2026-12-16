-- squawk-ignore-file ban-drop-function
-- create_maintenance_meter is replaced by the same function with one more
-- optional argument, which older clients call without it.
-- squawk-ignore-file adding-field-with-default, require-concurrent-index-creation
-- A meter gets a reading a day at most from people, so the readings table is
-- small enough to rewrite and index in the migration's transaction.

SET local check_function_bodies = off;

DROP FUNCTION "api"."create_maintenance_meter"(uuid, text, text, uuid);

DROP FUNCTION "better_supabase"."create_maintenance_meter"(uuid, text, text, uuid);

ALTER TABLE "better_supabase"."maintenance_meter_readings"
  ADD COLUMN "replaced" boolean NOT NULL DEFAULT false;

ALTER TABLE "better_supabase"."maintenance_meter_readings"
  ADD COLUMN "reason" text;

ALTER TABLE "better_supabase"."maintenance_meter_readings"
  ADD COLUMN "asset_reading_id" uuid;

ALTER TABLE "better_supabase"."maintenance_meter_readings"
  ADD COLUMN "corrects_id" uuid;

ALTER TABLE "better_supabase"."maintenance_meter_readings"
  ADD COLUMN "voided_at" timestamp WITH time zone;

ALTER TABLE "better_supabase"."maintenance_meter_readings"
  ADD COLUMN "voided_by" uuid;

ALTER TABLE "better_supabase"."maintenance_meter_readings"
  ADD COLUMN "created_at" timestamp WITH time zone DEFAULT clock_timestamp();

ALTER TABLE "better_supabase"."maintenance_meters"
  ADD COLUMN "asset_unit" text;

ALTER TABLE "better_supabase"."maintenance_meters"
  ADD COLUMN "carried" numeric NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION api.check_meter_reading (
  meter_id    uuid,
  value       numeric,
  read_at     timestamp with time zone,
  recorded_at timestamp with time zone
)
  RETURNS void
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."check_meter_reading"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.correct_meter_reading (
  reading_id uuid,
  value      numeric,
  reason     text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."correct_meter_reading"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.create_maintenance_meter (
  tenant     uuid,
  name       text,
  unit       text,
  asset_id   uuid DEFAULT NULL::uuid,
  asset_unit text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."create_maintenance_meter"($1, $2, $3, $4, $5) $function$;

CREATE OR REPLACE FUNCTION api.follow_asset_readings (
  meter_id   uuid,
  asset_unit text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."follow_asset_readings"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.list_meter_readings (
  meter_id uuid,
  filters  jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_meter_readings"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.refresh_maintenance_meter (
  meter_id uuid
)
  RETURNS void
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."refresh_maintenance_meter"($1) $function$;

CREATE OR REPLACE FUNCTION api.replace_maintenance_meter (
  meter_id    uuid,
  reason      text,
  start_value numeric                  DEFAULT 0,
  final_value numeric                  DEFAULT NULL::numeric,
  replaced_at timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."replace_maintenance_meter"($1, $2, $3, $4, $5) $function$;

CREATE OR REPLACE FUNCTION api.set_meter_asset_unit (
  meter_id   uuid,
  asset_unit text
)
  RETURNS void
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."set_meter_asset_unit"($1, $2) $function$;

CREATE OR REPLACE FUNCTION better_supabase.check_meter_reading (
  meter_id    uuid,
  value       numeric,
  read_at     timestamp with time zone,
  recorded_at timestamp with time zone
)
  RETURNS void
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_previous numeric;
  v_next numeric;
begin
  select x."value" into v_previous from "better_supabase"."maintenance_meter_readings" x
  where x."meter_id" = check_meter_reading.meter_id and x."voided_at" is null
    and (x."read_at", coalesce(x."created_at", '-infinity'::timestamptz)) < (check_meter_reading.read_at, check_meter_reading.recorded_at)
  order by x."read_at" desc, coalesce(x."created_at", '-infinity'::timestamptz) desc, x."value" desc
  limit 1;
  if check_meter_reading.value < v_previous then
    raise exception 'a reading is not below the previous one; correct that reading or replace the meter' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  -- A lower reading after this one belongs to the next meter.
  select x."value" into v_next from "better_supabase"."maintenance_meter_readings" x
  where x."meter_id" = check_meter_reading.meter_id and x."voided_at" is null and not x."replaced"
    and (x."read_at", coalesce(x."created_at", '-infinity'::timestamptz)) > (check_meter_reading.read_at, check_meter_reading.recorded_at)
    and not exists (
      select 1 from "better_supabase"."maintenance_meter_readings" y
      where y."meter_id" = x."meter_id" and y."voided_at" is null and y."replaced"
        and y."read_at" <= x."read_at"
        and (y."read_at", coalesce(y."created_at", '-infinity'::timestamptz)) > (check_meter_reading.read_at, check_meter_reading.recorded_at)
    )
  order by x."read_at", coalesce(x."created_at", '-infinity'::timestamptz), x."value"
  limit 1;
  if check_meter_reading.value > v_next and v_next >= coalesce(v_previous, 0) then
    raise exception 'a reading is not above the next one' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.correct_meter_reading (
  reading_id uuid,
  value      numeric,
  reason     text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."maintenance_meters";
  v_old "better_supabase"."maintenance_meter_readings";
  v_meter uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."meter_id" into v_meter from "better_supabase"."maintenance_meter_readings" x where x."id" = correct_meter_reading.reading_id;
  -- The meter locks first, as record_meter_reading does.
  select * into v_row from "better_supabase"."maintenance_meters" x where x."id" = v_meter for update;
  if v_row."id" is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.read'), false))) then
    raise exception 'no such meter reading' using errcode = 'P0002', hint = 'MAINTENANCE_METER_READING_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."maintenance_meter_readings" x where x."id" = correct_meter_reading.reading_id for update;
  if v_old."id" is null then
    raise exception 'no such meter reading' using errcode = 'P0002', hint = 'MAINTENANCE_METER_READING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.manage'), false)))
      and not (v_old."read_by" is not null and v_old."read_by" = auth.uid() and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.record'), false)))) then
    raise exception 'not allowed to correct this meter reading' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  if coalesce(length(trim(correct_meter_reading.reason)), 0) not between 1 and 500 then
    raise exception 'a reason of 1 to 500 characters is required' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_old."voided_at" is not null then
    raise exception 'the reading is already corrected' using errcode = 'PT409', hint = 'MAINTENANCE_METER_READING_VOIDED';
  end if;
  if correct_meter_reading.value < 0 then
    raise exception 'a reading is a number of 0 or more' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  update "better_supabase"."maintenance_meter_readings" x set "voided_at" = now(), "voided_by" = auth.uid(), "reason" = trim(correct_meter_reading.reason), "asset_reading_id" = null
  where x."id" = v_old."id";
  if correct_meter_reading.value is not null then
    if not v_old."replaced" then
      perform "better_supabase"."check_meter_reading"(v_row."id", correct_meter_reading.value, v_old."read_at", coalesce(v_old."created_at", '-infinity'::timestamptz));
    end if;
    insert into "better_supabase"."maintenance_meter_readings" ("tenant_id", "meter_id", "value", "read_at", "read_by", "replaced", "reason", "asset_reading_id", "corrects_id", "created_at")
    values (v_old."tenant_id", v_old."meter_id", correct_meter_reading.value, v_old."read_at", auth.uid(), v_old."replaced",
      case when v_old."replaced" then v_old."reason" end, v_old."asset_reading_id", v_old."id", v_old."created_at");
  end if;
  if v_old."asset_reading_id" is not null then
    if correct_meter_reading.value is null then
      delete from "better_supabase"."asset_meter_readings" s where s."id" = v_old."asset_reading_id";
    else
      update "better_supabase"."asset_meter_readings" s set
        "value" = correct_meter_reading.value,
        "reason" = trim(correct_meter_reading.reason)
      where s."id" = v_old."asset_reading_id";
    end if;
  end if;
  perform "better_supabase"."refresh_maintenance_meter"(v_row."id");
  select * into v_row from "better_supabase"."maintenance_meters" x where x."id" = v_row."id";
  perform "better_supabase".emit_event('maintenance_meter_reading.corrected', jsonb_build_object('organizationId', v_row."tenant_id", 'meterId', v_row."id", 'readingId', v_old."id", 'value', correct_meter_reading.value::text, 'reason', trim(correct_meter_reading.reason)), 'maintenance-meters/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/maintenance');
  perform better_supabase.audit_event(
    event_type => 'maintenance_meter_reading.corrected',
    category => 'data',
    target_type => 'maintenance_meter',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'meter reading corrected',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'meterId', v_row."id", 'readingId', v_old."id", 'value', correct_meter_reading.value::text, 'reason', trim(correct_meter_reading.reason))
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'unit', v_row."unit", 'assetId', v_row."asset_id", 'reading', v_row."reading"::text, 'total', (v_row."reading" + v_row."carried")::text, 'assetUnit', v_row."asset_unit", 'readAt', v_row."read_at", 'createdAt', v_row."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_maintenance_meter (
  tenant     uuid,
  name       text,
  unit       text,
  asset_id   uuid DEFAULT NULL::uuid,
  asset_unit text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."maintenance_meters";
  v_unit text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_maintenance_meter.tenant is not null and coalesce(better_supabase.can('tenant', create_maintenance_meter.tenant, 'maintenance.manage'), false))) then
    raise exception 'not allowed to manage maintenance plans' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  begin
    insert into "better_supabase"."maintenance_meters" ("tenant_id", "name", "unit", "asset_id")
    values (create_maintenance_meter.tenant, trim(create_maintenance_meter.name), trim(create_maintenance_meter.unit), create_maintenance_meter.asset_id)
    returning * into v_row;
  exception when check_violation or not_null_violation then
    raise exception 'a meter needs a name of 1 to 200 characters and a unit of 1 to 30' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end;
  -- Without asset_unit the meter follows the asset's readings in its own unit,
  -- unless another meter already does.
  v_unit := coalesce(create_maintenance_meter.asset_unit, v_row."unit");
  if v_row."asset_id" is not null and v_unit ~ '^[a-z][a-z0-9_]{0,40}$' and exists (select 1 from "better_supabase"."assets" s where s."id" = v_row."asset_id" and s."tenant_id" = v_row."tenant_id")
    and (create_maintenance_meter.asset_unit is not null or not exists (
      select 1 from "better_supabase"."maintenance_meters" x where x."asset_id" = v_row."asset_id" and x."asset_unit" = v_unit
    )) then
    perform "better_supabase"."set_meter_asset_unit"(v_row."id", v_unit);
    select * into v_row from "better_supabase"."maintenance_meters" x where x."id" = v_row."id";
  elsif nullif(create_maintenance_meter.asset_unit, '') is not null then
    raise exception 'asset_unit needs an asset of this organization and a unit in lower case' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'unit', v_row."unit", 'assetId', v_row."asset_id", 'reading', v_row."reading"::text, 'total', (v_row."reading" + v_row."carried")::text, 'assetUnit', v_row."asset_unit", 'readAt', v_row."read_at", 'createdAt', v_row."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_maintenance_plan (
  tenant uuid,
  input  jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."maintenance_plans";
  v_title text;
  v_kind text;
  v_days integer;
  v_lead integer;
  v_value numeric;
  v_meter uuid;
  v_asset uuid;
  v_priority text;
  v_rrule text;
  v_dtstart timestamptz;
  v_tz text;
  v_required text[] := '{}';
  v_reading numeric;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_maintenance_plan.tenant is not null and coalesce(better_supabase.can('tenant', create_maintenance_plan.tenant, 'maintenance.manage'), false))) then
    raise exception 'not allowed to manage maintenance plans' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  if jsonb_typeof(create_maintenance_plan.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  begin
    v_title := trim(create_maintenance_plan.input ->> 'title');
    v_kind := create_maintenance_plan.input ->> 'kind';
    v_days := (create_maintenance_plan.input ->> 'everyDays')::integer;
    v_lead := (create_maintenance_plan.input ->> 'leadDays')::integer;
    v_value := (create_maintenance_plan.input ->> 'everyValue')::numeric;
    v_meter := nullif(create_maintenance_plan.input ->> 'meterId', '')::uuid;
    v_asset := nullif(create_maintenance_plan.input ->> 'assetId', '')::uuid;
    v_priority := coalesce(nullif(create_maintenance_plan.input ->> 'priority', ''), 'normal');
    v_rrule := nullif(trim(create_maintenance_plan.input ->> 'rrule'), '');
    v_dtstart := (create_maintenance_plan.input ->> 'dtstart')::timestamptz;
    v_tz := coalesce(nullif(trim(create_maintenance_plan.input ->> 'tz'), ''), 'UTC');
    if create_maintenance_plan.input ? 'requiredQualifications' then
      if jsonb_typeof(create_maintenance_plan.input -> 'requiredQualifications') is distinct from 'array' then
        raise exception 'requiredQualifications is a list of qualification type keys' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
      end if;
      select coalesce(array_agg(distinct k), '{}') into v_required from jsonb_array_elements_text(create_maintenance_plan.input -> 'requiredQualifications') k;
    end if;
  exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or invalid_parameter_value then
    raise exception 'everyDays, leadDays and everyValue are numbers, meterId and assetId are ids, dtstart is a timestamp and requiredQualifications holds keys' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end;
  if coalesce(length(v_title), 0) not between 1 and 200 then
    raise exception 'a plan needs a title of 1 to 200 characters' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'time' and (v_days is null or v_days < 1 or v_meter is not null or v_value is not null) then
    raise exception 'a time plan needs everyDays of at least 1 and no meter' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'meter' and (v_meter is null or v_value is null or v_value <= 0 or v_days is not null) then
    raise exception 'a meter plan needs a meterId and an everyValue above 0' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'time_or_meter' and (v_days is null or v_days < 1 or v_meter is null or v_value is null or v_value <= 0) then
    raise exception 'a time_or_meter plan needs everyDays of at least 1, a meterId and an everyValue above 0' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'rrule' and (v_rrule is null or v_dtstart is null or v_days is not null or v_meter is not null or v_value is not null) then
    raise exception 'a calendar plan needs an rrule and a dtstart, and no everyDays or meter' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind in ('time', 'meter', 'time_or_meter') and (v_rrule is not null or v_dtstart is not null) then
    raise exception 'only a plan of kind rrule takes an rrule and a dtstart' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'rrule' and (length(v_rrule) > 500 or v_rrule !~* '(^|[:;])FREQ=(DAILY|WEEKLY|MONTHLY|YEARLY)(;|$)') then
    raise exception 'the rrule needs FREQ of DAILY, WEEKLY, MONTHLY or YEARLY and at most 500 characters' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'rrule' and not exists (select 1 from pg_catalog.pg_timezone_names n where n.name = v_tz) then
    raise exception 'tz is an IANA time zone name' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_lead is not null and v_lead not between 0 and 365 then
    raise exception 'leadDays is 0 to 365 days' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind is null or v_kind not in ('time', 'meter', 'rrule', 'time_or_meter') then
    raise exception 'the kind is time, meter, rrule or time_or_meter' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if exists (
    select 1 from unnest(v_required) k
    where not exists (
      select 1 from "better_supabase"."qualification_types" o
      where o."tenant_id" = create_maintenance_plan.tenant and o."key" = k and o."archived_at" is null
    )
  ) then
    raise exception 'every required qualification is a qualification type key of this organization' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_priority not in ('low', 'normal', 'high', 'urgent') then
    raise exception 'the priority is low, normal, high or urgent' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_meter is not null then
    select (z."reading" + z."carried") into v_reading from "better_supabase"."maintenance_meters" z
    where z."id" = v_meter and z."tenant_id" = create_maintenance_plan.tenant;
    if not found then
      raise exception 'no such meter' using errcode = 'P0002', hint = 'MAINTENANCE_METER_NOT_FOUND';
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_maintenance_plan_create"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using create_maintenance_plan.tenant, create_maintenance_plan.input;
    end if;
  end;
  begin
    insert into "better_supabase"."maintenance_plans" ("tenant_id", "title", "asset_id", "kind", "every_days", "meter_id", "every_value", "priority", "last_done_value", "rrule", "dtstart", "tz", "required_qualifications", "lead_days", "next_due_at", "created_by")
    values (create_maintenance_plan.tenant, v_title, v_asset, v_kind, v_days, v_meter, v_value, v_priority, v_reading,
      v_rrule, v_dtstart, v_tz, v_required, coalesce(v_lead, 0),
      case v_kind
        when 'time' then now() + v_days * interval '1 day'
        when 'time_or_meter' then now() + v_days * interval '1 day'
        when 'rrule' then "better_supabase"."maintenance_next_occurrence"(v_dtstart, v_tz, v_rrule, now())
      end, auth.uid())
    returning * into v_row;
  if create_maintenance_plan.input ? 'parts' then
    if jsonb_typeof(create_maintenance_plan.input -> 'parts') is distinct from 'array' then
      raise exception 'parts must be a list' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
    end if;
    delete from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = v_row."id";
    insert into "better_supabase"."maintenance_plan_parts" ("tenant_id", "plan_id", "name", "quantity", "variant_id")
    select v_row."tenant_id", v_row."id", trim(e ->> 'name'), coalesce((e ->> 'quantity')::numeric, 1), nullif(e ->> 'variantId', '')::uuid
    from jsonb_array_elements(create_maintenance_plan.input -> 'parts') e;
  end if;
  exception when check_violation or not_null_violation or invalid_text_representation then
    raise exception 'a part needs a name of 1 to 200 characters and a quantity above 0' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end;
  perform "better_supabase".emit_event('maintenance_plan.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'kind', v_row."kind", 'status', v_row."status"), 'maintenance-plans/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/maintenance');
  perform better_supabase.audit_event(
    event_type => 'maintenance_plan.created',
    category => 'data',
    target_type => 'maintenance_plan',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'maintenance plan created',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'kind', v_row."kind", 'status', v_row."status")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_maintenance_plan_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'everyDays', v_row."every_days", 'meterId', v_row."meter_id", 'everyValue', v_row."every_value"::text, 'priority', v_row."priority", 'status', v_row."status", 'lastDoneAt', v_row."last_done_at", 'lastDoneValue', v_row."last_done_value"::text, 'nextDueAt', v_row."next_due_at", 'workOrderId', v_row."work_order_id", 'rrule', v_row."rrule", 'dtstart', v_row."dtstart", 'tz', v_row."tz", 'requiredQualifications', to_jsonb(v_row."required_qualifications"), 'leadDays', v_row."lead_days", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'due', (v_row."status" = 'active' and v_row."archived_at" is null and v_row."work_order_id" is null and (
      (v_row."kind" in ('time', 'rrule', 'time_or_meter') and v_row."next_due_at" - v_row."lead_days" * interval '1 day' <= now())
      or (v_row."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = v_row."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(v_row."last_done_value", 0) + v_row."every_value"
      ))
    )),
    'nextDueValue', case when v_row."kind" in ('meter', 'time_or_meter') then (select (coalesce(v_row."last_done_value", 0) + v_row."every_value" - z."carried")::text from "better_supabase"."maintenance_meters" z where z."id" = v_row."meter_id") end,
    'meterReading', (select z."reading"::text from "better_supabase"."maintenance_meters" z where z."id" = v_row."meter_id"),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name", 'quantity', y."quantity"::text, 'variantId', y."variant_id") order by y."name", y."id")
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = v_row."id"
    ), '[]'::jsonb));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.follow_asset_readings (
  meter_id   uuid,
  asset_unit text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."maintenance_meters";
begin
  select * into v_row from "better_supabase"."maintenance_meters" x where x."id" = follow_asset_readings.meter_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.read'), false))) then
    raise exception 'no such meter' using errcode = 'P0002', hint = 'MAINTENANCE_METER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.manage'), false))) then
    raise exception 'not allowed to manage maintenance plans' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  if follow_asset_readings.asset_unit is not null and (
    v_row."asset_id" is null or follow_asset_readings.asset_unit !~ '^[a-z][a-z0-9_]{0,40}$'
    or not exists (select 1 from "better_supabase"."assets" s where s."id" = v_row."asset_id" and s."tenant_id" = v_row."tenant_id")
  ) then
    raise exception 'asset_unit needs an asset of this organization and a unit in lower case' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  perform "better_supabase"."set_meter_asset_unit"(v_row."id", follow_asset_readings.asset_unit);
  select * into v_row from "better_supabase"."maintenance_meters" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'unit', v_row."unit", 'assetId', v_row."asset_id", 'reading', v_row."reading"::text, 'total', (v_row."reading" + v_row."carried")::text, 'assetUnit', v_row."asset_unit", 'readAt', v_row."read_at", 'createdAt', v_row."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.generate_maintenance_work_orders (
  tenant uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_plan "better_supabase"."maintenance_plans";
  v_view jsonb;
  v_order jsonb;
  v_part record;
  v_made jsonb := '[]'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (generate_maintenance_work_orders.tenant is not null and coalesce(better_supabase.can('tenant', generate_maintenance_work_orders.tenant, 'maintenance.manage'), false))) then
    raise exception 'not allowed to manage maintenance plans' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  for v_plan in
    select * from "better_supabase"."maintenance_plans" x
    where x."tenant_id" = generate_maintenance_work_orders.tenant and x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null
    order by x."next_due_at" nulls last, x."id"
    for update
  loop
    v_view := jsonb_build_object('id', v_plan."id", 'organizationId', v_plan."tenant_id", 'title', v_plan."title", 'kind', v_plan."kind", 'assetId', v_plan."asset_id", 'everyDays', v_plan."every_days", 'meterId', v_plan."meter_id", 'everyValue', v_plan."every_value"::text, 'priority', v_plan."priority", 'status', v_plan."status", 'lastDoneAt', v_plan."last_done_at", 'lastDoneValue', v_plan."last_done_value"::text, 'nextDueAt', v_plan."next_due_at", 'workOrderId', v_plan."work_order_id", 'rrule', v_plan."rrule", 'dtstart', v_plan."dtstart", 'tz', v_plan."tz", 'requiredQualifications', to_jsonb(v_plan."required_qualifications"), 'leadDays', v_plan."lead_days", 'archivedAt', v_plan."archived_at", 'createdAt', v_plan."created_at", 'updatedAt', v_plan."updated_at") || jsonb_build_object(
    'due', (v_plan."status" = 'active' and v_plan."archived_at" is null and v_plan."work_order_id" is null and (
      (v_plan."kind" in ('time', 'rrule', 'time_or_meter') and v_plan."next_due_at" - v_plan."lead_days" * interval '1 day' <= now())
      or (v_plan."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = v_plan."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(v_plan."last_done_value", 0) + v_plan."every_value"
      ))
    )),
    'nextDueValue', case when v_plan."kind" in ('meter', 'time_or_meter') then (select (coalesce(v_plan."last_done_value", 0) + v_plan."every_value" - z."carried")::text from "better_supabase"."maintenance_meters" z where z."id" = v_plan."meter_id") end,
    'meterReading', (select z."reading"::text from "better_supabase"."maintenance_meters" z where z."id" = v_plan."meter_id"),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name", 'quantity', y."quantity"::text, 'variantId', y."variant_id") order by y."name", y."id")
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = v_plan."id"
    ), '[]'::jsonb));
    continue when not (v_view ->> 'due')::boolean;
    v_order := "better_supabase"."create_work_order"(
      tenant => v_plan."tenant_id",
      title => v_plan."title",
      priority => v_plan."priority",
      asset_id => v_plan."asset_id");
    for v_part in
      select y."name" as name, y."quantity" as quantity, y."variant_id" as variant
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = v_plan."id" order by y."name", y."id"
    loop
      perform "better_supabase"."record_work_order_part"(
        work_order_id => (v_order ->> 'id')::uuid,
        name => v_part.name,
        quantity => v_part.quantity,
        asset_id => v_plan."asset_id",
        variant_id => v_part.variant);
    end loop;
    update "better_supabase"."maintenance_plans" x set "work_order_id" = (v_order ->> 'id')::uuid, "updated_at" = now()
    where x."id" = v_plan."id"
    returning * into v_plan;
    perform "better_supabase".emit_event('maintenance_plan.triggered', jsonb_build_object('organizationId', v_plan."tenant_id", 'id', v_plan."id", 'title', v_plan."title", 'kind', v_plan."kind", 'status', v_plan."status", 'workOrderId', v_plan."work_order_id"), 'maintenance-plans/' || v_plan."id"::text, (v_plan."tenant_id")::text, null, 'better-supabase/maintenance');
  perform better_supabase.audit_event(
    event_type => 'maintenance_plan.triggered',
    category => 'data',
    target_type => 'maintenance_plan',
    record_id => v_plan."id"::text,
    target_label => v_plan."title",
    summary => 'maintenance work order opened',
    tenant => (v_plan."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_plan."tenant_id", 'id', v_plan."id", 'title', v_plan."title", 'kind', v_plan."kind", 'status', v_plan."status", 'workOrderId', v_plan."work_order_id")
  );
    v_made := v_made || jsonb_build_array(jsonb_build_object('planId', v_plan."id", 'workOrderId', v_plan."work_order_id"));
  end loop;
  return v_made;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_maintenance_meter (
  meter_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_row jsonb;
begin
  select x."tenant_id", jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'unit', x."unit", 'assetId', x."asset_id", 'reading', x."reading"::text, 'total', (x."reading" + x."carried")::text, 'assetUnit', x."asset_unit", 'readAt', x."read_at", 'createdAt', x."created_at")
    into v_tenant, v_row
    from "better_supabase"."maintenance_meters" x
    where x."id" = get_maintenance_meter.meter_id;
  if v_row is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'maintenance.read'), false))) then
    return null;
  end if;
  return v_row;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_maintenance_plan (
  plan_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."maintenance_plans";
begin
  select * into v_row from "better_supabase"."maintenance_plans" x where x."id" = get_maintenance_plan.plan_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.read'), false))) then
    raise exception 'no such maintenance plan' using errcode = 'P0002', hint = 'MAINTENANCE_PLAN_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'everyDays', v_row."every_days", 'meterId', v_row."meter_id", 'everyValue', v_row."every_value"::text, 'priority', v_row."priority", 'status', v_row."status", 'lastDoneAt', v_row."last_done_at", 'lastDoneValue', v_row."last_done_value"::text, 'nextDueAt', v_row."next_due_at", 'workOrderId', v_row."work_order_id", 'rrule', v_row."rrule", 'dtstart', v_row."dtstart", 'tz', v_row."tz", 'requiredQualifications', to_jsonb(v_row."required_qualifications"), 'leadDays', v_row."lead_days", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'due', (v_row."status" = 'active' and v_row."archived_at" is null and v_row."work_order_id" is null and (
      (v_row."kind" in ('time', 'rrule', 'time_or_meter') and v_row."next_due_at" - v_row."lead_days" * interval '1 day' <= now())
      or (v_row."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = v_row."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(v_row."last_done_value", 0) + v_row."every_value"
      ))
    )),
    'nextDueValue', case when v_row."kind" in ('meter', 'time_or_meter') then (select (coalesce(v_row."last_done_value", 0) + v_row."every_value" - z."carried")::text from "better_supabase"."maintenance_meters" z where z."id" = v_row."meter_id") end,
    'meterReading', (select z."reading"::text from "better_supabase"."maintenance_meters" z where z."id" = v_row."meter_id"),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name", 'quantity', y."quantity"::text, 'variantId', y."variant_id") order by y."name", y."id")
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = v_row."id"
    ), '[]'::jsonb));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_maintenance_meters (
  tenant uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_maintenance_meters.tenant is not null and coalesce(better_supabase.can('tenant', list_maintenance_meters.tenant, 'maintenance.read'), false))) then
    raise exception 'not allowed to read maintenance' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'unit', x."unit", 'assetId', x."asset_id", 'reading', x."reading"::text, 'total', (x."reading" + x."carried")::text, 'assetUnit', x."asset_unit", 'readAt', x."read_at", 'createdAt', x."created_at") order by x."name", x."id")
    from "better_supabase"."maintenance_meters" x where x."tenant_id" = list_maintenance_meters.tenant
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_maintenance_plans (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_maintenance_plans.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_maintenance_plans.tenant is not null and coalesce(better_supabase.can('tenant', list_maintenance_plans.tenant, 'maintenance.read'), false))) then
    raise exception 'not allowed to read maintenance' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."maintenance_plans" x
      where x."tenant_id" = list_maintenance_plans.tenant
        and (v_search is null or x."title" ilike v_search)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'due') = 'array' then v_filters #>> '{due,0}' else v_filters ->> 'due' end, '') = 'true', false) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and ((nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '') is null and nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '') is null) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now() + coalesce(nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '')::integer, 0) * interval '1 day')
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + coalesce(nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '')::numeric, 0) >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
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
      select 1 from "better_supabase"."maintenance_plans" x
      where x."tenant_id" = list_maintenance_plans.tenant
        and (v_search is null or x."title" ilike v_search)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'due') = 'array' then v_filters #>> '{due,0}' else v_filters ->> 'due' end, '') = 'true', false) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and ((nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '') is null and nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '') is null) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now() + coalesce(nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '')::integer, 0) * interval '1 day')
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + coalesce(nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '')::numeric, 0) >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('nextDueAt', 'title') then
    raise exception 'sort is one of nextDueAt, title' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'kind', x."kind", 'assetId', x."asset_id", 'everyDays', x."every_days", 'meterId', x."meter_id", 'everyValue', x."every_value"::text, 'priority', x."priority", 'status', x."status", 'lastDoneAt', x."last_done_at", 'lastDoneValue', x."last_done_value"::text, 'nextDueAt', x."next_due_at", 'workOrderId', x."work_order_id", 'rrule', x."rrule", 'dtstart', x."dtstart", 'tz', x."tz", 'requiredQualifications', to_jsonb(x."required_qualifications"), 'leadDays', x."lead_days", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object(
    'due', (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )),
    'nextDueValue', case when x."kind" in ('meter', 'time_or_meter') then (select (coalesce(x."last_done_value", 0) + x."every_value" - z."carried")::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id") end,
    'meterReading', (select z."reading"::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id"),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name", 'quantity', y."quantity"::text, 'variantId', y."variant_id") order by y."name", y."id")
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = x."id"
    ), '[]'::jsonb)) as j, jsonb_build_array((coalesce(x."next_due_at", 'infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_plans" x
      where x."tenant_id" = list_maintenance_plans.tenant
        and (v_search is null or x."title" ilike v_search)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'due') = 'array' then v_filters #>> '{due,0}' else v_filters ->> 'due' end, '') = 'true', false) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and ((nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '') is null and nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '') is null) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now() + coalesce(nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '')::integer, 0) * interval '1 day')
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + coalesce(nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '')::numeric, 0) >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_after is null or (coalesce(x."next_due_at", 'infinity'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."next_due_at", 'infinity'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'kind', x."kind", 'assetId', x."asset_id", 'everyDays', x."every_days", 'meterId', x."meter_id", 'everyValue', x."every_value"::text, 'priority', x."priority", 'status', x."status", 'lastDoneAt', x."last_done_at", 'lastDoneValue', x."last_done_value"::text, 'nextDueAt', x."next_due_at", 'workOrderId', x."work_order_id", 'rrule', x."rrule", 'dtstart', x."dtstart", 'tz', x."tz", 'requiredQualifications', to_jsonb(x."required_qualifications"), 'leadDays', x."lead_days", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object(
    'due', (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )),
    'nextDueValue', case when x."kind" in ('meter', 'time_or_meter') then (select (coalesce(x."last_done_value", 0) + x."every_value" - z."carried")::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id") end,
    'meterReading', (select z."reading"::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id"),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name", 'quantity', y."quantity"::text, 'variantId', y."variant_id") order by y."name", y."id")
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = x."id"
    ), '[]'::jsonb)) as j, jsonb_build_array((coalesce(x."next_due_at", 'infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_plans" x
      where x."tenant_id" = list_maintenance_plans.tenant
        and (v_search is null or x."title" ilike v_search)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'due') = 'array' then v_filters #>> '{due,0}' else v_filters ->> 'due' end, '') = 'true', false) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and ((nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '') is null and nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '') is null) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now() + coalesce(nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '')::integer, 0) * interval '1 day')
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + coalesce(nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '')::numeric, 0) >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_after is null or (coalesce(x."next_due_at", 'infinity'::timestamptz) <= (v_after ->> 0)::timestamptz and ((coalesce(x."next_due_at", 'infinity'::timestamptz) < (v_after ->> 0)::timestamptz) or (coalesce(x."next_due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."next_due_at", 'infinity'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'nextDueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'kind', x."kind", 'assetId', x."asset_id", 'everyDays', x."every_days", 'meterId', x."meter_id", 'everyValue', x."every_value"::text, 'priority', x."priority", 'status', x."status", 'lastDoneAt', x."last_done_at", 'lastDoneValue', x."last_done_value"::text, 'nextDueAt', x."next_due_at", 'workOrderId', x."work_order_id", 'rrule', x."rrule", 'dtstart', x."dtstart", 'tz', x."tz", 'requiredQualifications', to_jsonb(x."required_qualifications"), 'leadDays', x."lead_days", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object(
    'due', (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )),
    'nextDueValue', case when x."kind" in ('meter', 'time_or_meter') then (select (coalesce(x."last_done_value", 0) + x."every_value" - z."carried")::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id") end,
    'meterReading', (select z."reading"::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id"),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name", 'quantity', y."quantity"::text, 'variantId', y."variant_id") order by y."name", y."id")
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = x."id"
    ), '[]'::jsonb)) as j, jsonb_build_array((coalesce(x."next_due_at", 'infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_plans" x
      where x."tenant_id" = list_maintenance_plans.tenant
        and (v_search is null or x."title" ilike v_search)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'due') = 'array' then v_filters #>> '{due,0}' else v_filters ->> 'due' end, '') = 'true', false) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and ((nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '') is null and nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '') is null) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now() + coalesce(nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '')::integer, 0) * interval '1 day')
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + coalesce(nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '')::numeric, 0) >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_after is null or (coalesce(x."next_due_at", 'infinity'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."next_due_at", 'infinity'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'nextDueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'kind', x."kind", 'assetId', x."asset_id", 'everyDays', x."every_days", 'meterId', x."meter_id", 'everyValue', x."every_value"::text, 'priority', x."priority", 'status', x."status", 'lastDoneAt', x."last_done_at", 'lastDoneValue', x."last_done_value"::text, 'nextDueAt', x."next_due_at", 'workOrderId', x."work_order_id", 'rrule', x."rrule", 'dtstart', x."dtstart", 'tz', x."tz", 'requiredQualifications', to_jsonb(x."required_qualifications"), 'leadDays', x."lead_days", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object(
    'due', (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )),
    'nextDueValue', case when x."kind" in ('meter', 'time_or_meter') then (select (coalesce(x."last_done_value", 0) + x."every_value" - z."carried")::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id") end,
    'meterReading', (select z."reading"::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id"),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name", 'quantity', y."quantity"::text, 'variantId', y."variant_id") order by y."name", y."id")
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = x."id"
    ), '[]'::jsonb)) as j, jsonb_build_array((coalesce(x."next_due_at", 'infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_plans" x
      where x."tenant_id" = list_maintenance_plans.tenant
        and (v_search is null or x."title" ilike v_search)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'due') = 'array' then v_filters #>> '{due,0}' else v_filters ->> 'due' end, '') = 'true', false) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and ((nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '') is null and nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '') is null) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now() + coalesce(nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '')::integer, 0) * interval '1 day')
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + coalesce(nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '')::numeric, 0) >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_after is null or (coalesce(x."next_due_at", 'infinity'::timestamptz) <= (v_after ->> 0)::timestamptz and ((coalesce(x."next_due_at", 'infinity'::timestamptz) < (v_after ->> 0)::timestamptz) or (coalesce(x."next_due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."next_due_at", 'infinity'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'kind', x."kind", 'assetId', x."asset_id", 'everyDays', x."every_days", 'meterId', x."meter_id", 'everyValue', x."every_value"::text, 'priority', x."priority", 'status', x."status", 'lastDoneAt', x."last_done_at", 'lastDoneValue', x."last_done_value"::text, 'nextDueAt', x."next_due_at", 'workOrderId', x."work_order_id", 'rrule', x."rrule", 'dtstart', x."dtstart", 'tz', x."tz", 'requiredQualifications', to_jsonb(x."required_qualifications"), 'leadDays', x."lead_days", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object(
    'due', (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )),
    'nextDueValue', case when x."kind" in ('meter', 'time_or_meter') then (select (coalesce(x."last_done_value", 0) + x."every_value" - z."carried")::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id") end,
    'meterReading', (select z."reading"::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id"),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name", 'quantity', y."quantity"::text, 'variantId', y."variant_id") order by y."name", y."id")
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = x."id"
    ), '[]'::jsonb)) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_plans" x
      where x."tenant_id" = list_maintenance_plans.tenant
        and (v_search is null or x."title" ilike v_search)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'due') = 'array' then v_filters #>> '{due,0}' else v_filters ->> 'due' end, '') = 'true', false) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and ((nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '') is null and nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '') is null) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now() + coalesce(nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '')::integer, 0) * interval '1 day')
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + coalesce(nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '')::numeric, 0) >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_after is null or (x."title", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."title" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'title', x."title", 'kind', x."kind", 'assetId', x."asset_id", 'everyDays', x."every_days", 'meterId', x."meter_id", 'everyValue', x."every_value"::text, 'priority', x."priority", 'status', x."status", 'lastDoneAt', x."last_done_at", 'lastDoneValue', x."last_done_value"::text, 'nextDueAt', x."next_due_at", 'workOrderId', x."work_order_id", 'rrule', x."rrule", 'dtstart', x."dtstart", 'tz', x."tz", 'requiredQualifications', to_jsonb(x."required_qualifications"), 'leadDays', x."lead_days", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") || jsonb_build_object(
    'due', (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )),
    'nextDueValue', case when x."kind" in ('meter', 'time_or_meter') then (select (coalesce(x."last_done_value", 0) + x."every_value" - z."carried")::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id") end,
    'meterReading', (select z."reading"::text from "better_supabase"."maintenance_meters" z where z."id" = x."meter_id"),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name", 'quantity', y."quantity"::text, 'variantId', y."variant_id") order by y."name", y."id")
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = x."id"
    ), '[]'::jsonb)) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_plans" x
      where x."tenant_id" = list_maintenance_plans.tenant
        and (v_search is null or x."title" ilike v_search)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'due') = 'array' then v_filters #>> '{due,0}' else v_filters ->> 'due' end, '') = 'true', false) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and ((nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '') is null and nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '') is null) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now() + coalesce(nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '')::integer, 0) * interval '1 day')
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + coalesce(nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '')::numeric, 0) >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_after is null or (x."title" <= (v_after ->> 0)::text and ((x."title" < (v_after ->> 0)::text) or (x."title" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."title" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."maintenance_plans" x
      where x."tenant_id" = list_maintenance_plans.tenant
        and (v_search is null or x."title" ilike v_search)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'due') = 'array' then v_filters #>> '{due,0}' else v_filters ->> 'due' end, '') = 'true', false) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now())
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and ((nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '') is null and nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '') is null) or (x."status" = 'active' and x."archived_at" is null and x."work_order_id" is null and (
      (x."kind" in ('time', 'rrule', 'time_or_meter') and x."next_due_at" - x."lead_days" * interval '1 day' <= now() + coalesce(nullif(case when jsonb_typeof(v_filters -> 'dueWithinDays') = 'array' then v_filters #>> '{dueWithinDays,0}' else v_filters ->> 'dueWithinDays' end, '')::integer, 0) * interval '1 day')
      or (x."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = x."meter_id" and (z."reading" + z."carried") + coalesce(nullif(case when jsonb_typeof(v_filters -> 'meterMargin') = 'array' then v_filters #>> '{meterMargin,0}' else v_filters ->> 'meterMargin' end, '')::numeric, 0) >= coalesce(x."last_done_value", 0) + x."every_value"
      ))
    )))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_meter_readings (
  meter_id uuid,
  filters  jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_meter_readings.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
begin
  if not exists (
    select 1 from "better_supabase"."maintenance_meters" x where x."id" = list_meter_readings.meter_id and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (x."tenant_id" is not null and coalesce(better_supabase.can('tenant', x."tenant_id", 'maintenance.read'), false)))
  ) then
    raise exception 'no such meter' using errcode = 'P0002', hint = 'MAINTENANCE_METER_NOT_FOUND';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'meterId', x."meter_id", 'value', x."value"::text, 'readAt', x."read_at", 'readBy', x."read_by", 'replaced', x."replaced", 'reason', x."reason", 'correctsId', x."corrects_id", 'voidedAt', x."voided_at", 'voidedBy', x."voided_by") as j, jsonb_build_array((x."read_at")::text, (coalesce(x."created_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_meter_readings" x
      where x."meter_id" = list_meter_readings.meter_id
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'voided') = 'array' then v_filters #>> '{voided,0}' else v_filters ->> 'voided' end, '') = 'true', false) or x."voided_at" is null)
        and (v_after is null or (x."read_at" <= (v_after ->> 0)::timestamptz and ((x."read_at" < (v_after ->> 0)::timestamptz) or (x."read_at" = (v_after ->> 0)::timestamptz and coalesce(x."created_at", '-infinity'::timestamptz) < (v_after ->> 1)::timestamptz) or (x."read_at" = (v_after ->> 0)::timestamptz and coalesce(x."created_at", '-infinity'::timestamptz) = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."read_at" desc, coalesce(x."created_at", '-infinity'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."maintenance_meter_readings" x
      where x."meter_id" = list_meter_readings.meter_id
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'voided') = 'array' then v_filters #>> '{voided,0}' else v_filters ->> 'voided' end, '') = 'true', false) or x."voided_at" is null)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.maintenance_asset_reading()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_meter "better_supabase"."maintenance_meters";
  v_row "better_supabase"."maintenance_meter_readings";
begin
  if tg_op = 'INSERT' then
    select * into v_meter from "better_supabase"."maintenance_meters" x
    where x."asset_id" = new."asset_id" and x."asset_unit" = new."unit" and x."tenant_id" = new."tenant_id"
    for update;
    if not found or new."value" < 0
        or exists (select 1 from "better_supabase"."maintenance_meter_readings" x where x."asset_reading_id" = new."id") then
      return null;
    end if;
    insert into "better_supabase"."maintenance_meter_readings" ("tenant_id", "meter_id", "value", "read_at", "read_by", "reason", "asset_reading_id")
    values (v_meter."tenant_id", v_meter."id", new."value", new."read_at", auth.uid(), new."reason", new."id");
    if new."value" >= v_meter."reading" and new."read_at" >= coalesce(v_meter."read_at", '-infinity'::timestamptz) then
      update "better_supabase"."maintenance_meters" x set "reading" = new."value", "read_at" = new."read_at"
      where x."id" = v_meter."id";
    else
      perform "better_supabase"."refresh_maintenance_meter"(v_meter."id");
    end if;
    if not better_supabase.import_run() is not null then
      perform "better_supabase".emit_event('maintenance_meter_reading.recorded', jsonb_build_object('organizationId', v_meter."tenant_id", 'meterId', v_meter."id", 'value', new."value"::text, 'readAt', new."read_at"), 'maintenance-meters/' || v_meter."id"::text, (v_meter."tenant_id")::text, null, 'better-supabase/maintenance');
    end if;
    return null;
  end if;
  for v_row in select * from "better_supabase"."maintenance_meter_readings" x where x."asset_reading_id" = old."id" loop
    if tg_op = 'DELETE' then
      if exists (select 1 from "better_supabase"."assets" x where x."id" = old."asset_id") then
        delete from "better_supabase"."maintenance_meter_readings" x where x."id" = v_row."id";
      else
        update "better_supabase"."maintenance_meter_readings" x set "asset_reading_id" = null where x."id" = v_row."id";
        continue;
      end if;
    elsif new."value" >= 0 and (v_row."value", v_row."read_at") is distinct from (new."value", new."read_at") then
      update "better_supabase"."maintenance_meter_readings" x set "value" = new."value", "read_at" = new."read_at", "reason" = new."reason"
      where x."id" = v_row."id";
    else
      continue;
    end if;
    perform "better_supabase"."refresh_maintenance_meter"(v_row."meter_id");
  end loop;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.maintenance_work_order_closed()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_plan "better_supabase"."maintenance_plans";
  v_done timestamptz;
  v_reading numeric;
begin
  select * into v_plan from "better_supabase"."maintenance_plans" x where x."work_order_id" = new."id" for update;
  if not found then
    return new;
  end if;
  if new."status"::text = 'cancelled' then
    update "better_supabase"."maintenance_plans" x set "work_order_id" = null, "updated_at" = now() where x."id" = v_plan."id";
    return new;
  end if;
  v_done := coalesce(new."completed_at", now());
  select (z."reading" + z."carried") into v_reading from "better_supabase"."maintenance_meters" z where z."id" = v_plan."meter_id";
  update "better_supabase"."maintenance_plans" x set
    "work_order_id" = null,
    "last_done_at" = v_done,
    "last_done_value" = v_reading,
    "next_due_at" = case x."kind"
      when 'time' then v_done + x."every_days" * interval '1 day'
      when 'time_or_meter' then v_done + x."every_days" * interval '1 day'
      -- Done early counts for the occurrence it was due on; done late skips the missed ones.
      when 'rrule' then "better_supabase"."maintenance_next_occurrence"(x."dtstart", x."tz", x."rrule", greatest(v_done, coalesce(x."next_due_at", v_done)))
    end,
    "updated_at" = now()
  where x."id" = v_plan."id"
  returning * into v_plan;
  perform "better_supabase".emit_event('maintenance_plan.completed', jsonb_build_object('organizationId', v_plan."tenant_id", 'id', v_plan."id", 'title', v_plan."title", 'kind', v_plan."kind", 'status', v_plan."status", 'workOrderId', new."id"), 'maintenance-plans/' || v_plan."id"::text, (v_plan."tenant_id")::text, null, 'better-supabase/maintenance');
  perform better_supabase.audit_event(
    event_type => 'maintenance_plan.completed',
    category => 'data',
    target_type => 'maintenance_plan',
    record_id => v_plan."id"::text,
    target_label => v_plan."title",
    summary => 'maintenance work order done',
    tenant => (v_plan."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_plan."tenant_id", 'id', v_plan."id", 'title', v_plan."title", 'kind', v_plan."kind", 'status', v_plan."status", 'workOrderId', new."id")
  );
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.page_maintenance_meters (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_maintenance_meters.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_maintenance_meters.tenant is not null and coalesce(better_supabase.can('tenant', page_maintenance_meters.tenant, 'maintenance.read'), false))) then
    raise exception 'not allowed to read maintenance' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('unit', 'assetId') then
      raise exception 'facet is one of unit, assetId' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'unit' then (x."unit")::text when 'assetId' then (x."asset_id"::text)::text end) as v
      from "better_supabase"."maintenance_meters" x
      where x."tenant_id" = page_maintenance_meters.tenant
        and (not (v_filters -> 'unit' is not null and jsonb_typeof(v_filters -> 'unit') <> 'null' and not (jsonb_typeof(v_filters -> 'unit') = 'array' and jsonb_array_length(v_filters -> 'unit') = 0)) or (x."unit")::text = any((case when jsonb_typeof(v_filters -> 'unit') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'unit')) else array[v_filters ->> 'unit'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (v_search is null or x."name" ilike v_search)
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
      select 1 from "better_supabase"."maintenance_meters" x
      where x."tenant_id" = page_maintenance_meters.tenant
        and (not (v_filters -> 'unit' is not null and jsonb_typeof(v_filters -> 'unit') <> 'null' and not (jsonb_typeof(v_filters -> 'unit') = 'array' and jsonb_array_length(v_filters -> 'unit') = 0)) or (x."unit")::text = any((case when jsonb_typeof(v_filters -> 'unit') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'unit')) else array[v_filters ->> 'unit'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'readAt') then
    raise exception 'sort is one of name, readAt' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'unit', x."unit", 'assetId', x."asset_id", 'reading', x."reading"::text, 'total', (x."reading" + x."carried")::text, 'assetUnit', x."asset_unit", 'readAt', x."read_at", 'createdAt', x."created_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_meters" x
      where x."tenant_id" = page_maintenance_meters.tenant
        and (not (v_filters -> 'unit' is not null and jsonb_typeof(v_filters -> 'unit') <> 'null' and not (jsonb_typeof(v_filters -> 'unit') = 'array' and jsonb_array_length(v_filters -> 'unit') = 0)) or (x."unit")::text = any((case when jsonb_typeof(v_filters -> 'unit') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'unit')) else array[v_filters ->> 'unit'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'unit', x."unit", 'assetId', x."asset_id", 'reading', x."reading"::text, 'total', (x."reading" + x."carried")::text, 'assetUnit', x."asset_unit", 'readAt', x."read_at", 'createdAt', x."created_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_meters" x
      where x."tenant_id" = page_maintenance_meters.tenant
        and (not (v_filters -> 'unit' is not null and jsonb_typeof(v_filters -> 'unit') <> 'null' and not (jsonb_typeof(v_filters -> 'unit') = 'array' and jsonb_array_length(v_filters -> 'unit') = 0)) or (x."unit")::text = any((case when jsonb_typeof(v_filters -> 'unit') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'unit')) else array[v_filters ->> 'unit'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'unit', x."unit", 'assetId', x."asset_id", 'reading', x."reading"::text, 'total', (x."reading" + x."carried")::text, 'assetUnit', x."asset_unit", 'readAt', x."read_at", 'createdAt', x."created_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_meters" x
      where x."tenant_id" = page_maintenance_meters.tenant
        and (not (v_filters -> 'unit' is not null and jsonb_typeof(v_filters -> 'unit') <> 'null' and not (jsonb_typeof(v_filters -> 'unit') = 'array' and jsonb_array_length(v_filters -> 'unit') = 0)) or (x."unit")::text = any((case when jsonb_typeof(v_filters -> 'unit') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'unit')) else array[v_filters ->> 'unit'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'unit', x."unit", 'assetId', x."asset_id", 'reading', x."reading"::text, 'total', (x."reading" + x."carried")::text, 'assetUnit', x."asset_unit", 'readAt', x."read_at", 'createdAt', x."created_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_meters" x
      where x."tenant_id" = page_maintenance_meters.tenant
        and (not (v_filters -> 'unit' is not null and jsonb_typeof(v_filters -> 'unit') <> 'null' and not (jsonb_typeof(v_filters -> 'unit') = 'array' and jsonb_array_length(v_filters -> 'unit') = 0)) or (x."unit")::text = any((case when jsonb_typeof(v_filters -> 'unit') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'unit')) else array[v_filters ->> 'unit'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'readAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'unit', x."unit", 'assetId', x."asset_id", 'reading', x."reading"::text, 'total', (x."reading" + x."carried")::text, 'assetUnit', x."asset_unit", 'readAt', x."read_at", 'createdAt', x."created_at") as j, jsonb_build_array((coalesce(x."read_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_meters" x
      where x."tenant_id" = page_maintenance_meters.tenant
        and (not (v_filters -> 'unit' is not null and jsonb_typeof(v_filters -> 'unit') <> 'null' and not (jsonb_typeof(v_filters -> 'unit') = 'array' and jsonb_array_length(v_filters -> 'unit') = 0)) or (x."unit")::text = any((case when jsonb_typeof(v_filters -> 'unit') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'unit')) else array[v_filters ->> 'unit'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (coalesce(x."read_at", '-infinity'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."read_at", '-infinity'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'readAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'unit', x."unit", 'assetId', x."asset_id", 'reading', x."reading"::text, 'total', (x."reading" + x."carried")::text, 'assetUnit', x."asset_unit", 'readAt', x."read_at", 'createdAt', x."created_at") as j, jsonb_build_array((coalesce(x."read_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."maintenance_meters" x
      where x."tenant_id" = page_maintenance_meters.tenant
        and (not (v_filters -> 'unit' is not null and jsonb_typeof(v_filters -> 'unit') <> 'null' and not (jsonb_typeof(v_filters -> 'unit') = 'array' and jsonb_array_length(v_filters -> 'unit') = 0)) or (x."unit")::text = any((case when jsonb_typeof(v_filters -> 'unit') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'unit')) else array[v_filters ->> 'unit'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (coalesce(x."read_at", '-infinity'::timestamptz) <= (v_after ->> 0)::timestamptz and ((coalesce(x."read_at", '-infinity'::timestamptz) < (v_after ->> 0)::timestamptz) or (coalesce(x."read_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(x."read_at", '-infinity'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."maintenance_meters" x
      where x."tenant_id" = page_maintenance_meters.tenant
        and (not (v_filters -> 'unit' is not null and jsonb_typeof(v_filters -> 'unit') <> 'null' and not (jsonb_typeof(v_filters -> 'unit') = 'array' and jsonb_array_length(v_filters -> 'unit') = 0)) or (x."unit")::text = any((case when jsonb_typeof(v_filters -> 'unit') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'unit')) else array[v_filters ->> 'unit'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_meter_reading (
  meter_id uuid,
  value    numeric,
  read_at  timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."maintenance_meters";
  v_at timestamptz := coalesce(record_meter_reading.read_at, now());
  v_asset_reading uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."maintenance_meters" x where x."id" = record_meter_reading.meter_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.read'), false))) then
    raise exception 'no such meter' using errcode = 'P0002', hint = 'MAINTENANCE_METER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.record'), false))) then
    raise exception 'not allowed to record meter readings' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  if record_meter_reading.value is null or record_meter_reading.value < 0 then
    raise exception 'a reading is a number of 0 or more' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  -- A device that lost the answer sends the same reading again.
  if record_meter_reading.read_at is not null and exists (
    select 1 from "better_supabase"."maintenance_meter_readings" r where r."meter_id" = v_row."id" and r."read_at" = v_at and r."value" = record_meter_reading.value and r."voided_at" is null
  ) then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'unit', v_row."unit", 'assetId', v_row."asset_id", 'reading', v_row."reading"::text, 'total', (v_row."reading" + v_row."carried")::text, 'assetUnit', v_row."asset_unit", 'readAt', v_row."read_at", 'createdAt', v_row."created_at");
  end if;
  if v_row."read_at" is not null then
    perform "better_supabase"."check_meter_reading"(v_row."id", record_meter_reading.value, v_at, clock_timestamp());
  elsif record_meter_reading.value < v_row."reading" then
    raise exception 'a reading is not below the previous one' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  v_asset_reading := case when v_row."asset_unit" is not null then gen_random_uuid() end;
  insert into "better_supabase"."maintenance_meter_readings" ("tenant_id", "meter_id", "value", "read_at", "read_by", "asset_reading_id")
  values (v_row."tenant_id", v_row."id", record_meter_reading.value, v_at, auth.uid(), v_asset_reading);
  if v_asset_reading is not null then
    insert into "better_supabase"."asset_meter_readings" ("id", "tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_asset_reading, v_row."tenant_id", v_row."asset_id", v_row."asset_unit", record_meter_reading.value, v_at, null);
  end if;
  if v_row."read_at" is null or v_at >= v_row."read_at" then
    update "better_supabase"."maintenance_meters" x set "reading" = record_meter_reading.value, "read_at" = v_at
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  perform "better_supabase".emit_event('maintenance_meter_reading.recorded', jsonb_build_object('organizationId', v_row."tenant_id", 'meterId', v_row."id", 'value', record_meter_reading.value::text, 'readAt', v_at), 'maintenance-meters/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/maintenance');
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'unit', v_row."unit", 'assetId', v_row."asset_id", 'reading', v_row."reading"::text, 'total', (v_row."reading" + v_row."carried")::text, 'assetUnit', v_row."asset_unit", 'readAt', v_row."read_at", 'createdAt', v_row."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.refresh_maintenance_meter (
  meter_id uuid
)
  RETURNS void
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  with series as (
    select x."value" as value, x."read_at" as read_at, x."replaced" as replaced,
      lag(x."value") over w as previous, row_number() over w as n
    from "better_supabase"."maintenance_meter_readings" x
    where x."meter_id" = refresh_maintenance_meter.meter_id and x."voided_at" is null
    window w as (order by x."read_at", coalesce(x."created_at", '-infinity'::timestamptz), x."value")
  ), latest as (
    select s.value, s.read_at from series s order by s.n desc limit 1
  ), moved as (
    update "better_supabase"."maintenance_meters" z set
      "reading" = coalesce((select l.value from latest l), 0),
      "read_at" = (select l.read_at from latest l),
      "carried" = coalesce((
        select sum(s.previous - s.value) from series s
        where s.previous is not null and (s.replaced or s.value < s.previous)
      ), 0)
    where z."id" = refresh_maintenance_meter.meter_id
    returning z."id" as id, z."reading" + z."carried" as total
  )
  update "better_supabase"."maintenance_plans" x set "last_done_value" = v.total
  from moved v
  where x."meter_id" = v.id and x."last_done_value" > v.total;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.replace_maintenance_meter (
  meter_id    uuid,
  reason      text,
  start_value numeric                  DEFAULT 0,
  final_value numeric                  DEFAULT NULL::numeric,
  replaced_at timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."maintenance_meters";
  v_at timestamptz := coalesce(replace_maintenance_meter.replaced_at, now());
  v_value numeric := coalesce(replace_maintenance_meter.start_value, 0);
  v_final uuid := gen_random_uuid();
  v_start uuid := gen_random_uuid();
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."maintenance_meters" x where x."id" = replace_maintenance_meter.meter_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.read'), false))) then
    raise exception 'no such meter' using errcode = 'P0002', hint = 'MAINTENANCE_METER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.manage'), false))) then
    raise exception 'not allowed to replace meters' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  if coalesce(length(trim(replace_maintenance_meter.reason)), 0) not between 1 and 500 then
    raise exception 'a reason of 1 to 500 characters is required' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_value < 0 or replace_maintenance_meter.final_value < v_row."reading" then
    raise exception 'the start value is 0 or more and the final value is not below the latest reading' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_at < v_row."read_at" then
    raise exception 'a meter is replaced after its latest reading' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  -- Leaves room for the final reading between the latest one and the new meter.
  v_at := greatest(v_at, v_row."read_at" + interval '2 microseconds');
  if replace_maintenance_meter.final_value is not null then
    insert into "better_supabase"."maintenance_meter_readings" ("tenant_id", "meter_id", "value", "read_at", "read_by", "asset_reading_id")
    values (v_row."tenant_id", v_row."id", replace_maintenance_meter.final_value, v_at - interval '1 microsecond', auth.uid(), case when v_row."asset_unit" is not null then v_final end);
  end if;
  insert into "better_supabase"."maintenance_meter_readings" ("tenant_id", "meter_id", "value", "read_at", "read_by", "replaced", "reason", "asset_reading_id")
  values (v_row."tenant_id", v_row."id", v_value, v_at, auth.uid(), true, trim(replace_maintenance_meter.reason), case when v_row."asset_unit" is not null then v_start end);
  if v_row."asset_unit" is not null then
    if replace_maintenance_meter.final_value is not null then
      insert into "better_supabase"."asset_meter_readings" ("id", "tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_final, v_row."tenant_id", v_row."asset_id", v_row."asset_unit", replace_maintenance_meter.final_value, v_at - interval '1 microsecond', null);
    end if;
    insert into "better_supabase"."asset_meter_readings" ("id", "tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_start, v_row."tenant_id", v_row."asset_id", v_row."asset_unit", v_value, v_at, trim(replace_maintenance_meter.reason));
  end if;
  perform "better_supabase"."refresh_maintenance_meter"(v_row."id");
  select * into v_row from "better_supabase"."maintenance_meters" x where x."id" = v_row."id";
  perform "better_supabase".emit_event('maintenance_meter.replaced', jsonb_build_object('organizationId', v_row."tenant_id", 'meterId', v_row."id", 'value', v_value::text, 'readAt', v_at, 'reason', trim(replace_maintenance_meter.reason)), 'maintenance-meters/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/maintenance');
  perform better_supabase.audit_event(
    event_type => 'maintenance_meter.replaced',
    category => 'data',
    target_type => 'maintenance_meter',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'meter replaced',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'meterId', v_row."id", 'value', v_value::text, 'readAt', v_at, 'reason', trim(replace_maintenance_meter.reason))
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'unit', v_row."unit", 'assetId', v_row."asset_id", 'reading', v_row."reading"::text, 'total', (v_row."reading" + v_row."carried")::text, 'assetUnit', v_row."asset_unit", 'readAt', v_row."read_at", 'createdAt', v_row."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_meter_asset_unit (
  meter_id   uuid,
  asset_unit text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
begin
  update "better_supabase"."maintenance_meter_readings" x set "asset_reading_id" = null
  where x."meter_id" = set_meter_asset_unit.meter_id and x."asset_reading_id" is not null;
  begin
    update "better_supabase"."maintenance_meters" x set "asset_unit" = set_meter_asset_unit.asset_unit
    where x."id" = set_meter_asset_unit.meter_id;
  exception when unique_violation then
    raise exception 'another meter already follows these readings of the asset' using errcode = 'PT409', hint = 'MAINTENANCE_METER_FOLLOWED';
  end;
  insert into "better_supabase"."maintenance_meter_readings" ("tenant_id", "meter_id", "value", "read_at", "reason", "asset_reading_id", "created_at")
  select x."tenant_id", x."id", s."value", s."read_at", s."reason", s."id", s."created_at"
  from "better_supabase"."maintenance_meters" x
  join "better_supabase"."asset_meter_readings" s on s."tenant_id" = x."tenant_id" and s."asset_id" = x."asset_id" and s."unit" = x."asset_unit"
  where x."id" = set_meter_asset_unit.meter_id and s."value" >= 0
    and not exists (
      select 1 from "better_supabase"."maintenance_meter_readings" y
      where y."meter_id" = x."id" and y."voided_at" is null
        and y."read_at" = s."read_at" and y."value" = s."value"
    );
  if found then
    perform "better_supabase"."refresh_maintenance_meter"(set_meter_asset_unit.meter_id);
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.update_maintenance_plan (
  plan_id uuid,
  changes jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."maintenance_plans";
  v_title text;
  v_kind text;
  v_days integer;
  v_lead integer;
  v_value numeric;
  v_meter uuid;
  v_asset uuid;
  v_priority text;
  v_rrule text;
  v_dtstart timestamptz;
  v_tz text;
  v_required text[];
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."maintenance_plans" x where x."id" = update_maintenance_plan.plan_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.read'), false))) then
    raise exception 'no such maintenance plan' using errcode = 'P0002', hint = 'MAINTENANCE_PLAN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.manage'), false))) then
    raise exception 'not allowed to manage maintenance plans' using errcode = '42501', hint = 'MAINTENANCE_FORBIDDEN';
  end if;
  if jsonb_typeof(update_maintenance_plan.changes) is distinct from 'object' then
    raise exception 'changes must be an object' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if update_maintenance_plan.changes ? 'kind' or update_maintenance_plan.changes ? 'meterId' then
    raise exception 'a plan keeps its kind and meter' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  begin
    v_title := trim(update_maintenance_plan.changes ->> 'title');
    v_kind := update_maintenance_plan.changes ->> 'kind';
    v_days := (update_maintenance_plan.changes ->> 'everyDays')::integer;
    v_lead := (update_maintenance_plan.changes ->> 'leadDays')::integer;
    v_value := (update_maintenance_plan.changes ->> 'everyValue')::numeric;
    v_meter := nullif(update_maintenance_plan.changes ->> 'meterId', '')::uuid;
    v_asset := nullif(update_maintenance_plan.changes ->> 'assetId', '')::uuid;
    v_priority := coalesce(nullif(update_maintenance_plan.changes ->> 'priority', ''), 'normal');
    v_rrule := nullif(trim(update_maintenance_plan.changes ->> 'rrule'), '');
    v_dtstart := (update_maintenance_plan.changes ->> 'dtstart')::timestamptz;
    v_tz := coalesce(nullif(trim(update_maintenance_plan.changes ->> 'tz'), ''), 'UTC');
    if update_maintenance_plan.changes ? 'requiredQualifications' then
      if jsonb_typeof(update_maintenance_plan.changes -> 'requiredQualifications') is distinct from 'array' then
        raise exception 'requiredQualifications is a list of qualification type keys' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
      end if;
      select coalesce(array_agg(distinct k), '{}') into v_required from jsonb_array_elements_text(update_maintenance_plan.changes -> 'requiredQualifications') k;
    end if;
  exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or invalid_parameter_value then
    raise exception 'everyDays, leadDays and everyValue are numbers, meterId and assetId are ids, dtstart is a timestamp and requiredQualifications holds keys' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end;
  v_kind := v_row."kind";
  v_meter := v_row."meter_id";
  v_title := case when update_maintenance_plan.changes ? 'title' then v_title else v_row."title" end;
  v_days := case when update_maintenance_plan.changes ? 'everyDays' then v_days else v_row."every_days" end;
  v_lead := case when update_maintenance_plan.changes ? 'leadDays' then v_lead else v_row."lead_days" end;
  v_value := case when update_maintenance_plan.changes ? 'everyValue' then v_value else v_row."every_value" end;
  v_asset := case when update_maintenance_plan.changes ? 'assetId' then v_asset else v_row."asset_id" end;
  v_priority := case when update_maintenance_plan.changes ? 'priority' then v_priority else v_row."priority" end;
  v_rrule := case when update_maintenance_plan.changes ? 'rrule' then v_rrule else v_row."rrule" end;
  v_dtstart := case when update_maintenance_plan.changes ? 'dtstart' then v_dtstart else v_row."dtstart" end;
  v_tz := case when update_maintenance_plan.changes ? 'tz' then v_tz else v_row."tz" end;
  v_required := case when update_maintenance_plan.changes ? 'requiredQualifications' then v_required else v_row."required_qualifications" end;
  v_status := coalesce(update_maintenance_plan.changes ->> 'status', v_row."status");
  if v_status not in ('active', 'paused') then
    raise exception 'the status is active or paused' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 200 then
    raise exception 'a plan needs a title of 1 to 200 characters' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'time' and (v_days is null or v_days < 1 or v_meter is not null or v_value is not null) then
    raise exception 'a time plan needs everyDays of at least 1 and no meter' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'meter' and (v_meter is null or v_value is null or v_value <= 0 or v_days is not null) then
    raise exception 'a meter plan needs a meterId and an everyValue above 0' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'time_or_meter' and (v_days is null or v_days < 1 or v_meter is null or v_value is null or v_value <= 0) then
    raise exception 'a time_or_meter plan needs everyDays of at least 1, a meterId and an everyValue above 0' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'rrule' and (v_rrule is null or v_dtstart is null or v_days is not null or v_meter is not null or v_value is not null) then
    raise exception 'a calendar plan needs an rrule and a dtstart, and no everyDays or meter' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind in ('time', 'meter', 'time_or_meter') and (v_rrule is not null or v_dtstart is not null) then
    raise exception 'only a plan of kind rrule takes an rrule and a dtstart' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'rrule' and (length(v_rrule) > 500 or v_rrule !~* '(^|[:;])FREQ=(DAILY|WEEKLY|MONTHLY|YEARLY)(;|$)') then
    raise exception 'the rrule needs FREQ of DAILY, WEEKLY, MONTHLY or YEARLY and at most 500 characters' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind = 'rrule' and not exists (select 1 from pg_catalog.pg_timezone_names n where n.name = v_tz) then
    raise exception 'tz is an IANA time zone name' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_lead is not null and v_lead not between 0 and 365 then
    raise exception 'leadDays is 0 to 365 days' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_kind is null or v_kind not in ('time', 'meter', 'rrule', 'time_or_meter') then
    raise exception 'the kind is time, meter, rrule or time_or_meter' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if exists (
    select 1 from unnest(v_required) k
    where not exists (
      select 1 from "better_supabase"."qualification_types" o
      where o."tenant_id" = v_row."tenant_id" and o."key" = k and o."archived_at" is null
    )
  ) then
    raise exception 'every required qualification is a qualification type key of this organization' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  if v_priority not in ('low', 'normal', 'high', 'urgent') then
    raise exception 'the priority is low, normal, high or urgent' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end if;
  begin
    update "better_supabase"."maintenance_plans" x set
      "title" = v_title, "asset_id" = v_asset, "every_days" = v_days, "every_value" = v_value,
      "priority" = v_priority, "status" = v_status, "lead_days" = coalesce(v_lead, 0),
      "rrule" = v_rrule, "dtstart" = v_dtstart, "tz" = v_tz, "required_qualifications" = v_required,
      "next_due_at" = case v_kind
        when 'time' then coalesce(x."last_done_at", x."created_at") + v_days * interval '1 day'
        when 'time_or_meter' then coalesce(x."last_done_at", x."created_at") + v_days * interval '1 day'
        when 'rrule' then case
          when update_maintenance_plan.changes ? 'rrule' or update_maintenance_plan.changes ? 'dtstart' or update_maintenance_plan.changes ? 'tz'
            then "better_supabase"."maintenance_next_occurrence"(v_dtstart, v_tz, v_rrule, now())
          else x."next_due_at"
        end
      end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if update_maintenance_plan.changes ? 'parts' then
    if jsonb_typeof(update_maintenance_plan.changes -> 'parts') is distinct from 'array' then
      raise exception 'parts must be a list' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
    end if;
    delete from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = v_row."id";
    insert into "better_supabase"."maintenance_plan_parts" ("tenant_id", "plan_id", "name", "quantity", "variant_id")
    select v_row."tenant_id", v_row."id", trim(e ->> 'name'), coalesce((e ->> 'quantity')::numeric, 1), nullif(e ->> 'variantId', '')::uuid
    from jsonb_array_elements(update_maintenance_plan.changes -> 'parts') e;
  end if;
  exception when check_violation or not_null_violation or invalid_text_representation then
    raise exception 'a part needs a name of 1 to 200 characters and a quantity above 0' using errcode = '22023', hint = 'MAINTENANCE_INVALID';
  end;
  perform "better_supabase".emit_event('maintenance_plan.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'kind', v_row."kind", 'status', v_row."status"), 'maintenance-plans/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/maintenance');
  perform better_supabase.audit_event(
    event_type => 'maintenance_plan.updated',
    category => 'data',
    target_type => 'maintenance_plan',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'maintenance plan updated',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'kind', v_row."kind", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'kind', v_row."kind", 'assetId', v_row."asset_id", 'everyDays', v_row."every_days", 'meterId', v_row."meter_id", 'everyValue', v_row."every_value"::text, 'priority', v_row."priority", 'status', v_row."status", 'lastDoneAt', v_row."last_done_at", 'lastDoneValue', v_row."last_done_value"::text, 'nextDueAt', v_row."next_due_at", 'workOrderId', v_row."work_order_id", 'rrule', v_row."rrule", 'dtstart', v_row."dtstart", 'tz', v_row."tz", 'requiredQualifications', to_jsonb(v_row."required_qualifications"), 'leadDays', v_row."lead_days", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'due', (v_row."status" = 'active' and v_row."archived_at" is null and v_row."work_order_id" is null and (
      (v_row."kind" in ('time', 'rrule', 'time_or_meter') and v_row."next_due_at" - v_row."lead_days" * interval '1 day' <= now())
      or (v_row."kind" in ('meter', 'time_or_meter') and exists (
        select 1 from "better_supabase"."maintenance_meters" z
        where z."id" = v_row."meter_id" and (z."reading" + z."carried") + 0 >= coalesce(v_row."last_done_value", 0) + v_row."every_value"
      ))
    )),
    'nextDueValue', case when v_row."kind" in ('meter', 'time_or_meter') then (select (coalesce(v_row."last_done_value", 0) + v_row."every_value" - z."carried")::text from "better_supabase"."maintenance_meters" z where z."id" = v_row."meter_id") end,
    'meterReading', (select z."reading"::text from "better_supabase"."maintenance_meters" z where z."id" = v_row."meter_id"),
    'parts', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'name', y."name", 'quantity', y."quantity"::text, 'variantId', y."variant_id") order by y."name", y."id")
      from "better_supabase"."maintenance_plan_parts" y where y."plan_id" = v_row."id"
    ), '[]'::jsonb));
end;
$function$;

CREATE INDEX maintenance_meter_readings_asset_reading_idx ON better_supabase.maintenance_meter_readings USING btree (asset_reading_id)
  WHERE (asset_reading_id IS NOT NULL);

CREATE UNIQUE INDEX maintenance_meters_asset_unit_key ON better_supabase.maintenance_meters USING btree (asset_id, asset_unit)
  WHERE (asset_unit IS NOT NULL);

CREATE TRIGGER bsb_maintenance_asset_reading
  AFTER INSERT OR DELETE OR UPDATE ON better_supabase.asset_meter_readings
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.maintenance_asset_reading();

REVOKE ALL ON FUNCTION "api"."check_meter_reading"(uuid, numeric, timestamp WITH time zone, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."check_meter_reading"(uuid, numeric, timestamp WITH time zone, timestamp WITH time zone) TO "service_role";

REVOKE ALL ON FUNCTION "api"."correct_meter_reading"(uuid, numeric, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."correct_meter_reading"(uuid, numeric, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."create_maintenance_meter"(uuid, text, text, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."create_maintenance_meter"(uuid, text, text, uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."follow_asset_readings"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."follow_asset_readings"(uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."list_meter_readings"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_meter_readings"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."refresh_maintenance_meter"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."refresh_maintenance_meter"(uuid) TO "service_role";

REVOKE ALL ON FUNCTION "api"."replace_maintenance_meter"(uuid, text, numeric, numeric, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."replace_maintenance_meter"(uuid, text, numeric, numeric, timestamp WITH time zone) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."set_meter_asset_unit"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."set_meter_asset_unit"(uuid, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."check_meter_reading"(uuid, numeric, timestamp WITH time zone, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."check_meter_reading"(uuid, numeric, timestamp WITH time zone, timestamp WITH time zone) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."correct_meter_reading"(uuid, numeric, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."correct_meter_reading"(uuid, numeric, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."create_maintenance_meter"(uuid, text, text, uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."create_maintenance_meter"(uuid, text, text, uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."follow_asset_readings"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."follow_asset_readings"(uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_meter_readings"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_meter_readings"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."maintenance_asset_reading"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."refresh_maintenance_meter"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."refresh_maintenance_meter"(uuid) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."replace_maintenance_meter"(uuid, text, numeric, numeric, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."replace_maintenance_meter"(uuid, text, numeric, numeric, timestamp WITH time zone) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."set_meter_asset_unit"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."set_meter_asset_unit"(uuid, text) TO "service_role";
