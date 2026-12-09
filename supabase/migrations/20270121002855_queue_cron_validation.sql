SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.cron_schedule_valid (
  schedule text
)
  RETURNS boolean
  LANGUAGE plpgsql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
declare
  v_text text := btrim(coalesce(schedule, ''), E' \t\r\n');
  v_fields text[];
  v_field text;
  v_part text;
  v_match text[];
  v_min integer;
  v_max integer;
  v_from numeric;
  v_to numeric;
  v_step numeric;
  v_mins constant integer[] := array[0, 0, 1, 1, 0];
  v_maxes constant integer[] := array[59, 23, 31, 12, 7];
  v_months constant text[] := array['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  v_days constant text[] := array['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
begin
  if lower(v_text) in ('@yearly', '@annually', '@monthly', '@weekly', '@daily', '@midnight', '@hourly') then
    return true;
  end if;
  v_match := regexp_match(v_text, '^([0-9]+)[[:space:]]+(second|minute|hour)s?$', 'i');
  if v_match is not null then
    return v_match[1]::numeric >= 1;
  end if;
  v_fields := regexp_split_to_array(v_text, '[[:space:]]+');
  if cardinality(v_fields) <> 5 then
    return false;
  end if;
  for i in 1..5 loop
    v_field := lower(v_fields[i]);
    if i = 4 then
      for n in 1..12 loop
        v_field := replace(v_field, v_months[n], n::text);
      end loop;
    elsif i = 5 then
      for n in 1..7 loop
        v_field := replace(v_field, v_days[n], (n - 1)::text);
      end loop;
    end if;
    v_min := v_mins[i];
    v_max := v_maxes[i];
    foreach v_part in array string_to_array(v_field, ',') loop
      v_match := regexp_match(v_part, '^(\*|([0-9]+)(-([0-9]+))?)(/([0-9]+))?$');
      if v_match is null then
        return false;
      end if;
      v_step := coalesce(v_match[6]::numeric, 1);
      if v_match[1] = '*' then
        v_from := v_min;
        v_to := v_max;
      else
        v_from := v_match[2]::numeric;
        v_to := coalesce(v_match[4]::numeric, case when v_match[6] is null then v_from else v_max end);
      end if;
      if v_step < 1 or v_from < v_min or v_to > v_max or v_from > v_to then
        return false;
      end if;
    end loop;
  end loop;
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.schedule_job (
  job_name text,
  schedule text,
  queue    text,
  payload  jsonb                    DEFAULT '{}'::jsonb,
  timezone text                     DEFAULT 'UTC'::text,
  next_run timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  tenant   text                     DEFAULT NULL::text,
  probe    text                     DEFAULT NULL::text
)
  RETURNS bigint
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  -- pg_cron is optional: its functions are looked up, not named, so
  -- plpgsql_check (supabase db lint) passes without the extension.
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
  v_id bigint;
begin
  if tenant is not null then
    raise exception 'pg_cron schedules have no tenant; set blocks.queue.options.scheduler to "drain" to keep one per schedule';
  end if;
  if v_schedule is null then
    raise exception 'schedule_job needs pg_cron: create extension pg_cron with schema pg_catalog, or set blocks.queue.options.scheduler to "drain"';
  end if;
  if timezone <> 'UTC' then
    raise exception 'pg_cron runs schedules in cron.timezone, not %; set blocks.queue.options.scheduler to "drain" for per-schedule time zones', timezone;
  end if;
  perform better_supabase.ensure_job_queue(queue);
  if probe is not null and not exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid = pg_catalog.to_regprocedure(probe || '()') and p.prorettype = 'boolean'::regtype
  ) then
    raise exception 'The probe % is not a function without arguments that returns boolean', probe using errcode = '22023';
  end if;
  begin
    execute format('select %s($1::text, $2::text, $3::text)', v_schedule::oid::regproc)
      into v_id
      using job_name, schedule, format('select better_supabase.enqueue_job(%L, %L::jsonb)', queue, payload::text)
        || case when probe is null then '' else format(' where better_supabase.schedule_has_work(%L)', probe) end;
  exception when others then
    if sqlerrm ilike '%invalid schedule%' then
      raise exception 'Invalid schedule %: %', schedule, sqlerrm
        using errcode = '22023', hint = 'SCHEDULE_INVALID';
    end if;
    raise;
  end;
  return v_id;
end;
$function$;

REVOKE ALL ON FUNCTION "better_supabase"."cron_schedule_valid"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."cron_schedule_valid"(text) TO "service_role";
