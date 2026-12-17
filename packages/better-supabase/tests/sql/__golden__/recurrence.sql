-- ==== alone: schema supabase/schemas/900_better_supabase_176_recurrence.sql
-- better-supabase module: recurrence
-- @bsb-block recurrence@1 managed
-- @bsb-hash sha256:68487e1f118cefaae7b27bb9b72e11dffbe2dedf68dea3f9d98d4c34e98a88fd
-- An RFC 5545 expander in SQL: rrule_occurrences lists the instants a rule starts in a range, rrule_next gives the first after an instant, and rrule_problem and rrule_normalize check and rewrite a rule on write, matching validateRrule, normalizeRrule and the expander in better-supabase/recurrence.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- The first reason rule is not an RRULE both expanders follow, or null: an
-- unknown or repeated part, a part they can't expand, COUNT with UNTIL, or a
-- BY value out of its RFC 5545 range. validateRrule in TypeScript lists the
-- same problems in the same order.
create or replace function better_supabase.rrule_problem(rule text)
returns text
language plpgsql
immutable
parallel safe
set search_path = ''
as $$
declare
  v_body text := btrim(regexp_replace(btrim(coalesce(rrule_problem.rule, '')), '^RRULE:', '', 'i'));
  v_parts jsonb := '{}'::jsonb;
  v_item text;
  v_name text;
  v_value text;
  v_freq text;
  v_match text[];
  v_ordinal boolean := false;
  v_plain boolean := false;
  v_number integer;
  v_year integer;
  v_month integer;
  v_day integer;
  v_names constant text[] := array['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
begin
  foreach v_item in array case when v_body = '' then '{}'::text[] else string_to_array(v_body, ';') end loop
    v_name := case when position('=' in v_item) = 0 then '' else upper(btrim(split_part(v_item, '=', 1))) end;
    if v_name = '' then
      return format('part "%s" is not NAME=VALUE', v_item);
    end if;
    if v_parts ? v_name then
      return v_name || ' appears more than once';
    end if;
    if v_name in ('BYSECOND', 'BYMINUTE', 'BYHOUR', 'BYWEEKNO', 'BYYEARDAY') then
      return v_name || ' is not supported';
    end if;
    if v_name not in ('FREQ', 'INTERVAL', 'COUNT', 'UNTIL', 'BYDAY', 'BYMONTHDAY', 'BYMONTH', 'BYSETPOS', 'WKST') then
      return v_name || ' is not an RRULE part';
    end if;
    v_value := upper(btrim(substr(v_item, position('=' in v_item) + 1)));
    if v_value = '' then
      return v_name || ' needs a value';
    end if;
    v_parts := v_parts || jsonb_build_object(v_name, v_value);
  end loop;
  v_freq := v_parts ->> 'FREQ';
  if v_freq is null then
    return 'FREQ is required';
  elsif v_freq in ('SECONDLY', 'MINUTELY', 'HOURLY') then
    return 'FREQ=' || v_freq || ' is not supported';
  elsif v_freq not in ('DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY') then
    return 'FREQ must be DAILY, WEEKLY, MONTHLY or YEARLY';
  end if;
  foreach v_name in array array['INTERVAL', 'COUNT'] loop
    if v_parts ? v_name and (v_parts ->> v_name !~ '^[0-9]{1,6}$' or (v_parts ->> v_name)::integer = 0) then
      return v_name || ' must be a whole number from 1 to 999999';
    end if;
  end loop;
  if v_parts ? 'UNTIL' then
    v_match := regexp_match(v_parts ->> 'UNTIL', '^([0-9]{4})([0-9]{2})([0-9]{2})(T([0-9]{2})([0-9]{2})([0-9]{2})Z)?$');
    if v_match is not null then
      v_year := v_match[1]::integer;
      v_month := v_match[2]::integer;
      v_day := v_match[3]::integer;
    end if;
    if v_match is null
      or v_year < 1 or v_month not between 1 and 12 or v_day < 1
      or v_day > extract(day from (make_date(v_year, v_month, 1) + interval '1 month' - interval '1 day'))::integer
      or (v_match[4] is not null and (v_match[5]::integer > 23 or v_match[6]::integer > 59 or v_match[7]::integer > 59)) then
      return 'UNTIL must be a date (YYYYMMDD) or a UTC date-time (YYYYMMDDTHHMMSSZ)';
    end if;
  end if;
  if v_parts ? 'COUNT' and v_parts ? 'UNTIL' then
    return 'COUNT and UNTIL can''t be used together';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYDAY', ','), '{}'::text[]) loop
    v_match := regexp_match(v_item, '^([+-]?[0-9]{1,2})?(MO|TU|WE|TH|FR|SA|SU)$');
    if v_match is null then
      return 'BYDAY value ' || v_item || ' is not a weekday';
    end if;
    if v_match[1] is null then
      v_plain := true;
    elsif v_match[1]::integer = 0 or abs(v_match[1]::integer) > 5 then
      return 'BYDAY ordinal in ' || v_item || ' must be from 1 to 5 or -5 to -1';
    else
      v_ordinal := true;
    end if;
  end loop;
  if v_ordinal and v_freq not in ('MONTHLY', 'YEARLY') then
    return 'BYDAY ordinals need FREQ=MONTHLY or YEARLY';
  end if;
  if v_ordinal and v_plain then
    return 'BYDAY can''t mix days with and without an ordinal';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYMONTHDAY', ','), '{}'::text[]) loop
    if v_item !~ '^[+-]?[0-9]{1,2}$' or v_item::integer = 0 or abs(v_item::integer) > 31 then
      return 'BYMONTHDAY value ' || v_item || ' must be from 1 to 31 or -31 to -1';
    end if;
  end loop;
  if v_parts ? 'BYMONTHDAY' and v_freq = 'WEEKLY' then
    return 'BYMONTHDAY can''t be used with FREQ=WEEKLY';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYMONTH', ','), '{}'::text[]) loop
    if v_item !~ '^[0-9]{1,2}$' or v_item::integer not between 1 and 12 then
      return 'BYMONTH value ' || v_item || ' must be from 1 to 12';
    end if;
  end loop;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYSETPOS', ','), '{}'::text[]) loop
    if v_item !~ '^[+-]?[0-9]{1,3}$' or v_item::integer = 0 or abs(v_item::integer) > 366 then
      return 'BYSETPOS value ' || v_item || ' must be from 1 to 366 or -366 to -1';
    end if;
  end loop;
  if v_parts ? 'BYSETPOS' and not (v_parts ?| array['BYDAY', 'BYMONTHDAY', 'BYMONTH']) then
    return 'BYSETPOS needs BYDAY, BYMONTHDAY or BYMONTH';
  end if;
  if v_parts ? 'WKST' and not (v_parts ->> 'WKST' = any (v_names)) then
    return 'WKST must be a weekday (MO to SU)';
  end if;
  if v_freq in ('MONTHLY', 'YEARLY') and v_parts ? 'BYDAY' and v_parts ? 'BYMONTHDAY' then
    return 'BYDAY and BYMONTHDAY together are not supported';
  end if;
  if v_freq = 'YEARLY' and v_parts ?| array['BYDAY', 'BYMONTHDAY'] and not v_parts ? 'BYMONTH' then
    return 'FREQ=YEARLY needs BYMONTH with BYDAY or BYMONTHDAY';
  end if;
  return null;
end;
$$;
revoke execute on function better_supabase.rrule_problem(text) from public, anon;
grant execute on function better_supabase.rrule_problem(text) to authenticated, service_role;

-- rule written the way normalizeRrule writes it: upper case, FREQ first, then
-- INTERVAL, BYDAY, BYMONTHDAY, BYMONTH, BYSETPOS, WKST, COUNT and UNTIL, the
-- defaults INTERVAL=1 and WKST=MO and the RRULE: prefix left out. Raises
-- REMINDER_RULE_INVALID with the problem rrule_problem names.
create or replace function better_supabase.rrule_normalize(rule text)
returns text
language plpgsql
immutable
parallel safe
set search_path = ''
as $$
declare
  v_problem text := better_supabase.rrule_problem(rrule_normalize.rule);
  v_parts jsonb;
  v_out text[];
  v_name text;
begin
  if rrule_normalize.rule is null then
    return null;
  end if;
  if v_problem is not null then
    raise exception 'Invalid RRULE: %', v_problem
      using errcode = '22023', hint = 'REMINDER_RULE_INVALID';
  end if;
  select jsonb_object_agg(upper(btrim(split_part(p, '=', 1))), upper(btrim(substr(p, position('=' in p) + 1))))
    into v_parts
  from unnest(string_to_array(btrim(regexp_replace(btrim(rrule_normalize.rule), '^RRULE:', '', 'i')), ';')) p;
  v_out := array['FREQ=' || (v_parts ->> 'FREQ')];
  if v_parts ? 'INTERVAL' and (v_parts ->> 'INTERVAL')::integer <> 1 then
    v_out := v_out || ('INTERVAL=' || (v_parts ->> 'INTERVAL')::integer);
  end if;
  if v_parts ? 'BYDAY' then
    v_out := v_out || ('BYDAY=' || (
      select string_agg(coalesce(m[1]::integer::text, '') || m[2], ',' order by n)
      from unnest(string_to_array(v_parts ->> 'BYDAY', ',')) with ordinality d(item, n)
      cross join lateral regexp_match(d.item, '^([+-]?[0-9]{1,2})?([A-Z]{2})$') as r(m)
    ));
  end if;
  foreach v_name in array array['BYMONTHDAY', 'BYMONTH', 'BYSETPOS'] loop
    if v_parts ? v_name then
      v_out := v_out || (v_name || '=' || (
        select string_agg(d.item::integer::text, ',' order by n)
        from unnest(string_to_array(v_parts ->> v_name, ',')) with ordinality d(item, n)
      ));
    end if;
  end loop;
  if v_parts ? 'WKST' and v_parts ->> 'WKST' <> 'MO' then
    v_out := v_out || ('WKST=' || (v_parts ->> 'WKST'));
  end if;
  if v_parts ? 'COUNT' then
    v_out := v_out || ('COUNT=' || (v_parts ->> 'COUNT')::integer);
  end if;
  if v_parts ? 'UNTIL' then
    v_out := v_out || ('UNTIL=' || (v_parts ->> 'UNTIL'));
  end if;
  return array_to_string(v_out, ';');
end;
$$;
revoke execute on function better_supabase.rrule_normalize(text) from public, anon;
grant execute on function better_supabase.rrule_normalize(text) to authenticated, service_role;


-- The instants an RFC 5545 RRULE starts in the range during (a half-open
-- tstzrange; an unbounded start begins at dtstart, an unbounded end runs to
-- the cap of 1000 rows). Local times stay put across daylight-saving changes.
-- A rule rrule_problem refuses counts as one occurrence at dtstart.
create or replace function better_supabase.rrule_occurrences(rule text, dtstart timestamptz, tz text, during tstzrange)
returns setof timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  v_from timestamptz := lower(rrule_occurrences.during);
  v_to timestamptz := coalesce(upper(rrule_occurrences.during), 'infinity'::timestamptz);
  v_parts jsonb;
  v_freq text;
  v_interval integer := 1;
  v_count integer;
  v_until timestamptz;
  v_alldays integer[] := '{}';
  v_ordinals integer[] := '{}';
  v_ordinal_days integer[] := '{}';
  v_bymonthday integer[] := '{}';
  v_bymonth integer[] := '{}';
  v_bysetpos integer[] := '{}';
  v_wkst integer := 1;
  v_local timestamp;
  v_anchor date;
  v_time time;
  v_week date;
  v_moved date;
  v_target date;
  v_periods integer;
  v_first integer := 0;
  v_generated integer := 0;
  v_found integer := 0;
  v_index integer;
  v_dates date[];
  v_sorted date[];
  v_date date;
  v_when timestamptz;
  v_year integer;
  v_month integer;
  v_len integer;
  v_day integer;
  v_item text;
  v_match text[];
  v_i integer;
  v_names constant text[] := array['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
begin
  if rrule_occurrences.dtstart is null or rrule_occurrences.during is null or isempty(rrule_occurrences.during) then
    return;
  end if;
  v_from := coalesce(v_from, rrule_occurrences.dtstart);
  v_local := rrule_occurrences.dtstart at time zone coalesce(rrule_occurrences.tz, 'UTC');
  v_anchor := v_local::date;
  v_time := v_local::time;
  if better_supabase.rrule_problem(rrule_occurrences.rule) is not null then
    if rrule_occurrences.dtstart >= v_from and rrule_occurrences.dtstart < v_to then
      return next rrule_occurrences.dtstart;
    end if;
    return;
  end if;
  select coalesce(jsonb_object_agg(upper(btrim(split_part(p, '=', 1))), upper(btrim(substr(p, position('=' in p) + 1)))), '{}'::jsonb)
    into v_parts
  from unnest(string_to_array(btrim(regexp_replace(btrim(rrule_occurrences.rule), '^RRULE:', '', 'i')), ';')) p;
  v_freq := v_parts ->> 'FREQ';
  if v_parts ->> 'INTERVAL' ~ '^[0-9]{1,6}$' then
    v_interval := greatest((v_parts ->> 'INTERVAL')::integer, 1);
  end if;
  if v_parts ->> 'COUNT' ~ '^[0-9]{1,6}$' then
    v_count := (v_parts ->> 'COUNT')::integer;
  end if;
  if v_parts ->> 'UNTIL' ~ '^[0-9]{8}T[0-9]{6}Z$' then
    v_until := (regexp_replace(v_parts ->> 'UNTIL', '^([0-9]{4})([0-9]{2})([0-9]{2})T([0-9]{2})([0-9]{2})([0-9]{2})Z$', '\1-\2-\3 \4:\5:\6+00'))::timestamptz;
  elsif v_parts ->> 'UNTIL' ~ '^[0-9]{8}$' then
    v_until := ((to_date(v_parts ->> 'UNTIL', 'YYYYMMDD') + 1)::timestamp at time zone coalesce(rrule_occurrences.tz, 'UTC')) - interval '1 microsecond';
  end if;
  if upper(v_parts ->> 'WKST') = any (v_names) then
    v_wkst := array_position(v_names, upper(v_parts ->> 'WKST'));
  end if;
  foreach v_item in array string_to_array(coalesce(upper(v_parts ->> 'BYDAY'), ''), ',') loop
    v_match := regexp_match(btrim(v_item), '^([+-]?[0-9]{1,2})?(MO|TU|WE|TH|FR|SA|SU)$');
    continue when v_match is null;
    v_alldays := v_alldays || array_position(v_names, v_match[2]);
    if v_match[1] is not null and v_match[1]::integer <> 0 then
      v_ordinals := v_ordinals || v_match[1]::integer;
      v_ordinal_days := v_ordinal_days || array_position(v_names, v_match[2]);
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYMONTHDAY', ''), ',') loop
    if btrim(v_item) ~ '^[+-]?[0-9]{1,2}$' and btrim(v_item)::integer <> 0 then
      v_bymonthday := v_bymonthday || btrim(v_item)::integer;
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYMONTH', ''), ',') loop
    if btrim(v_item) ~ '^[0-9]{1,2}$' and btrim(v_item)::integer between 1 and 12 then
      v_bymonth := v_bymonth || btrim(v_item)::integer;
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYSETPOS', ''), ',') loop
    if btrim(v_item) ~ '^[+-]?[0-9]{1,3}$' and btrim(v_item)::integer <> 0 then
      v_bysetpos := v_bysetpos || btrim(v_item)::integer;
    end if;
  end loop;
  -- Without COUNT, start a period before the window instead of at dtstart.
  if v_count is null then
    v_target := (v_from at time zone coalesce(rrule_occurrences.tz, 'UTC'))::date;
    if v_target > v_anchor then
      v_periods := case v_freq
        when 'DAILY' then v_target - v_anchor
        when 'WEEKLY' then floor((v_target - (v_anchor - ((extract(isodow from v_anchor)::integer - v_wkst + 7) % 7)))::numeric / 7)::integer
        when 'MONTHLY' then (extract(year from v_target)::integer - extract(year from v_anchor)::integer) * 12 + extract(month from v_target)::integer - extract(month from v_anchor)::integer
        else extract(year from v_target)::integer - extract(year from v_anchor)::integer
      end;
      v_first := greatest(0, floor(v_periods::numeric / v_interval)::integer - 1);
    end if;
  end if;
  for v_index in v_first .. v_first + 3999 loop
    v_dates := '{}';
    if v_freq = 'DAILY' then
      v_date := v_anchor + v_index * v_interval;
      v_len := extract(day from (date_trunc('month', v_date) + interval '1 month' - interval '1 day'))::integer;
      -- BYDAY, BYMONTHDAY and BYMONTH limit a daily rule.
      if (cardinality(v_alldays) = 0 or extract(isodow from v_date)::integer = any (v_alldays))
        and (cardinality(v_bymonthday) = 0 or extract(day from v_date)::integer = any (
          select case when m > 0 then m else v_len + m + 1 end from unnest(v_bymonthday) m))
        and (cardinality(v_bymonth) = 0 or extract(month from v_date)::integer = any (v_bymonth)) then
        v_dates := array[v_date];
      end if;
    elsif v_freq = 'WEEKLY' then
      v_week := v_anchor - ((extract(isodow from v_anchor)::integer - v_wkst + 7) % 7) + v_index * v_interval * 7;
      select coalesce(array_agg(v_week + ((d - v_wkst + 7) % 7)), '{}') into v_dates
      from unnest(case when cardinality(v_alldays) = 0 then array[extract(isodow from v_anchor)::integer] else v_alldays end) d
      where cardinality(v_bymonth) = 0 or extract(month from v_week + ((d - v_wkst + 7) % 7))::integer = any (v_bymonth);
    else
      if v_freq = 'MONTHLY' then
        v_moved := (v_anchor + make_interval(months => v_index * v_interval))::date;
      else
        v_moved := (v_anchor + make_interval(years => v_index * v_interval))::date;
      end if;
      v_year := extract(year from v_moved)::integer;
      -- BYMONTH expands a yearly rule and limits a monthly one.
      foreach v_month in array case
        when cardinality(v_bymonth) = 0 then array[extract(month from v_moved)::integer]
        when v_freq = 'YEARLY' then v_bymonth
        when extract(month from v_moved)::integer = any (v_bymonth) then array[extract(month from v_moved)::integer]
        else '{}'::integer[]
      end loop
        v_len := extract(day from (make_date(v_year, v_month, 1) + interval '1 month' - interval '1 day'))::integer;
        if cardinality(v_ordinals) > 0 then
          for v_i in 1 .. cardinality(v_ordinals) loop
            if v_ordinals[v_i] > 0 then
              v_day := 1 + ((v_ordinal_days[v_i] - extract(isodow from make_date(v_year, v_month, 1))::integer + 7) % 7) + (v_ordinals[v_i] - 1) * 7;
            else
              v_day := v_len - ((extract(isodow from make_date(v_year, v_month, v_len))::integer - v_ordinal_days[v_i] + 7) % 7) + (v_ordinals[v_i] + 1) * 7;
            end if;
            if v_day between 1 and v_len then
              v_dates := v_dates || make_date(v_year, v_month, v_day);
            end if;
          end loop;
        elsif cardinality(v_alldays) > 0 then
          v_dates := v_dates || array(
            select make_date(v_year, v_month, d) from generate_series(1, v_len) d
            where extract(isodow from make_date(v_year, v_month, d))::integer = any (v_alldays)
          );
        elsif cardinality(v_bymonthday) > 0 then
          foreach v_day in array v_bymonthday loop
            v_day := case when v_day > 0 then v_day else v_len + v_day + 1 end;
            if v_day between 1 and v_len then
              v_dates := v_dates || make_date(v_year, v_month, v_day);
            end if;
          end loop;
        -- The day of dtstart, skipped in a month that lacks it.
        elsif extract(day from v_anchor)::integer <= v_len then
          v_dates := v_dates || make_date(v_year, v_month, extract(day from v_anchor)::integer);
        end if;
      end loop;
    end if;
    if cardinality(v_bysetpos) > 0 and cardinality(v_dates) > 0 then
      select array_agg(d order by d) into v_sorted from (select distinct d from unnest(v_dates) d) s;
      select coalesce(array_agg(distinct v_sorted[case when p > 0 then p else cardinality(v_sorted) + p + 1 end]), '{}') into v_dates
      from unnest(v_bysetpos) p
      where (case when p > 0 then p else cardinality(v_sorted) + p + 1 end) between 1 and cardinality(v_sorted);
    end if;
    foreach v_date in array coalesce((select array_agg(d order by d) from unnest(v_dates) d), '{}') loop
      v_when := (v_date + v_time) at time zone coalesce(rrule_occurrences.tz, 'UTC');
      -- A wall time that happens twice (DST ends) takes the earlier instant,
      -- as Temporal's compatible disambiguation does; Postgres takes the later.
      if ((v_when - interval '1 hour') at time zone coalesce(rrule_occurrences.tz, 'UTC')) = v_date + v_time then
        v_when := v_when - interval '1 hour';
      elsif ((v_when - interval '30 minutes') at time zone coalesce(rrule_occurrences.tz, 'UTC')) = v_date + v_time then
        v_when := v_when - interval '30 minutes';
      end if;
      continue when v_when < rrule_occurrences.dtstart;
      if v_until is not null and v_when > v_until then
        return;
      end if;
      v_generated := v_generated + 1;
      if v_count is not null and v_generated > v_count then
        return;
      end if;
      if v_when >= v_to then
        return;
      end if;
      continue when v_when < v_from;
      return next v_when;
      v_found := v_found + 1;
      if v_found >= 1000 then
        return;
      end if;
    end loop;
  end loop;
end;
$$;
revoke execute on function better_supabase.rrule_occurrences(text, timestamptz, text, tstzrange) from public, anon;
grant execute on function better_supabase.rrule_occurrences(text, timestamptz, text, tstzrange) to authenticated, service_role;

-- The first start after the instant after, or null when the rule has ended.
create or replace function better_supabase.rrule_next(rule text, dtstart timestamptz, tz text, after timestamptz)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select o from better_supabase.rrule_occurrences(rrule_next.rule, rrule_next.dtstart, rrule_next.tz, tstzrange(rrule_next.after, null, '(]')) o
  where o > rrule_next.after
  order by o
  limit 1
$$;
revoke execute on function better_supabase.rrule_next(text, timestamptz, text, timestamptz) from public, anon;
grant execute on function better_supabase.rrule_next(text, timestamptz, text, timestamptz) to authenticated, service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_176_recurrence.sql
-- better-supabase module: recurrence
-- @bsb-block-data recurrence
-- @bsb-hash sha256:17a00515ab36dc8e8ed14219001282f39566955b8b570a34f4cede67b19ca745
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('recurrence', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_176_recurrence.sql
-- better-supabase module: recurrence
-- @bsb-block recurrence@1 managed
-- @bsb-hash sha256:68487e1f118cefaae7b27bb9b72e11dffbe2dedf68dea3f9d98d4c34e98a88fd
-- An RFC 5545 expander in SQL: rrule_occurrences lists the instants a rule starts in a range, rrule_next gives the first after an instant, and rrule_problem and rrule_normalize check and rewrite a rule on write, matching validateRrule, normalizeRrule and the expander in better-supabase/recurrence.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- The first reason rule is not an RRULE both expanders follow, or null: an
-- unknown or repeated part, a part they can't expand, COUNT with UNTIL, or a
-- BY value out of its RFC 5545 range. validateRrule in TypeScript lists the
-- same problems in the same order.
create or replace function better_supabase.rrule_problem(rule text)
returns text
language plpgsql
immutable
parallel safe
set search_path = ''
as $$
declare
  v_body text := btrim(regexp_replace(btrim(coalesce(rrule_problem.rule, '')), '^RRULE:', '', 'i'));
  v_parts jsonb := '{}'::jsonb;
  v_item text;
  v_name text;
  v_value text;
  v_freq text;
  v_match text[];
  v_ordinal boolean := false;
  v_plain boolean := false;
  v_number integer;
  v_year integer;
  v_month integer;
  v_day integer;
  v_names constant text[] := array['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
begin
  foreach v_item in array case when v_body = '' then '{}'::text[] else string_to_array(v_body, ';') end loop
    v_name := case when position('=' in v_item) = 0 then '' else upper(btrim(split_part(v_item, '=', 1))) end;
    if v_name = '' then
      return format('part "%s" is not NAME=VALUE', v_item);
    end if;
    if v_parts ? v_name then
      return v_name || ' appears more than once';
    end if;
    if v_name in ('BYSECOND', 'BYMINUTE', 'BYHOUR', 'BYWEEKNO', 'BYYEARDAY') then
      return v_name || ' is not supported';
    end if;
    if v_name not in ('FREQ', 'INTERVAL', 'COUNT', 'UNTIL', 'BYDAY', 'BYMONTHDAY', 'BYMONTH', 'BYSETPOS', 'WKST') then
      return v_name || ' is not an RRULE part';
    end if;
    v_value := upper(btrim(substr(v_item, position('=' in v_item) + 1)));
    if v_value = '' then
      return v_name || ' needs a value';
    end if;
    v_parts := v_parts || jsonb_build_object(v_name, v_value);
  end loop;
  v_freq := v_parts ->> 'FREQ';
  if v_freq is null then
    return 'FREQ is required';
  elsif v_freq in ('SECONDLY', 'MINUTELY', 'HOURLY') then
    return 'FREQ=' || v_freq || ' is not supported';
  elsif v_freq not in ('DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY') then
    return 'FREQ must be DAILY, WEEKLY, MONTHLY or YEARLY';
  end if;
  foreach v_name in array array['INTERVAL', 'COUNT'] loop
    if v_parts ? v_name and (v_parts ->> v_name !~ '^[0-9]{1,6}$' or (v_parts ->> v_name)::integer = 0) then
      return v_name || ' must be a whole number from 1 to 999999';
    end if;
  end loop;
  if v_parts ? 'UNTIL' then
    v_match := regexp_match(v_parts ->> 'UNTIL', '^([0-9]{4})([0-9]{2})([0-9]{2})(T([0-9]{2})([0-9]{2})([0-9]{2})Z)?$');
    if v_match is not null then
      v_year := v_match[1]::integer;
      v_month := v_match[2]::integer;
      v_day := v_match[3]::integer;
    end if;
    if v_match is null
      or v_year < 1 or v_month not between 1 and 12 or v_day < 1
      or v_day > extract(day from (make_date(v_year, v_month, 1) + interval '1 month' - interval '1 day'))::integer
      or (v_match[4] is not null and (v_match[5]::integer > 23 or v_match[6]::integer > 59 or v_match[7]::integer > 59)) then
      return 'UNTIL must be a date (YYYYMMDD) or a UTC date-time (YYYYMMDDTHHMMSSZ)';
    end if;
  end if;
  if v_parts ? 'COUNT' and v_parts ? 'UNTIL' then
    return 'COUNT and UNTIL can''t be used together';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYDAY', ','), '{}'::text[]) loop
    v_match := regexp_match(v_item, '^([+-]?[0-9]{1,2})?(MO|TU|WE|TH|FR|SA|SU)$');
    if v_match is null then
      return 'BYDAY value ' || v_item || ' is not a weekday';
    end if;
    if v_match[1] is null then
      v_plain := true;
    elsif v_match[1]::integer = 0 or abs(v_match[1]::integer) > 5 then
      return 'BYDAY ordinal in ' || v_item || ' must be from 1 to 5 or -5 to -1';
    else
      v_ordinal := true;
    end if;
  end loop;
  if v_ordinal and v_freq not in ('MONTHLY', 'YEARLY') then
    return 'BYDAY ordinals need FREQ=MONTHLY or YEARLY';
  end if;
  if v_ordinal and v_plain then
    return 'BYDAY can''t mix days with and without an ordinal';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYMONTHDAY', ','), '{}'::text[]) loop
    if v_item !~ '^[+-]?[0-9]{1,2}$' or v_item::integer = 0 or abs(v_item::integer) > 31 then
      return 'BYMONTHDAY value ' || v_item || ' must be from 1 to 31 or -31 to -1';
    end if;
  end loop;
  if v_parts ? 'BYMONTHDAY' and v_freq = 'WEEKLY' then
    return 'BYMONTHDAY can''t be used with FREQ=WEEKLY';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYMONTH', ','), '{}'::text[]) loop
    if v_item !~ '^[0-9]{1,2}$' or v_item::integer not between 1 and 12 then
      return 'BYMONTH value ' || v_item || ' must be from 1 to 12';
    end if;
  end loop;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYSETPOS', ','), '{}'::text[]) loop
    if v_item !~ '^[+-]?[0-9]{1,3}$' or v_item::integer = 0 or abs(v_item::integer) > 366 then
      return 'BYSETPOS value ' || v_item || ' must be from 1 to 366 or -366 to -1';
    end if;
  end loop;
  if v_parts ? 'BYSETPOS' and not (v_parts ?| array['BYDAY', 'BYMONTHDAY', 'BYMONTH']) then
    return 'BYSETPOS needs BYDAY, BYMONTHDAY or BYMONTH';
  end if;
  if v_parts ? 'WKST' and not (v_parts ->> 'WKST' = any (v_names)) then
    return 'WKST must be a weekday (MO to SU)';
  end if;
  if v_freq in ('MONTHLY', 'YEARLY') and v_parts ? 'BYDAY' and v_parts ? 'BYMONTHDAY' then
    return 'BYDAY and BYMONTHDAY together are not supported';
  end if;
  if v_freq = 'YEARLY' and v_parts ?| array['BYDAY', 'BYMONTHDAY'] and not v_parts ? 'BYMONTH' then
    return 'FREQ=YEARLY needs BYMONTH with BYDAY or BYMONTHDAY';
  end if;
  return null;
end;
$$;
revoke execute on function better_supabase.rrule_problem(text) from public, anon;
grant execute on function better_supabase.rrule_problem(text) to authenticated, service_role;

-- rule written the way normalizeRrule writes it: upper case, FREQ first, then
-- INTERVAL, BYDAY, BYMONTHDAY, BYMONTH, BYSETPOS, WKST, COUNT and UNTIL, the
-- defaults INTERVAL=1 and WKST=MO and the RRULE: prefix left out. Raises
-- REMINDER_RULE_INVALID with the problem rrule_problem names.
create or replace function better_supabase.rrule_normalize(rule text)
returns text
language plpgsql
immutable
parallel safe
set search_path = ''
as $$
declare
  v_problem text := better_supabase.rrule_problem(rrule_normalize.rule);
  v_parts jsonb;
  v_out text[];
  v_name text;
begin
  if rrule_normalize.rule is null then
    return null;
  end if;
  if v_problem is not null then
    raise exception 'Invalid RRULE: %', v_problem
      using errcode = '22023', hint = 'REMINDER_RULE_INVALID';
  end if;
  select jsonb_object_agg(upper(btrim(split_part(p, '=', 1))), upper(btrim(substr(p, position('=' in p) + 1))))
    into v_parts
  from unnest(string_to_array(btrim(regexp_replace(btrim(rrule_normalize.rule), '^RRULE:', '', 'i')), ';')) p;
  v_out := array['FREQ=' || (v_parts ->> 'FREQ')];
  if v_parts ? 'INTERVAL' and (v_parts ->> 'INTERVAL')::integer <> 1 then
    v_out := v_out || ('INTERVAL=' || (v_parts ->> 'INTERVAL')::integer);
  end if;
  if v_parts ? 'BYDAY' then
    v_out := v_out || ('BYDAY=' || (
      select string_agg(coalesce(m[1]::integer::text, '') || m[2], ',' order by n)
      from unnest(string_to_array(v_parts ->> 'BYDAY', ',')) with ordinality d(item, n)
      cross join lateral regexp_match(d.item, '^([+-]?[0-9]{1,2})?([A-Z]{2})$') as r(m)
    ));
  end if;
  foreach v_name in array array['BYMONTHDAY', 'BYMONTH', 'BYSETPOS'] loop
    if v_parts ? v_name then
      v_out := v_out || (v_name || '=' || (
        select string_agg(d.item::integer::text, ',' order by n)
        from unnest(string_to_array(v_parts ->> v_name, ',')) with ordinality d(item, n)
      ));
    end if;
  end loop;
  if v_parts ? 'WKST' and v_parts ->> 'WKST' <> 'MO' then
    v_out := v_out || ('WKST=' || (v_parts ->> 'WKST'));
  end if;
  if v_parts ? 'COUNT' then
    v_out := v_out || ('COUNT=' || (v_parts ->> 'COUNT')::integer);
  end if;
  if v_parts ? 'UNTIL' then
    v_out := v_out || ('UNTIL=' || (v_parts ->> 'UNTIL'));
  end if;
  return array_to_string(v_out, ';');
end;
$$;
revoke execute on function better_supabase.rrule_normalize(text) from public, anon;
grant execute on function better_supabase.rrule_normalize(text) to authenticated, service_role;


-- The instants an RFC 5545 RRULE starts in the range during (a half-open
-- tstzrange; an unbounded start begins at dtstart, an unbounded end runs to
-- the cap of 1000 rows). Local times stay put across daylight-saving changes.
-- A rule rrule_problem refuses counts as one occurrence at dtstart.
create or replace function better_supabase.rrule_occurrences(rule text, dtstart timestamptz, tz text, during tstzrange)
returns setof timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  v_from timestamptz := lower(rrule_occurrences.during);
  v_to timestamptz := coalesce(upper(rrule_occurrences.during), 'infinity'::timestamptz);
  v_parts jsonb;
  v_freq text;
  v_interval integer := 1;
  v_count integer;
  v_until timestamptz;
  v_alldays integer[] := '{}';
  v_ordinals integer[] := '{}';
  v_ordinal_days integer[] := '{}';
  v_bymonthday integer[] := '{}';
  v_bymonth integer[] := '{}';
  v_bysetpos integer[] := '{}';
  v_wkst integer := 1;
  v_local timestamp;
  v_anchor date;
  v_time time;
  v_week date;
  v_moved date;
  v_target date;
  v_periods integer;
  v_first integer := 0;
  v_generated integer := 0;
  v_found integer := 0;
  v_index integer;
  v_dates date[];
  v_sorted date[];
  v_date date;
  v_when timestamptz;
  v_year integer;
  v_month integer;
  v_len integer;
  v_day integer;
  v_item text;
  v_match text[];
  v_i integer;
  v_names constant text[] := array['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
begin
  if rrule_occurrences.dtstart is null or rrule_occurrences.during is null or isempty(rrule_occurrences.during) then
    return;
  end if;
  v_from := coalesce(v_from, rrule_occurrences.dtstart);
  v_local := rrule_occurrences.dtstart at time zone coalesce(rrule_occurrences.tz, 'UTC');
  v_anchor := v_local::date;
  v_time := v_local::time;
  if better_supabase.rrule_problem(rrule_occurrences.rule) is not null then
    if rrule_occurrences.dtstart >= v_from and rrule_occurrences.dtstart < v_to then
      return next rrule_occurrences.dtstart;
    end if;
    return;
  end if;
  select coalesce(jsonb_object_agg(upper(btrim(split_part(p, '=', 1))), upper(btrim(substr(p, position('=' in p) + 1)))), '{}'::jsonb)
    into v_parts
  from unnest(string_to_array(btrim(regexp_replace(btrim(rrule_occurrences.rule), '^RRULE:', '', 'i')), ';')) p;
  v_freq := v_parts ->> 'FREQ';
  if v_parts ->> 'INTERVAL' ~ '^[0-9]{1,6}$' then
    v_interval := greatest((v_parts ->> 'INTERVAL')::integer, 1);
  end if;
  if v_parts ->> 'COUNT' ~ '^[0-9]{1,6}$' then
    v_count := (v_parts ->> 'COUNT')::integer;
  end if;
  if v_parts ->> 'UNTIL' ~ '^[0-9]{8}T[0-9]{6}Z$' then
    v_until := (regexp_replace(v_parts ->> 'UNTIL', '^([0-9]{4})([0-9]{2})([0-9]{2})T([0-9]{2})([0-9]{2})([0-9]{2})Z$', '\1-\2-\3 \4:\5:\6+00'))::timestamptz;
  elsif v_parts ->> 'UNTIL' ~ '^[0-9]{8}$' then
    v_until := ((to_date(v_parts ->> 'UNTIL', 'YYYYMMDD') + 1)::timestamp at time zone coalesce(rrule_occurrences.tz, 'UTC')) - interval '1 microsecond';
  end if;
  if upper(v_parts ->> 'WKST') = any (v_names) then
    v_wkst := array_position(v_names, upper(v_parts ->> 'WKST'));
  end if;
  foreach v_item in array string_to_array(coalesce(upper(v_parts ->> 'BYDAY'), ''), ',') loop
    v_match := regexp_match(btrim(v_item), '^([+-]?[0-9]{1,2})?(MO|TU|WE|TH|FR|SA|SU)$');
    continue when v_match is null;
    v_alldays := v_alldays || array_position(v_names, v_match[2]);
    if v_match[1] is not null and v_match[1]::integer <> 0 then
      v_ordinals := v_ordinals || v_match[1]::integer;
      v_ordinal_days := v_ordinal_days || array_position(v_names, v_match[2]);
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYMONTHDAY', ''), ',') loop
    if btrim(v_item) ~ '^[+-]?[0-9]{1,2}$' and btrim(v_item)::integer <> 0 then
      v_bymonthday := v_bymonthday || btrim(v_item)::integer;
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYMONTH', ''), ',') loop
    if btrim(v_item) ~ '^[0-9]{1,2}$' and btrim(v_item)::integer between 1 and 12 then
      v_bymonth := v_bymonth || btrim(v_item)::integer;
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYSETPOS', ''), ',') loop
    if btrim(v_item) ~ '^[+-]?[0-9]{1,3}$' and btrim(v_item)::integer <> 0 then
      v_bysetpos := v_bysetpos || btrim(v_item)::integer;
    end if;
  end loop;
  -- Without COUNT, start a period before the window instead of at dtstart.
  if v_count is null then
    v_target := (v_from at time zone coalesce(rrule_occurrences.tz, 'UTC'))::date;
    if v_target > v_anchor then
      v_periods := case v_freq
        when 'DAILY' then v_target - v_anchor
        when 'WEEKLY' then floor((v_target - (v_anchor - ((extract(isodow from v_anchor)::integer - v_wkst + 7) % 7)))::numeric / 7)::integer
        when 'MONTHLY' then (extract(year from v_target)::integer - extract(year from v_anchor)::integer) * 12 + extract(month from v_target)::integer - extract(month from v_anchor)::integer
        else extract(year from v_target)::integer - extract(year from v_anchor)::integer
      end;
      v_first := greatest(0, floor(v_periods::numeric / v_interval)::integer - 1);
    end if;
  end if;
  for v_index in v_first .. v_first + 3999 loop
    v_dates := '{}';
    if v_freq = 'DAILY' then
      v_date := v_anchor + v_index * v_interval;
      v_len := extract(day from (date_trunc('month', v_date) + interval '1 month' - interval '1 day'))::integer;
      -- BYDAY, BYMONTHDAY and BYMONTH limit a daily rule.
      if (cardinality(v_alldays) = 0 or extract(isodow from v_date)::integer = any (v_alldays))
        and (cardinality(v_bymonthday) = 0 or extract(day from v_date)::integer = any (
          select case when m > 0 then m else v_len + m + 1 end from unnest(v_bymonthday) m))
        and (cardinality(v_bymonth) = 0 or extract(month from v_date)::integer = any (v_bymonth)) then
        v_dates := array[v_date];
      end if;
    elsif v_freq = 'WEEKLY' then
      v_week := v_anchor - ((extract(isodow from v_anchor)::integer - v_wkst + 7) % 7) + v_index * v_interval * 7;
      select coalesce(array_agg(v_week + ((d - v_wkst + 7) % 7)), '{}') into v_dates
      from unnest(case when cardinality(v_alldays) = 0 then array[extract(isodow from v_anchor)::integer] else v_alldays end) d
      where cardinality(v_bymonth) = 0 or extract(month from v_week + ((d - v_wkst + 7) % 7))::integer = any (v_bymonth);
    else
      if v_freq = 'MONTHLY' then
        v_moved := (v_anchor + make_interval(months => v_index * v_interval))::date;
      else
        v_moved := (v_anchor + make_interval(years => v_index * v_interval))::date;
      end if;
      v_year := extract(year from v_moved)::integer;
      -- BYMONTH expands a yearly rule and limits a monthly one.
      foreach v_month in array case
        when cardinality(v_bymonth) = 0 then array[extract(month from v_moved)::integer]
        when v_freq = 'YEARLY' then v_bymonth
        when extract(month from v_moved)::integer = any (v_bymonth) then array[extract(month from v_moved)::integer]
        else '{}'::integer[]
      end loop
        v_len := extract(day from (make_date(v_year, v_month, 1) + interval '1 month' - interval '1 day'))::integer;
        if cardinality(v_ordinals) > 0 then
          for v_i in 1 .. cardinality(v_ordinals) loop
            if v_ordinals[v_i] > 0 then
              v_day := 1 + ((v_ordinal_days[v_i] - extract(isodow from make_date(v_year, v_month, 1))::integer + 7) % 7) + (v_ordinals[v_i] - 1) * 7;
            else
              v_day := v_len - ((extract(isodow from make_date(v_year, v_month, v_len))::integer - v_ordinal_days[v_i] + 7) % 7) + (v_ordinals[v_i] + 1) * 7;
            end if;
            if v_day between 1 and v_len then
              v_dates := v_dates || make_date(v_year, v_month, v_day);
            end if;
          end loop;
        elsif cardinality(v_alldays) > 0 then
          v_dates := v_dates || array(
            select make_date(v_year, v_month, d) from generate_series(1, v_len) d
            where extract(isodow from make_date(v_year, v_month, d))::integer = any (v_alldays)
          );
        elsif cardinality(v_bymonthday) > 0 then
          foreach v_day in array v_bymonthday loop
            v_day := case when v_day > 0 then v_day else v_len + v_day + 1 end;
            if v_day between 1 and v_len then
              v_dates := v_dates || make_date(v_year, v_month, v_day);
            end if;
          end loop;
        -- The day of dtstart, skipped in a month that lacks it.
        elsif extract(day from v_anchor)::integer <= v_len then
          v_dates := v_dates || make_date(v_year, v_month, extract(day from v_anchor)::integer);
        end if;
      end loop;
    end if;
    if cardinality(v_bysetpos) > 0 and cardinality(v_dates) > 0 then
      select array_agg(d order by d) into v_sorted from (select distinct d from unnest(v_dates) d) s;
      select coalesce(array_agg(distinct v_sorted[case when p > 0 then p else cardinality(v_sorted) + p + 1 end]), '{}') into v_dates
      from unnest(v_bysetpos) p
      where (case when p > 0 then p else cardinality(v_sorted) + p + 1 end) between 1 and cardinality(v_sorted);
    end if;
    foreach v_date in array coalesce((select array_agg(d order by d) from unnest(v_dates) d), '{}') loop
      v_when := (v_date + v_time) at time zone coalesce(rrule_occurrences.tz, 'UTC');
      -- A wall time that happens twice (DST ends) takes the earlier instant,
      -- as Temporal's compatible disambiguation does; Postgres takes the later.
      if ((v_when - interval '1 hour') at time zone coalesce(rrule_occurrences.tz, 'UTC')) = v_date + v_time then
        v_when := v_when - interval '1 hour';
      elsif ((v_when - interval '30 minutes') at time zone coalesce(rrule_occurrences.tz, 'UTC')) = v_date + v_time then
        v_when := v_when - interval '30 minutes';
      end if;
      continue when v_when < rrule_occurrences.dtstart;
      if v_until is not null and v_when > v_until then
        return;
      end if;
      v_generated := v_generated + 1;
      if v_count is not null and v_generated > v_count then
        return;
      end if;
      if v_when >= v_to then
        return;
      end if;
      continue when v_when < v_from;
      return next v_when;
      v_found := v_found + 1;
      if v_found >= 1000 then
        return;
      end if;
    end loop;
  end loop;
end;
$$;
revoke execute on function better_supabase.rrule_occurrences(text, timestamptz, text, tstzrange) from public, anon;
grant execute on function better_supabase.rrule_occurrences(text, timestamptz, text, tstzrange) to authenticated, service_role;

-- The first start after the instant after, or null when the rule has ended.
create or replace function better_supabase.rrule_next(rule text, dtstart timestamptz, tz text, after timestamptz)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select o from better_supabase.rrule_occurrences(rrule_next.rule, rrule_next.dtstart, rrule_next.tz, tstzrange(rrule_next.after, null, '(]')) o
  where o > rrule_next.after
  order by o
  limit 1
$$;
revoke execute on function better_supabase.rrule_next(text, timestamptz, text, timestamptz) from public, anon;
grant execute on function better_supabase.rrule_next(text, timestamptz, text, timestamptz) to authenticated, service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_176_recurrence.sql
-- better-supabase module: recurrence
-- @bsb-block-data recurrence
-- @bsb-hash sha256:17a00515ab36dc8e8ed14219001282f39566955b8b570a34f4cede67b19ca745
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('recurrence', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_176_recurrence.sql
-- better-supabase module: recurrence
-- @bsb-block recurrence@1 managed
-- @bsb-hash sha256:1b447d4fd2cfb2542493ebd4146fcbec9dcf7cb3e67e9df2a888c702dddabf95
-- An RFC 5545 expander in SQL: rrule_occurrences lists the instants a rule starts in a range, rrule_next gives the first after an instant, and rrule_problem and rrule_normalize check and rewrite a rule on write, matching validateRrule, normalizeRrule and the expander in better-supabase/recurrence.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;

-- The first reason rule is not an RRULE both expanders follow, or null: an
-- unknown or repeated part, a part they can't expand, COUNT with UNTIL, or a
-- BY value out of its RFC 5545 range. validateRrule in TypeScript lists the
-- same problems in the same order.
create or replace function better_supabase.rrule_problem(rule text)
returns text
language plpgsql
immutable
parallel safe
set search_path = ''
as $$
declare
  v_body text := btrim(regexp_replace(btrim(coalesce(rrule_problem.rule, '')), '^RRULE:', '', 'i'));
  v_parts jsonb := '{}'::jsonb;
  v_item text;
  v_name text;
  v_value text;
  v_freq text;
  v_match text[];
  v_ordinal boolean := false;
  v_plain boolean := false;
  v_number integer;
  v_year integer;
  v_month integer;
  v_day integer;
  v_names constant text[] := array['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
begin
  foreach v_item in array case when v_body = '' then '{}'::text[] else string_to_array(v_body, ';') end loop
    v_name := case when position('=' in v_item) = 0 then '' else upper(btrim(split_part(v_item, '=', 1))) end;
    if v_name = '' then
      return format('part "%s" is not NAME=VALUE', v_item);
    end if;
    if v_parts ? v_name then
      return v_name || ' appears more than once';
    end if;
    if v_name in ('BYSECOND', 'BYMINUTE', 'BYHOUR', 'BYWEEKNO', 'BYYEARDAY') then
      return v_name || ' is not supported';
    end if;
    if v_name not in ('FREQ', 'INTERVAL', 'COUNT', 'UNTIL', 'BYDAY', 'BYMONTHDAY', 'BYMONTH', 'BYSETPOS', 'WKST') then
      return v_name || ' is not an RRULE part';
    end if;
    v_value := upper(btrim(substr(v_item, position('=' in v_item) + 1)));
    if v_value = '' then
      return v_name || ' needs a value';
    end if;
    v_parts := v_parts || jsonb_build_object(v_name, v_value);
  end loop;
  v_freq := v_parts ->> 'FREQ';
  if v_freq is null then
    return 'FREQ is required';
  elsif v_freq in ('SECONDLY', 'MINUTELY', 'HOURLY') then
    return 'FREQ=' || v_freq || ' is not supported';
  elsif v_freq not in ('DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY') then
    return 'FREQ must be DAILY, WEEKLY, MONTHLY or YEARLY';
  end if;
  foreach v_name in array array['INTERVAL', 'COUNT'] loop
    if v_parts ? v_name and (v_parts ->> v_name !~ '^[0-9]{1,6}$' or (v_parts ->> v_name)::integer = 0) then
      return v_name || ' must be a whole number from 1 to 999999';
    end if;
  end loop;
  if v_parts ? 'UNTIL' then
    v_match := regexp_match(v_parts ->> 'UNTIL', '^([0-9]{4})([0-9]{2})([0-9]{2})(T([0-9]{2})([0-9]{2})([0-9]{2})Z)?$');
    if v_match is not null then
      v_year := v_match[1]::integer;
      v_month := v_match[2]::integer;
      v_day := v_match[3]::integer;
    end if;
    if v_match is null
      or v_year < 1 or v_month not between 1 and 12 or v_day < 1
      or v_day > extract(day from (make_date(v_year, v_month, 1) + interval '1 month' - interval '1 day'))::integer
      or (v_match[4] is not null and (v_match[5]::integer > 23 or v_match[6]::integer > 59 or v_match[7]::integer > 59)) then
      return 'UNTIL must be a date (YYYYMMDD) or a UTC date-time (YYYYMMDDTHHMMSSZ)';
    end if;
  end if;
  if v_parts ? 'COUNT' and v_parts ? 'UNTIL' then
    return 'COUNT and UNTIL can''t be used together';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYDAY', ','), '{}'::text[]) loop
    v_match := regexp_match(v_item, '^([+-]?[0-9]{1,2})?(MO|TU|WE|TH|FR|SA|SU)$');
    if v_match is null then
      return 'BYDAY value ' || v_item || ' is not a weekday';
    end if;
    if v_match[1] is null then
      v_plain := true;
    elsif v_match[1]::integer = 0 or abs(v_match[1]::integer) > 5 then
      return 'BYDAY ordinal in ' || v_item || ' must be from 1 to 5 or -5 to -1';
    else
      v_ordinal := true;
    end if;
  end loop;
  if v_ordinal and v_freq not in ('MONTHLY', 'YEARLY') then
    return 'BYDAY ordinals need FREQ=MONTHLY or YEARLY';
  end if;
  if v_ordinal and v_plain then
    return 'BYDAY can''t mix days with and without an ordinal';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYMONTHDAY', ','), '{}'::text[]) loop
    if v_item !~ '^[+-]?[0-9]{1,2}$' or v_item::integer = 0 or abs(v_item::integer) > 31 then
      return 'BYMONTHDAY value ' || v_item || ' must be from 1 to 31 or -31 to -1';
    end if;
  end loop;
  if v_parts ? 'BYMONTHDAY' and v_freq = 'WEEKLY' then
    return 'BYMONTHDAY can''t be used with FREQ=WEEKLY';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYMONTH', ','), '{}'::text[]) loop
    if v_item !~ '^[0-9]{1,2}$' or v_item::integer not between 1 and 12 then
      return 'BYMONTH value ' || v_item || ' must be from 1 to 12';
    end if;
  end loop;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYSETPOS', ','), '{}'::text[]) loop
    if v_item !~ '^[+-]?[0-9]{1,3}$' or v_item::integer = 0 or abs(v_item::integer) > 366 then
      return 'BYSETPOS value ' || v_item || ' must be from 1 to 366 or -366 to -1';
    end if;
  end loop;
  if v_parts ? 'BYSETPOS' and not (v_parts ?| array['BYDAY', 'BYMONTHDAY', 'BYMONTH']) then
    return 'BYSETPOS needs BYDAY, BYMONTHDAY or BYMONTH';
  end if;
  if v_parts ? 'WKST' and not (v_parts ->> 'WKST' = any (v_names)) then
    return 'WKST must be a weekday (MO to SU)';
  end if;
  if v_freq in ('MONTHLY', 'YEARLY') and v_parts ? 'BYDAY' and v_parts ? 'BYMONTHDAY' then
    return 'BYDAY and BYMONTHDAY together are not supported';
  end if;
  if v_freq = 'YEARLY' and v_parts ?| array['BYDAY', 'BYMONTHDAY'] and not v_parts ? 'BYMONTH' then
    return 'FREQ=YEARLY needs BYMONTH with BYDAY or BYMONTHDAY';
  end if;
  return null;
end;
$$;
revoke execute on function better_supabase.rrule_problem(text) from public, anon;
grant execute on function better_supabase.rrule_problem(text) to authenticated, service_role;

-- rule written the way normalizeRrule writes it: upper case, FREQ first, then
-- INTERVAL, BYDAY, BYMONTHDAY, BYMONTH, BYSETPOS, WKST, COUNT and UNTIL, the
-- defaults INTERVAL=1 and WKST=MO and the RRULE: prefix left out. Raises
-- REMINDER_RULE_INVALID with the problem rrule_problem names.
create or replace function better_supabase.rrule_normalize(rule text)
returns text
language plpgsql
immutable
parallel safe
set search_path = ''
as $$
declare
  v_problem text := better_supabase.rrule_problem(rrule_normalize.rule);
  v_parts jsonb;
  v_out text[];
  v_name text;
begin
  if rrule_normalize.rule is null then
    return null;
  end if;
  if v_problem is not null then
    raise exception 'Invalid RRULE: %', v_problem
      using errcode = '22023', hint = 'REMINDER_RULE_INVALID';
  end if;
  select jsonb_object_agg(upper(btrim(split_part(p, '=', 1))), upper(btrim(substr(p, position('=' in p) + 1))))
    into v_parts
  from unnest(string_to_array(btrim(regexp_replace(btrim(rrule_normalize.rule), '^RRULE:', '', 'i')), ';')) p;
  v_out := array['FREQ=' || (v_parts ->> 'FREQ')];
  if v_parts ? 'INTERVAL' and (v_parts ->> 'INTERVAL')::integer <> 1 then
    v_out := v_out || ('INTERVAL=' || (v_parts ->> 'INTERVAL')::integer);
  end if;
  if v_parts ? 'BYDAY' then
    v_out := v_out || ('BYDAY=' || (
      select string_agg(coalesce(m[1]::integer::text, '') || m[2], ',' order by n)
      from unnest(string_to_array(v_parts ->> 'BYDAY', ',')) with ordinality d(item, n)
      cross join lateral regexp_match(d.item, '^([+-]?[0-9]{1,2})?([A-Z]{2})$') as r(m)
    ));
  end if;
  foreach v_name in array array['BYMONTHDAY', 'BYMONTH', 'BYSETPOS'] loop
    if v_parts ? v_name then
      v_out := v_out || (v_name || '=' || (
        select string_agg(d.item::integer::text, ',' order by n)
        from unnest(string_to_array(v_parts ->> v_name, ',')) with ordinality d(item, n)
      ));
    end if;
  end loop;
  if v_parts ? 'WKST' and v_parts ->> 'WKST' <> 'MO' then
    v_out := v_out || ('WKST=' || (v_parts ->> 'WKST'));
  end if;
  if v_parts ? 'COUNT' then
    v_out := v_out || ('COUNT=' || (v_parts ->> 'COUNT')::integer);
  end if;
  if v_parts ? 'UNTIL' then
    v_out := v_out || ('UNTIL=' || (v_parts ->> 'UNTIL'));
  end if;
  return array_to_string(v_out, ';');
end;
$$;
revoke execute on function better_supabase.rrule_normalize(text) from public, anon;
grant execute on function better_supabase.rrule_normalize(text) to authenticated, service_role;


-- The instants an RFC 5545 RRULE starts in the range during (a half-open
-- tstzrange; an unbounded start begins at dtstart, an unbounded end runs to
-- the cap of 1000 rows). Local times stay put across daylight-saving changes.
-- A rule rrule_problem refuses counts as one occurrence at dtstart.
create or replace function better_supabase.rrule_occurrences(rule text, dtstart timestamptz, tz text, during tstzrange)
returns setof timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  v_from timestamptz := lower(rrule_occurrences.during);
  v_to timestamptz := coalesce(upper(rrule_occurrences.during), 'infinity'::timestamptz);
  v_parts jsonb;
  v_freq text;
  v_interval integer := 1;
  v_count integer;
  v_until timestamptz;
  v_alldays integer[] := '{}';
  v_ordinals integer[] := '{}';
  v_ordinal_days integer[] := '{}';
  v_bymonthday integer[] := '{}';
  v_bymonth integer[] := '{}';
  v_bysetpos integer[] := '{}';
  v_wkst integer := 1;
  v_local timestamp;
  v_anchor date;
  v_time time;
  v_week date;
  v_moved date;
  v_target date;
  v_periods integer;
  v_first integer := 0;
  v_generated integer := 0;
  v_found integer := 0;
  v_index integer;
  v_dates date[];
  v_sorted date[];
  v_date date;
  v_when timestamptz;
  v_year integer;
  v_month integer;
  v_len integer;
  v_day integer;
  v_item text;
  v_match text[];
  v_i integer;
  v_names constant text[] := array['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
begin
  if rrule_occurrences.dtstart is null or rrule_occurrences.during is null or isempty(rrule_occurrences.during) then
    return;
  end if;
  v_from := coalesce(v_from, rrule_occurrences.dtstart);
  v_local := rrule_occurrences.dtstart at time zone coalesce(rrule_occurrences.tz, 'UTC');
  v_anchor := v_local::date;
  v_time := v_local::time;
  if better_supabase.rrule_problem(rrule_occurrences.rule) is not null then
    if rrule_occurrences.dtstart >= v_from and rrule_occurrences.dtstart < v_to then
      return next rrule_occurrences.dtstart;
    end if;
    return;
  end if;
  select coalesce(jsonb_object_agg(upper(btrim(split_part(p, '=', 1))), upper(btrim(substr(p, position('=' in p) + 1)))), '{}'::jsonb)
    into v_parts
  from unnest(string_to_array(btrim(regexp_replace(btrim(rrule_occurrences.rule), '^RRULE:', '', 'i')), ';')) p;
  v_freq := v_parts ->> 'FREQ';
  if v_parts ->> 'INTERVAL' ~ '^[0-9]{1,6}$' then
    v_interval := greatest((v_parts ->> 'INTERVAL')::integer, 1);
  end if;
  if v_parts ->> 'COUNT' ~ '^[0-9]{1,6}$' then
    v_count := (v_parts ->> 'COUNT')::integer;
  end if;
  if v_parts ->> 'UNTIL' ~ '^[0-9]{8}T[0-9]{6}Z$' then
    v_until := (regexp_replace(v_parts ->> 'UNTIL', '^([0-9]{4})([0-9]{2})([0-9]{2})T([0-9]{2})([0-9]{2})([0-9]{2})Z$', '\1-\2-\3 \4:\5:\6+00'))::timestamptz;
  elsif v_parts ->> 'UNTIL' ~ '^[0-9]{8}$' then
    v_until := ((to_date(v_parts ->> 'UNTIL', 'YYYYMMDD') + 1)::timestamp at time zone coalesce(rrule_occurrences.tz, 'UTC')) - interval '1 microsecond';
  end if;
  if upper(v_parts ->> 'WKST') = any (v_names) then
    v_wkst := array_position(v_names, upper(v_parts ->> 'WKST'));
  end if;
  foreach v_item in array string_to_array(coalesce(upper(v_parts ->> 'BYDAY'), ''), ',') loop
    v_match := regexp_match(btrim(v_item), '^([+-]?[0-9]{1,2})?(MO|TU|WE|TH|FR|SA|SU)$');
    continue when v_match is null;
    v_alldays := v_alldays || array_position(v_names, v_match[2]);
    if v_match[1] is not null and v_match[1]::integer <> 0 then
      v_ordinals := v_ordinals || v_match[1]::integer;
      v_ordinal_days := v_ordinal_days || array_position(v_names, v_match[2]);
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYMONTHDAY', ''), ',') loop
    if btrim(v_item) ~ '^[+-]?[0-9]{1,2}$' and btrim(v_item)::integer <> 0 then
      v_bymonthday := v_bymonthday || btrim(v_item)::integer;
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYMONTH', ''), ',') loop
    if btrim(v_item) ~ '^[0-9]{1,2}$' and btrim(v_item)::integer between 1 and 12 then
      v_bymonth := v_bymonth || btrim(v_item)::integer;
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYSETPOS', ''), ',') loop
    if btrim(v_item) ~ '^[+-]?[0-9]{1,3}$' and btrim(v_item)::integer <> 0 then
      v_bysetpos := v_bysetpos || btrim(v_item)::integer;
    end if;
  end loop;
  -- Without COUNT, start a period before the window instead of at dtstart.
  if v_count is null then
    v_target := (v_from at time zone coalesce(rrule_occurrences.tz, 'UTC'))::date;
    if v_target > v_anchor then
      v_periods := case v_freq
        when 'DAILY' then v_target - v_anchor
        when 'WEEKLY' then floor((v_target - (v_anchor - ((extract(isodow from v_anchor)::integer - v_wkst + 7) % 7)))::numeric / 7)::integer
        when 'MONTHLY' then (extract(year from v_target)::integer - extract(year from v_anchor)::integer) * 12 + extract(month from v_target)::integer - extract(month from v_anchor)::integer
        else extract(year from v_target)::integer - extract(year from v_anchor)::integer
      end;
      v_first := greatest(0, floor(v_periods::numeric / v_interval)::integer - 1);
    end if;
  end if;
  for v_index in v_first .. v_first + 3999 loop
    v_dates := '{}';
    if v_freq = 'DAILY' then
      v_date := v_anchor + v_index * v_interval;
      v_len := extract(day from (date_trunc('month', v_date) + interval '1 month' - interval '1 day'))::integer;
      -- BYDAY, BYMONTHDAY and BYMONTH limit a daily rule.
      if (cardinality(v_alldays) = 0 or extract(isodow from v_date)::integer = any (v_alldays))
        and (cardinality(v_bymonthday) = 0 or extract(day from v_date)::integer = any (
          select case when m > 0 then m else v_len + m + 1 end from unnest(v_bymonthday) m))
        and (cardinality(v_bymonth) = 0 or extract(month from v_date)::integer = any (v_bymonth)) then
        v_dates := array[v_date];
      end if;
    elsif v_freq = 'WEEKLY' then
      v_week := v_anchor - ((extract(isodow from v_anchor)::integer - v_wkst + 7) % 7) + v_index * v_interval * 7;
      select coalesce(array_agg(v_week + ((d - v_wkst + 7) % 7)), '{}') into v_dates
      from unnest(case when cardinality(v_alldays) = 0 then array[extract(isodow from v_anchor)::integer] else v_alldays end) d
      where cardinality(v_bymonth) = 0 or extract(month from v_week + ((d - v_wkst + 7) % 7))::integer = any (v_bymonth);
    else
      if v_freq = 'MONTHLY' then
        v_moved := (v_anchor + make_interval(months => v_index * v_interval))::date;
      else
        v_moved := (v_anchor + make_interval(years => v_index * v_interval))::date;
      end if;
      v_year := extract(year from v_moved)::integer;
      -- BYMONTH expands a yearly rule and limits a monthly one.
      foreach v_month in array case
        when cardinality(v_bymonth) = 0 then array[extract(month from v_moved)::integer]
        when v_freq = 'YEARLY' then v_bymonth
        when extract(month from v_moved)::integer = any (v_bymonth) then array[extract(month from v_moved)::integer]
        else '{}'::integer[]
      end loop
        v_len := extract(day from (make_date(v_year, v_month, 1) + interval '1 month' - interval '1 day'))::integer;
        if cardinality(v_ordinals) > 0 then
          for v_i in 1 .. cardinality(v_ordinals) loop
            if v_ordinals[v_i] > 0 then
              v_day := 1 + ((v_ordinal_days[v_i] - extract(isodow from make_date(v_year, v_month, 1))::integer + 7) % 7) + (v_ordinals[v_i] - 1) * 7;
            else
              v_day := v_len - ((extract(isodow from make_date(v_year, v_month, v_len))::integer - v_ordinal_days[v_i] + 7) % 7) + (v_ordinals[v_i] + 1) * 7;
            end if;
            if v_day between 1 and v_len then
              v_dates := v_dates || make_date(v_year, v_month, v_day);
            end if;
          end loop;
        elsif cardinality(v_alldays) > 0 then
          v_dates := v_dates || array(
            select make_date(v_year, v_month, d) from generate_series(1, v_len) d
            where extract(isodow from make_date(v_year, v_month, d))::integer = any (v_alldays)
          );
        elsif cardinality(v_bymonthday) > 0 then
          foreach v_day in array v_bymonthday loop
            v_day := case when v_day > 0 then v_day else v_len + v_day + 1 end;
            if v_day between 1 and v_len then
              v_dates := v_dates || make_date(v_year, v_month, v_day);
            end if;
          end loop;
        -- The day of dtstart, skipped in a month that lacks it.
        elsif extract(day from v_anchor)::integer <= v_len then
          v_dates := v_dates || make_date(v_year, v_month, extract(day from v_anchor)::integer);
        end if;
      end loop;
    end if;
    if cardinality(v_bysetpos) > 0 and cardinality(v_dates) > 0 then
      select array_agg(d order by d) into v_sorted from (select distinct d from unnest(v_dates) d) s;
      select coalesce(array_agg(distinct v_sorted[case when p > 0 then p else cardinality(v_sorted) + p + 1 end]), '{}') into v_dates
      from unnest(v_bysetpos) p
      where (case when p > 0 then p else cardinality(v_sorted) + p + 1 end) between 1 and cardinality(v_sorted);
    end if;
    foreach v_date in array coalesce((select array_agg(d order by d) from unnest(v_dates) d), '{}') loop
      v_when := (v_date + v_time) at time zone coalesce(rrule_occurrences.tz, 'UTC');
      -- A wall time that happens twice (DST ends) takes the earlier instant,
      -- as Temporal's compatible disambiguation does; Postgres takes the later.
      if ((v_when - interval '1 hour') at time zone coalesce(rrule_occurrences.tz, 'UTC')) = v_date + v_time then
        v_when := v_when - interval '1 hour';
      elsif ((v_when - interval '30 minutes') at time zone coalesce(rrule_occurrences.tz, 'UTC')) = v_date + v_time then
        v_when := v_when - interval '30 minutes';
      end if;
      continue when v_when < rrule_occurrences.dtstart;
      if v_until is not null and v_when > v_until then
        return;
      end if;
      v_generated := v_generated + 1;
      if v_count is not null and v_generated > v_count then
        return;
      end if;
      if v_when >= v_to then
        return;
      end if;
      continue when v_when < v_from;
      return next v_when;
      v_found := v_found + 1;
      if v_found >= 1000 then
        return;
      end if;
    end loop;
  end loop;
end;
$$;
revoke execute on function better_supabase.rrule_occurrences(text, timestamptz, text, tstzrange) from public, anon;
grant execute on function better_supabase.rrule_occurrences(text, timestamptz, text, tstzrange) to authenticated, service_role;

-- The first start after the instant after, or null when the rule has ended.
create or replace function better_supabase.rrule_next(rule text, dtstart timestamptz, tz text, after timestamptz)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select o from better_supabase.rrule_occurrences(rrule_next.rule, rrule_next.dtstart, rrule_next.tz, tstzrange(rrule_next.after, null, '(]')) o
  where o > rrule_next.after
  order by o
  limit 1
$$;
revoke execute on function better_supabase.rrule_next(text, timestamptz, text, timestamptz) from public, anon;
grant execute on function better_supabase.rrule_next(text, timestamptz, text, timestamptz) to authenticated, service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_176_recurrence.sql
-- better-supabase module: recurrence
-- @bsb-block-data recurrence
-- @bsb-hash sha256:17a00515ab36dc8e8ed14219001282f39566955b8b570a34f4cede67b19ca745
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('recurrence', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_176_recurrence.sql
-- better-supabase module: recurrence
-- @bsb-block recurrence@1 managed
-- @bsb-hash sha256:b3d74f5410b566788243ae1c393c931ee3fbb7e6bc8a572f0a6fc821606a9d8a
-- An RFC 5545 expander in SQL: rrule_occurrences lists the instants a rule starts in a range, rrule_next gives the first after an instant, and rrule_problem and rrule_normalize check and rewrite a rule on write, matching validateRrule, normalizeRrule and the expander in better-supabase/recurrence.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- The first reason rule is not an RRULE both expanders follow, or null: an
-- unknown or repeated part, a part they can't expand, COUNT with UNTIL, or a
-- BY value out of its RFC 5545 range. validateRrule in TypeScript lists the
-- same problems in the same order.
create or replace function better_supabase.rrule_problem(rule text)
returns text
language plpgsql
immutable
parallel safe
set search_path = ''
as $$
declare
  v_body text := btrim(regexp_replace(btrim(coalesce(rrule_problem.rule, '')), '^RRULE:', '', 'i'));
  v_parts jsonb := '{}'::jsonb;
  v_item text;
  v_name text;
  v_value text;
  v_freq text;
  v_match text[];
  v_ordinal boolean := false;
  v_plain boolean := false;
  v_number integer;
  v_year integer;
  v_month integer;
  v_day integer;
  v_names constant text[] := array['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
begin
  foreach v_item in array case when v_body = '' then '{}'::text[] else string_to_array(v_body, ';') end loop
    v_name := case when position('=' in v_item) = 0 then '' else upper(btrim(split_part(v_item, '=', 1))) end;
    if v_name = '' then
      return format('part "%s" is not NAME=VALUE', v_item);
    end if;
    if v_parts ? v_name then
      return v_name || ' appears more than once';
    end if;
    if v_name in ('BYSECOND', 'BYMINUTE', 'BYHOUR', 'BYWEEKNO', 'BYYEARDAY') then
      return v_name || ' is not supported';
    end if;
    if v_name not in ('FREQ', 'INTERVAL', 'COUNT', 'UNTIL', 'BYDAY', 'BYMONTHDAY', 'BYMONTH', 'BYSETPOS', 'WKST') then
      return v_name || ' is not an RRULE part';
    end if;
    v_value := upper(btrim(substr(v_item, position('=' in v_item) + 1)));
    if v_value = '' then
      return v_name || ' needs a value';
    end if;
    v_parts := v_parts || jsonb_build_object(v_name, v_value);
  end loop;
  v_freq := v_parts ->> 'FREQ';
  if v_freq is null then
    return 'FREQ is required';
  elsif v_freq in ('SECONDLY', 'MINUTELY', 'HOURLY') then
    return 'FREQ=' || v_freq || ' is not supported';
  elsif v_freq not in ('DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY') then
    return 'FREQ must be DAILY, WEEKLY, MONTHLY or YEARLY';
  end if;
  foreach v_name in array array['INTERVAL', 'COUNT'] loop
    if v_parts ? v_name and (v_parts ->> v_name !~ '^[0-9]{1,6}$' or (v_parts ->> v_name)::integer = 0) then
      return v_name || ' must be a whole number from 1 to 999999';
    end if;
  end loop;
  if v_parts ? 'UNTIL' then
    v_match := regexp_match(v_parts ->> 'UNTIL', '^([0-9]{4})([0-9]{2})([0-9]{2})(T([0-9]{2})([0-9]{2})([0-9]{2})Z)?$');
    if v_match is not null then
      v_year := v_match[1]::integer;
      v_month := v_match[2]::integer;
      v_day := v_match[3]::integer;
    end if;
    if v_match is null
      or v_year < 1 or v_month not between 1 and 12 or v_day < 1
      or v_day > extract(day from (make_date(v_year, v_month, 1) + interval '1 month' - interval '1 day'))::integer
      or (v_match[4] is not null and (v_match[5]::integer > 23 or v_match[6]::integer > 59 or v_match[7]::integer > 59)) then
      return 'UNTIL must be a date (YYYYMMDD) or a UTC date-time (YYYYMMDDTHHMMSSZ)';
    end if;
  end if;
  if v_parts ? 'COUNT' and v_parts ? 'UNTIL' then
    return 'COUNT and UNTIL can''t be used together';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYDAY', ','), '{}'::text[]) loop
    v_match := regexp_match(v_item, '^([+-]?[0-9]{1,2})?(MO|TU|WE|TH|FR|SA|SU)$');
    if v_match is null then
      return 'BYDAY value ' || v_item || ' is not a weekday';
    end if;
    if v_match[1] is null then
      v_plain := true;
    elsif v_match[1]::integer = 0 or abs(v_match[1]::integer) > 5 then
      return 'BYDAY ordinal in ' || v_item || ' must be from 1 to 5 or -5 to -1';
    else
      v_ordinal := true;
    end if;
  end loop;
  if v_ordinal and v_freq not in ('MONTHLY', 'YEARLY') then
    return 'BYDAY ordinals need FREQ=MONTHLY or YEARLY';
  end if;
  if v_ordinal and v_plain then
    return 'BYDAY can''t mix days with and without an ordinal';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYMONTHDAY', ','), '{}'::text[]) loop
    if v_item !~ '^[+-]?[0-9]{1,2}$' or v_item::integer = 0 or abs(v_item::integer) > 31 then
      return 'BYMONTHDAY value ' || v_item || ' must be from 1 to 31 or -31 to -1';
    end if;
  end loop;
  if v_parts ? 'BYMONTHDAY' and v_freq = 'WEEKLY' then
    return 'BYMONTHDAY can''t be used with FREQ=WEEKLY';
  end if;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYMONTH', ','), '{}'::text[]) loop
    if v_item !~ '^[0-9]{1,2}$' or v_item::integer not between 1 and 12 then
      return 'BYMONTH value ' || v_item || ' must be from 1 to 12';
    end if;
  end loop;
  foreach v_item in array coalesce(string_to_array(v_parts ->> 'BYSETPOS', ','), '{}'::text[]) loop
    if v_item !~ '^[+-]?[0-9]{1,3}$' or v_item::integer = 0 or abs(v_item::integer) > 366 then
      return 'BYSETPOS value ' || v_item || ' must be from 1 to 366 or -366 to -1';
    end if;
  end loop;
  if v_parts ? 'BYSETPOS' and not (v_parts ?| array['BYDAY', 'BYMONTHDAY', 'BYMONTH']) then
    return 'BYSETPOS needs BYDAY, BYMONTHDAY or BYMONTH';
  end if;
  if v_parts ? 'WKST' and not (v_parts ->> 'WKST' = any (v_names)) then
    return 'WKST must be a weekday (MO to SU)';
  end if;
  if v_freq in ('MONTHLY', 'YEARLY') and v_parts ? 'BYDAY' and v_parts ? 'BYMONTHDAY' then
    return 'BYDAY and BYMONTHDAY together are not supported';
  end if;
  if v_freq = 'YEARLY' and v_parts ?| array['BYDAY', 'BYMONTHDAY'] and not v_parts ? 'BYMONTH' then
    return 'FREQ=YEARLY needs BYMONTH with BYDAY or BYMONTHDAY';
  end if;
  return null;
end;
$$;
revoke execute on function better_supabase.rrule_problem(text) from public, anon;
grant execute on function better_supabase.rrule_problem(text) to authenticated, service_role;

-- rule written the way normalizeRrule writes it: upper case, FREQ first, then
-- INTERVAL, BYDAY, BYMONTHDAY, BYMONTH, BYSETPOS, WKST, COUNT and UNTIL, the
-- defaults INTERVAL=1 and WKST=MO and the RRULE: prefix left out. Raises
-- REMINDER_RULE_INVALID with the problem rrule_problem names.
create or replace function better_supabase.rrule_normalize(rule text)
returns text
language plpgsql
immutable
parallel safe
set search_path = ''
as $$
declare
  v_problem text := better_supabase.rrule_problem(rrule_normalize.rule);
  v_parts jsonb;
  v_out text[];
  v_name text;
begin
  if rrule_normalize.rule is null then
    return null;
  end if;
  if v_problem is not null then
    raise exception 'Invalid RRULE: %', v_problem
      using errcode = '22023', hint = 'REMINDER_RULE_INVALID';
  end if;
  select jsonb_object_agg(upper(btrim(split_part(p, '=', 1))), upper(btrim(substr(p, position('=' in p) + 1))))
    into v_parts
  from unnest(string_to_array(btrim(regexp_replace(btrim(rrule_normalize.rule), '^RRULE:', '', 'i')), ';')) p;
  v_out := array['FREQ=' || (v_parts ->> 'FREQ')];
  if v_parts ? 'INTERVAL' and (v_parts ->> 'INTERVAL')::integer <> 1 then
    v_out := v_out || ('INTERVAL=' || (v_parts ->> 'INTERVAL')::integer);
  end if;
  if v_parts ? 'BYDAY' then
    v_out := v_out || ('BYDAY=' || (
      select string_agg(coalesce(m[1]::integer::text, '') || m[2], ',' order by n)
      from unnest(string_to_array(v_parts ->> 'BYDAY', ',')) with ordinality d(item, n)
      cross join lateral regexp_match(d.item, '^([+-]?[0-9]{1,2})?([A-Z]{2})$') as r(m)
    ));
  end if;
  foreach v_name in array array['BYMONTHDAY', 'BYMONTH', 'BYSETPOS'] loop
    if v_parts ? v_name then
      v_out := v_out || (v_name || '=' || (
        select string_agg(d.item::integer::text, ',' order by n)
        from unnest(string_to_array(v_parts ->> v_name, ',')) with ordinality d(item, n)
      ));
    end if;
  end loop;
  if v_parts ? 'WKST' and v_parts ->> 'WKST' <> 'MO' then
    v_out := v_out || ('WKST=' || (v_parts ->> 'WKST'));
  end if;
  if v_parts ? 'COUNT' then
    v_out := v_out || ('COUNT=' || (v_parts ->> 'COUNT')::integer);
  end if;
  if v_parts ? 'UNTIL' then
    v_out := v_out || ('UNTIL=' || (v_parts ->> 'UNTIL'));
  end if;
  return array_to_string(v_out, ';');
end;
$$;
revoke execute on function better_supabase.rrule_normalize(text) from public, anon;
grant execute on function better_supabase.rrule_normalize(text) to authenticated, service_role;


-- The instants an RFC 5545 RRULE starts in the range during (a half-open
-- tstzrange; an unbounded start begins at dtstart, an unbounded end runs to
-- the cap of 1000 rows). Local times stay put across daylight-saving changes.
-- A rule rrule_problem refuses counts as one occurrence at dtstart.
create or replace function better_supabase.rrule_occurrences(rule text, dtstart timestamptz, tz text, during tstzrange)
returns setof timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  v_from timestamptz := lower(rrule_occurrences.during);
  v_to timestamptz := coalesce(upper(rrule_occurrences.during), 'infinity'::timestamptz);
  v_parts jsonb;
  v_freq text;
  v_interval integer := 1;
  v_count integer;
  v_until timestamptz;
  v_alldays integer[] := '{}';
  v_ordinals integer[] := '{}';
  v_ordinal_days integer[] := '{}';
  v_bymonthday integer[] := '{}';
  v_bymonth integer[] := '{}';
  v_bysetpos integer[] := '{}';
  v_wkst integer := 1;
  v_local timestamp;
  v_anchor date;
  v_time time;
  v_week date;
  v_moved date;
  v_target date;
  v_periods integer;
  v_first integer := 0;
  v_generated integer := 0;
  v_found integer := 0;
  v_index integer;
  v_dates date[];
  v_sorted date[];
  v_date date;
  v_when timestamptz;
  v_year integer;
  v_month integer;
  v_len integer;
  v_day integer;
  v_item text;
  v_match text[];
  v_i integer;
  v_names constant text[] := array['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
begin
  if rrule_occurrences.dtstart is null or rrule_occurrences.during is null or isempty(rrule_occurrences.during) then
    return;
  end if;
  v_from := coalesce(v_from, rrule_occurrences.dtstart);
  v_local := rrule_occurrences.dtstart at time zone coalesce(rrule_occurrences.tz, 'UTC');
  v_anchor := v_local::date;
  v_time := v_local::time;
  if better_supabase.rrule_problem(rrule_occurrences.rule) is not null then
    if rrule_occurrences.dtstart >= v_from and rrule_occurrences.dtstart < v_to then
      return next rrule_occurrences.dtstart;
    end if;
    return;
  end if;
  select coalesce(jsonb_object_agg(upper(btrim(split_part(p, '=', 1))), upper(btrim(substr(p, position('=' in p) + 1)))), '{}'::jsonb)
    into v_parts
  from unnest(string_to_array(btrim(regexp_replace(btrim(rrule_occurrences.rule), '^RRULE:', '', 'i')), ';')) p;
  v_freq := v_parts ->> 'FREQ';
  if v_parts ->> 'INTERVAL' ~ '^[0-9]{1,6}$' then
    v_interval := greatest((v_parts ->> 'INTERVAL')::integer, 1);
  end if;
  if v_parts ->> 'COUNT' ~ '^[0-9]{1,6}$' then
    v_count := (v_parts ->> 'COUNT')::integer;
  end if;
  if v_parts ->> 'UNTIL' ~ '^[0-9]{8}T[0-9]{6}Z$' then
    v_until := (regexp_replace(v_parts ->> 'UNTIL', '^([0-9]{4})([0-9]{2})([0-9]{2})T([0-9]{2})([0-9]{2})([0-9]{2})Z$', '\1-\2-\3 \4:\5:\6+00'))::timestamptz;
  elsif v_parts ->> 'UNTIL' ~ '^[0-9]{8}$' then
    v_until := ((to_date(v_parts ->> 'UNTIL', 'YYYYMMDD') + 1)::timestamp at time zone coalesce(rrule_occurrences.tz, 'UTC')) - interval '1 microsecond';
  end if;
  if upper(v_parts ->> 'WKST') = any (v_names) then
    v_wkst := array_position(v_names, upper(v_parts ->> 'WKST'));
  end if;
  foreach v_item in array string_to_array(coalesce(upper(v_parts ->> 'BYDAY'), ''), ',') loop
    v_match := regexp_match(btrim(v_item), '^([+-]?[0-9]{1,2})?(MO|TU|WE|TH|FR|SA|SU)$');
    continue when v_match is null;
    v_alldays := v_alldays || array_position(v_names, v_match[2]);
    if v_match[1] is not null and v_match[1]::integer <> 0 then
      v_ordinals := v_ordinals || v_match[1]::integer;
      v_ordinal_days := v_ordinal_days || array_position(v_names, v_match[2]);
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYMONTHDAY', ''), ',') loop
    if btrim(v_item) ~ '^[+-]?[0-9]{1,2}$' and btrim(v_item)::integer <> 0 then
      v_bymonthday := v_bymonthday || btrim(v_item)::integer;
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYMONTH', ''), ',') loop
    if btrim(v_item) ~ '^[0-9]{1,2}$' and btrim(v_item)::integer between 1 and 12 then
      v_bymonth := v_bymonth || btrim(v_item)::integer;
    end if;
  end loop;
  foreach v_item in array string_to_array(coalesce(v_parts ->> 'BYSETPOS', ''), ',') loop
    if btrim(v_item) ~ '^[+-]?[0-9]{1,3}$' and btrim(v_item)::integer <> 0 then
      v_bysetpos := v_bysetpos || btrim(v_item)::integer;
    end if;
  end loop;
  -- Without COUNT, start a period before the window instead of at dtstart.
  if v_count is null then
    v_target := (v_from at time zone coalesce(rrule_occurrences.tz, 'UTC'))::date;
    if v_target > v_anchor then
      v_periods := case v_freq
        when 'DAILY' then v_target - v_anchor
        when 'WEEKLY' then floor((v_target - (v_anchor - ((extract(isodow from v_anchor)::integer - v_wkst + 7) % 7)))::numeric / 7)::integer
        when 'MONTHLY' then (extract(year from v_target)::integer - extract(year from v_anchor)::integer) * 12 + extract(month from v_target)::integer - extract(month from v_anchor)::integer
        else extract(year from v_target)::integer - extract(year from v_anchor)::integer
      end;
      v_first := greatest(0, floor(v_periods::numeric / v_interval)::integer - 1);
    end if;
  end if;
  for v_index in v_first .. v_first + 3999 loop
    v_dates := '{}';
    if v_freq = 'DAILY' then
      v_date := v_anchor + v_index * v_interval;
      v_len := extract(day from (date_trunc('month', v_date) + interval '1 month' - interval '1 day'))::integer;
      -- BYDAY, BYMONTHDAY and BYMONTH limit a daily rule.
      if (cardinality(v_alldays) = 0 or extract(isodow from v_date)::integer = any (v_alldays))
        and (cardinality(v_bymonthday) = 0 or extract(day from v_date)::integer = any (
          select case when m > 0 then m else v_len + m + 1 end from unnest(v_bymonthday) m))
        and (cardinality(v_bymonth) = 0 or extract(month from v_date)::integer = any (v_bymonth)) then
        v_dates := array[v_date];
      end if;
    elsif v_freq = 'WEEKLY' then
      v_week := v_anchor - ((extract(isodow from v_anchor)::integer - v_wkst + 7) % 7) + v_index * v_interval * 7;
      select coalesce(array_agg(v_week + ((d - v_wkst + 7) % 7)), '{}') into v_dates
      from unnest(case when cardinality(v_alldays) = 0 then array[extract(isodow from v_anchor)::integer] else v_alldays end) d
      where cardinality(v_bymonth) = 0 or extract(month from v_week + ((d - v_wkst + 7) % 7))::integer = any (v_bymonth);
    else
      if v_freq = 'MONTHLY' then
        v_moved := (v_anchor + make_interval(months => v_index * v_interval))::date;
      else
        v_moved := (v_anchor + make_interval(years => v_index * v_interval))::date;
      end if;
      v_year := extract(year from v_moved)::integer;
      -- BYMONTH expands a yearly rule and limits a monthly one.
      foreach v_month in array case
        when cardinality(v_bymonth) = 0 then array[extract(month from v_moved)::integer]
        when v_freq = 'YEARLY' then v_bymonth
        when extract(month from v_moved)::integer = any (v_bymonth) then array[extract(month from v_moved)::integer]
        else '{}'::integer[]
      end loop
        v_len := extract(day from (make_date(v_year, v_month, 1) + interval '1 month' - interval '1 day'))::integer;
        if cardinality(v_ordinals) > 0 then
          for v_i in 1 .. cardinality(v_ordinals) loop
            if v_ordinals[v_i] > 0 then
              v_day := 1 + ((v_ordinal_days[v_i] - extract(isodow from make_date(v_year, v_month, 1))::integer + 7) % 7) + (v_ordinals[v_i] - 1) * 7;
            else
              v_day := v_len - ((extract(isodow from make_date(v_year, v_month, v_len))::integer - v_ordinal_days[v_i] + 7) % 7) + (v_ordinals[v_i] + 1) * 7;
            end if;
            if v_day between 1 and v_len then
              v_dates := v_dates || make_date(v_year, v_month, v_day);
            end if;
          end loop;
        elsif cardinality(v_alldays) > 0 then
          v_dates := v_dates || array(
            select make_date(v_year, v_month, d) from generate_series(1, v_len) d
            where extract(isodow from make_date(v_year, v_month, d))::integer = any (v_alldays)
          );
        elsif cardinality(v_bymonthday) > 0 then
          foreach v_day in array v_bymonthday loop
            v_day := case when v_day > 0 then v_day else v_len + v_day + 1 end;
            if v_day between 1 and v_len then
              v_dates := v_dates || make_date(v_year, v_month, v_day);
            end if;
          end loop;
        -- The day of dtstart, skipped in a month that lacks it.
        elsif extract(day from v_anchor)::integer <= v_len then
          v_dates := v_dates || make_date(v_year, v_month, extract(day from v_anchor)::integer);
        end if;
      end loop;
    end if;
    if cardinality(v_bysetpos) > 0 and cardinality(v_dates) > 0 then
      select array_agg(d order by d) into v_sorted from (select distinct d from unnest(v_dates) d) s;
      select coalesce(array_agg(distinct v_sorted[case when p > 0 then p else cardinality(v_sorted) + p + 1 end]), '{}') into v_dates
      from unnest(v_bysetpos) p
      where (case when p > 0 then p else cardinality(v_sorted) + p + 1 end) between 1 and cardinality(v_sorted);
    end if;
    foreach v_date in array coalesce((select array_agg(d order by d) from unnest(v_dates) d), '{}') loop
      v_when := (v_date + v_time) at time zone coalesce(rrule_occurrences.tz, 'UTC');
      -- A wall time that happens twice (DST ends) takes the earlier instant,
      -- as Temporal's compatible disambiguation does; Postgres takes the later.
      if ((v_when - interval '1 hour') at time zone coalesce(rrule_occurrences.tz, 'UTC')) = v_date + v_time then
        v_when := v_when - interval '1 hour';
      elsif ((v_when - interval '30 minutes') at time zone coalesce(rrule_occurrences.tz, 'UTC')) = v_date + v_time then
        v_when := v_when - interval '30 minutes';
      end if;
      continue when v_when < rrule_occurrences.dtstart;
      if v_until is not null and v_when > v_until then
        return;
      end if;
      v_generated := v_generated + 1;
      if v_count is not null and v_generated > v_count then
        return;
      end if;
      if v_when >= v_to then
        return;
      end if;
      continue when v_when < v_from;
      return next v_when;
      v_found := v_found + 1;
      if v_found >= 1000 then
        return;
      end if;
    end loop;
  end loop;
end;
$$;
revoke execute on function better_supabase.rrule_occurrences(text, timestamptz, text, tstzrange) from public, anon;
grant execute on function better_supabase.rrule_occurrences(text, timestamptz, text, tstzrange) to authenticated, service_role;

-- The first start after the instant after, or null when the rule has ended.
create or replace function better_supabase.rrule_next(rule text, dtstart timestamptz, tz text, after timestamptz)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select o from better_supabase.rrule_occurrences(rrule_next.rule, rrule_next.dtstart, rrule_next.tz, tstzrange(rrule_next.after, null, '(]')) o
  where o > rrule_next.after
  order by o
  limit 1
$$;
revoke execute on function better_supabase.rrule_next(text, timestamptz, text, timestamptz) from public, anon;
grant execute on function better_supabase.rrule_next(text, timestamptz, text, timestamptz) to authenticated, service_role;

-- blocks.recurrence.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."rrule_problem"(rule text)
returns text
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."rrule_problem"($1) $$;
revoke execute on function "api"."rrule_problem"(text) from public, anon;
grant execute on function "api"."rrule_problem"(text) to authenticated, service_role;

create or replace function "api"."rrule_normalize"(rule text)
returns text
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."rrule_normalize"($1) $$;
revoke execute on function "api"."rrule_normalize"(text) from public, anon;
grant execute on function "api"."rrule_normalize"(text) to authenticated, service_role;

create or replace function "api"."rrule_occurrences"(rule text, dtstart timestamptz, tz text, during tstzrange)
returns setof timestamptz
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."rrule_occurrences"($1, $2, $3, $4) $$;
revoke execute on function "api"."rrule_occurrences"(text, timestamptz, text, tstzrange) from public, anon;
grant execute on function "api"."rrule_occurrences"(text, timestamptz, text, tstzrange) to authenticated, service_role;

create or replace function "api"."rrule_next"(rule text, dtstart timestamptz, tz text, after timestamptz)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."rrule_next"($1, $2, $3, $4) $$;
revoke execute on function "api"."rrule_next"(text, timestamptz, text, timestamptz) from public, anon;
grant execute on function "api"."rrule_next"(text, timestamptz, text, timestamptz) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_176_recurrence.sql
-- better-supabase module: recurrence
-- @bsb-block-data recurrence
-- @bsb-hash sha256:17a00515ab36dc8e8ed14219001282f39566955b8b570a34f4cede67b19ca745
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('recurrence', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
