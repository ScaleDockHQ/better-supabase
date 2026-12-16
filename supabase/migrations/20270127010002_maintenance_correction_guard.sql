SET local check_function_bodies = off;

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
      and not (coalesce(v_old."read_by" = auth.uid(), false) and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'maintenance.record'), false)))) then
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
