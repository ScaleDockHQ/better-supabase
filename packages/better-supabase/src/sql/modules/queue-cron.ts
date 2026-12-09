/**
 * `better_supabase.cron_schedule_valid(schedule)`: whether the drain scheduler
 * understands `schedule`, by the rules of `assertCron`: five cron fields with
 * lists, ranges, steps and month or weekday names inside their ranges, a macro
 * such as `@daily`, or an interval such as `5 minutes`.
 */
export const CRON_SCHEDULE_VALID = `-- Whether the drain scheduler understands a schedule: five cron fields (lists,
-- ranges, steps, JAN or MON names) inside their ranges, a macro such as @daily,
-- or an interval such as 5 minutes. assertCron in TypeScript applies the same rules.
create or replace function better_supabase.cron_schedule_valid(schedule text)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_text text := btrim(coalesce(schedule, ''), E' \\t\\r\\n');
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
      v_match := regexp_match(v_part, '^(\\*|([0-9]+)(-([0-9]+))?)(/([0-9]+))?$');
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
$$;`;
