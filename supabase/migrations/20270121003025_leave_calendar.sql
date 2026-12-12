SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION api.leave_calendar (
  tenant uuid,
  starts date,
  ends   date
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."leave_calendar"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION better_supabase.leave_calendar (
  tenant uuid,
  starts date,
  ends   date
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_confidential boolean := true;
  v_rows jsonb;
  v_truncated boolean;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', leave_calendar.tenant, 'leave.read'), false)) then
    raise exception 'not allowed to read the leave calendar' using errcode = '42501', hint = 'LEAVE_FORBIDDEN';
  end if;
  if leave_calendar.starts is null or leave_calendar.ends is null or leave_calendar.ends < leave_calendar.starts or leave_calendar.ends - leave_calendar.starts > 400 then
    raise exception 'the leave calendar needs a range of at most 400 days' using errcode = '22023', hint = 'LEAVE_CALENDAR_RANGE';
  end if;
  select coalesce(jsonb_agg(z.item order by z.starts_on, z.id) filter (where z.n <= 2000), '[]'::jsonb), count(*) > 2000
  into v_rows, v_truncated
  from (
    select jsonb_build_object('id', r."id", 'userId', r."user_id",
      'typeId', case when false then null else r."type_id"::text end, 'type', case when false then null else t."name" end, 'color', case when false then null else t."color" end,
      'startsOn', r."starts_on", 'endsOn', r."ends_on", 'partial', r."partial", 'startPart', (case r."partial" when 'afternoon' then 'afternoon' when 'hours' then 'hours' else 'full' end), 'endPart', (case r."partial" when 'morning' then 'morning' when 'hours' then 'hours' else 'full' end)) as item,
      r."starts_on" as starts_on, r."id" as id, row_number() over (order by r."starts_on", r."id") as n
    from "better_supabase"."leave_requests" r
    join "better_supabase"."leave_types" t on t."id" = r."type_id"
    where r."tenant_id" = leave_calendar.tenant and r."approved_at" is not null and r."cancelled_at" is null
      and r."ends_on" >= leave_calendar.starts and r."starts_on" <= leave_calendar.ends
    order by r."starts_on", r."id"
    limit 2001
  ) z;
  return jsonb_build_object('entries', v_rows, 'truncated', v_truncated);
end;
$function$;

REVOKE ALL ON FUNCTION "api"."leave_calendar"(uuid, date, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."leave_calendar"(uuid, date, date) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."leave_calendar"(uuid, date, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."leave_calendar"(uuid, date, date) TO "authenticated", "service_role";
