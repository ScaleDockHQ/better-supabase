-- ==== alone: schema supabase/schemas/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block public-holidays@1 managed
-- @bsb-hash sha256:f0c6b25fff828bc80f71ed65cac5a3189ebaea21b7c1040bc09370a3fa1155c7
-- Public holiday calendars per country and region, seeded from built-in days for 2026 to 2030 and edited by hand, with a lookup that attendance, sick leave and time rules use to tell a holiday from a working day.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Public holidays: a calendar per country or region, seeded from built-in
-- days for 2026 to 2030 and edited by hand. Attendance, sick leave and time
-- rules read it; nothing here posts or blocks anything.

-- A holiday calendar of one country, or of one region of it, which holds the
-- national days and the region's own.
create table "better_supabase"."holiday_calendars" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "country" char(2) not null constraint bsb_holiday_calendars_country_check check ("country" ~ '^[A-Z]{2}$'),
  "region" text constraint bsb_holiday_calendars_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$'),
  "name" text not null constraint bsb_holiday_calendars_name_check check (length("name") >= 1 and length("name") <= 200),
  "created_at" timestamptz not null default now()
);
create unique index "holiday_calendars_place_key" on "better_supabase"."holiday_calendars" ("tenant_id", "country", coalesce("region", ''));
alter table "better_supabase"."holiday_calendars" enable row level security;
revoke all on "better_supabase"."holiday_calendars" from public, anon, authenticated;
grant select on "better_supabase"."holiday_calendars" to authenticated;
grant all on "better_supabase"."holiday_calendars" to service_role;
create policy bsb_holiday_calendars_read on "better_supabase"."holiday_calendars"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

create table "better_supabase"."public_holidays" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "calendar_id" uuid not null references "better_supabase"."holiday_calendars" ("id") on delete cascade,
  "on_date" date not null,
  "name" text not null constraint bsb_public_holidays_name_check check (length("name") >= 1 and length("name") <= 200),
  unique ("calendar_id", "on_date")
);
create index "public_holidays_on_idx" on "better_supabase"."public_holidays" ("tenant_id", "on_date");
alter table "better_supabase"."public_holidays" enable row level security;
revoke all on "better_supabase"."public_holidays" from public, anon, authenticated;
grant select on "better_supabase"."public_holidays" to authenticated;
grant all on "better_supabase"."public_holidays" to service_role;
create policy bsb_public_holidays_read on "better_supabase"."public_holidays"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

-- The calendar of a country or region, created when it is missing. region is
-- null for the country's national calendar.

create or replace function "better_supabase"."save_holiday_calendar"(tenant uuid, country text, region text default null, name text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_country text := upper(trim(save_holiday_calendar.country));
  v_region text := nullif(upper(trim(coalesce(save_holiday_calendar.region, ''))), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_holiday_calendar.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_country !~ '^[A-Z]{2}$' or (v_region is not null and v_region !~ '^[A-Z0-9]{1,6}$') then
    raise exception 'country is a two-letter code and region is up to six letters or digits' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x
    where x."tenant_id" = save_holiday_calendar.tenant and x."country" = v_country and x."region" is not distinct from v_region;
  if found then
    if nullif(trim(save_holiday_calendar.name), '') is not null then
      update "better_supabase"."holiday_calendars" x set "name" = trim(save_holiday_calendar.name) where x."id" = v_row."id" returning * into v_row;
    end if;
  else
    insert into "better_supabase"."holiday_calendars" ("tenant_id", "country", "region", "name")
    values (save_holiday_calendar.tenant, v_country, v_region,
      coalesce(nullif(trim(save_holiday_calendar.name), ''), 'Public holidays (' || v_country || coalesce(' ' || v_region, '') || ')'))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_holiday_calendar"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."save_holiday_calendar"(uuid, text, text, text) to authenticated, service_role;

-- Fills the calendar of a country, or of one of its regions, with the built-in
-- days of 2026 to 2030: the national days, and for a region its own on top.
-- Days already on the calendar keep their names. Returns the calendar and how
-- many days were added. A country the module has no days for gets an empty
-- calendar to fill by hand.
create or replace function "better_supabase"."seed_public_holidays"(tenant uuid, country text, region text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_data jsonb := '{"NL":{"":[["2026-01-01","Nieuwjaarsdag"],["2026-04-03","Goede Vrijdag"],["2026-04-05","Eerste Paasdag"],["2026-04-06","Tweede Paasdag"],["2026-04-27","Koningsdag"],["2026-05-14","Hemelvaartsdag"],["2026-05-24","Eerste Pinksterdag"],["2026-05-25","Tweede Pinksterdag"],["2026-12-25","Eerste Kerstdag"],["2026-12-26","Tweede Kerstdag"],["2027-01-01","Nieuwjaarsdag"],["2027-03-26","Goede Vrijdag"],["2027-03-28","Eerste Paasdag"],["2027-03-29","Tweede Paasdag"],["2027-04-27","Koningsdag"],["2027-05-06","Hemelvaartsdag"],["2027-05-16","Eerste Pinksterdag"],["2027-05-17","Tweede Pinksterdag"],["2027-12-25","Eerste Kerstdag"],["2027-12-26","Tweede Kerstdag"],["2028-01-01","Nieuwjaarsdag"],["2028-04-14","Goede Vrijdag"],["2028-04-16","Eerste Paasdag"],["2028-04-17","Tweede Paasdag"],["2028-04-27","Koningsdag"],["2028-05-25","Hemelvaartsdag"],["2028-06-04","Eerste Pinksterdag"],["2028-06-05","Tweede Pinksterdag"],["2028-12-25","Eerste Kerstdag"],["2028-12-26","Tweede Kerstdag"],["2029-01-01","Nieuwjaarsdag"],["2029-03-30","Goede Vrijdag"],["2029-04-01","Eerste Paasdag"],["2029-04-02","Tweede Paasdag"],["2029-04-27","Koningsdag"],["2029-05-10","Hemelvaartsdag"],["2029-05-20","Eerste Pinksterdag"],["2029-05-21","Tweede Pinksterdag"],["2029-12-25","Eerste Kerstdag"],["2029-12-26","Tweede Kerstdag"],["2030-01-01","Nieuwjaarsdag"],["2030-04-19","Goede Vrijdag"],["2030-04-21","Eerste Paasdag"],["2030-04-22","Tweede Paasdag"],["2030-04-27","Koningsdag"],["2030-05-30","Hemelvaartsdag"],["2030-06-09","Eerste Pinksterdag"],["2030-06-10","Tweede Pinksterdag"],["2030-12-25","Eerste Kerstdag"],["2030-12-26","Tweede Kerstdag"]]},"DE":{"":[["2026-01-01","Neujahr"],["2026-04-03","Karfreitag"],["2026-04-06","Ostermontag"],["2026-05-01","Tag der Arbeit"],["2026-05-14","Christi Himmelfahrt"],["2026-05-25","Pfingstmontag"],["2026-10-03","Tag der Deutschen Einheit"],["2026-12-25","1. Weihnachtstag"],["2026-12-26","2. Weihnachtstag"],["2027-01-01","Neujahr"],["2027-03-26","Karfreitag"],["2027-03-29","Ostermontag"],["2027-05-01","Tag der Arbeit"],["2027-05-06","Christi Himmelfahrt"],["2027-05-17","Pfingstmontag"],["2027-10-03","Tag der Deutschen Einheit"],["2027-12-25","1. Weihnachtstag"],["2027-12-26","2. Weihnachtstag"],["2028-01-01","Neujahr"],["2028-04-14","Karfreitag"],["2028-04-17","Ostermontag"],["2028-05-01","Tag der Arbeit"],["2028-05-25","Christi Himmelfahrt"],["2028-06-05","Pfingstmontag"],["2028-10-03","Tag der Deutschen Einheit"],["2028-12-25","1. Weihnachtstag"],["2028-12-26","2. Weihnachtstag"],["2029-01-01","Neujahr"],["2029-03-30","Karfreitag"],["2029-04-02","Ostermontag"],["2029-05-01","Tag der Arbeit"],["2029-05-10","Christi Himmelfahrt"],["2029-05-21","Pfingstmontag"],["2029-10-03","Tag der Deutschen Einheit"],["2029-12-25","1. Weihnachtstag"],["2029-12-26","2. Weihnachtstag"],["2030-01-01","Neujahr"],["2030-04-19","Karfreitag"],["2030-04-22","Ostermontag"],["2030-05-01","Tag der Arbeit"],["2030-05-30","Christi Himmelfahrt"],["2030-06-10","Pfingstmontag"],["2030-10-03","Tag der Deutschen Einheit"],["2030-12-25","1. Weihnachtstag"],["2030-12-26","2. Weihnachtstag"]],"BW":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BY":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BE":[["2026-03-08","Internationaler Frauentag"],["2027-03-08","Internationaler Frauentag"],["2028-03-08","Internationaler Frauentag"],["2029-03-08","Internationaler Frauentag"],["2030-03-08","Internationaler Frauentag"]],"NW":[["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]]},"FR":{"":[["2026-01-01","Jour de l''An"],["2026-04-06","Lundi de Pâques"],["2026-05-01","Fête du Travail"],["2026-05-08","Victoire 1945"],["2026-05-14","Ascension"],["2026-05-25","Lundi de Pentecôte"],["2026-07-14","Fête nationale"],["2026-08-15","Assomption"],["2026-11-01","Toussaint"],["2026-11-11","Armistice 1918"],["2026-12-25","Noël"],["2027-01-01","Jour de l''An"],["2027-03-29","Lundi de Pâques"],["2027-05-01","Fête du Travail"],["2027-05-08","Victoire 1945"],["2027-05-06","Ascension"],["2027-05-17","Lundi de Pentecôte"],["2027-07-14","Fête nationale"],["2027-08-15","Assomption"],["2027-11-01","Toussaint"],["2027-11-11","Armistice 1918"],["2027-12-25","Noël"],["2028-01-01","Jour de l''An"],["2028-04-17","Lundi de Pâques"],["2028-05-01","Fête du Travail"],["2028-05-08","Victoire 1945"],["2028-05-25","Ascension"],["2028-06-05","Lundi de Pentecôte"],["2028-07-14","Fête nationale"],["2028-08-15","Assomption"],["2028-11-01","Toussaint"],["2028-11-11","Armistice 1918"],["2028-12-25","Noël"],["2029-01-01","Jour de l''An"],["2029-04-02","Lundi de Pâques"],["2029-05-01","Fête du Travail"],["2029-05-08","Victoire 1945"],["2029-05-10","Ascension"],["2029-05-21","Lundi de Pentecôte"],["2029-07-14","Fête nationale"],["2029-08-15","Assomption"],["2029-11-01","Toussaint"],["2029-11-11","Armistice 1918"],["2029-12-25","Noël"],["2030-01-01","Jour de l''An"],["2030-04-22","Lundi de Pâques"],["2030-05-01","Fête du Travail"],["2030-05-08","Victoire 1945"],["2030-05-30","Ascension"],["2030-06-10","Lundi de Pentecôte"],["2030-07-14","Fête nationale"],["2030-08-15","Assomption"],["2030-11-01","Toussaint"],["2030-11-11","Armistice 1918"],["2030-12-25","Noël"]],"AM":[["2026-04-03","Vendredi saint"],["2026-12-26","Saint-Étienne"],["2027-03-26","Vendredi saint"],["2027-12-26","Saint-Étienne"],["2028-04-14","Vendredi saint"],["2028-12-26","Saint-Étienne"],["2029-03-30","Vendredi saint"],["2029-12-26","Saint-Étienne"],["2030-04-19","Vendredi saint"],["2030-12-26","Saint-Étienne"]]},"GB":{"":[["2026-01-01","New Year''s Day"],["2026-04-03","Good Friday"],["2026-04-06","Easter Monday"],["2026-05-04","Early May bank holiday"],["2026-05-25","Spring bank holiday"],["2026-08-31","Summer bank holiday"],["2026-12-25","Christmas Day"],["2026-12-28","Boxing Day"],["2027-01-01","New Year''s Day"],["2027-03-26","Good Friday"],["2027-03-29","Easter Monday"],["2027-05-03","Early May bank holiday"],["2027-05-31","Spring bank holiday"],["2027-08-30","Summer bank holiday"],["2027-12-27","Christmas Day"],["2027-12-28","Boxing Day"],["2028-01-03","New Year''s Day"],["2028-04-14","Good Friday"],["2028-04-17","Easter Monday"],["2028-05-01","Early May bank holiday"],["2028-05-29","Spring bank holiday"],["2028-08-28","Summer bank holiday"],["2028-12-25","Christmas Day"],["2028-12-26","Boxing Day"],["2029-01-01","New Year''s Day"],["2029-03-30","Good Friday"],["2029-04-02","Easter Monday"],["2029-05-07","Early May bank holiday"],["2029-05-28","Spring bank holiday"],["2029-08-27","Summer bank holiday"],["2029-12-25","Christmas Day"],["2029-12-26","Boxing Day"],["2030-01-01","New Year''s Day"],["2030-04-19","Good Friday"],["2030-04-22","Easter Monday"],["2030-05-06","Early May bank holiday"],["2030-05-27","Spring bank holiday"],["2030-08-26","Summer bank holiday"],["2030-12-25","Christmas Day"],["2030-12-26","Boxing Day"]],"SCT":[["2026-01-02","2nd January"],["2026-11-30","St Andrew''s Day"],["2027-01-02","2nd January"],["2027-11-30","St Andrew''s Day"],["2028-01-02","2nd January"],["2028-11-30","St Andrew''s Day"],["2029-01-02","2nd January"],["2029-11-30","St Andrew''s Day"],["2030-01-02","2nd January"],["2030-11-30","St Andrew''s Day"]],"NIR":[["2026-03-17","St Patrick''s Day"],["2026-07-12","Battle of the Boyne"],["2027-03-17","St Patrick''s Day"],["2027-07-12","Battle of the Boyne"],["2028-03-17","St Patrick''s Day"],["2028-07-12","Battle of the Boyne"],["2029-03-17","St Patrick''s Day"],["2029-07-12","Battle of the Boyne"],["2030-03-17","St Patrick''s Day"],["2030-07-12","Battle of the Boyne"]]},"US":{"":[["2026-01-01","New Year''s Day"],["2026-01-19","Martin Luther King Jr. Day"],["2026-02-16","Presidents'' Day"],["2026-05-25","Memorial Day"],["2026-06-19","Juneteenth"],["2026-07-04","Independence Day"],["2026-09-07","Labor Day"],["2026-10-12","Columbus Day"],["2026-11-11","Veterans Day"],["2026-11-26","Thanksgiving Day"],["2026-12-25","Christmas Day"],["2027-01-01","New Year''s Day"],["2027-01-18","Martin Luther King Jr. Day"],["2027-02-15","Presidents'' Day"],["2027-05-31","Memorial Day"],["2027-06-19","Juneteenth"],["2027-07-04","Independence Day"],["2027-09-06","Labor Day"],["2027-10-11","Columbus Day"],["2027-11-11","Veterans Day"],["2027-11-25","Thanksgiving Day"],["2027-12-25","Christmas Day"],["2028-01-01","New Year''s Day"],["2028-01-17","Martin Luther King Jr. Day"],["2028-02-21","Presidents'' Day"],["2028-05-29","Memorial Day"],["2028-06-19","Juneteenth"],["2028-07-04","Independence Day"],["2028-09-04","Labor Day"],["2028-10-09","Columbus Day"],["2028-11-11","Veterans Day"],["2028-11-23","Thanksgiving Day"],["2028-12-25","Christmas Day"],["2029-01-01","New Year''s Day"],["2029-01-15","Martin Luther King Jr. Day"],["2029-02-19","Presidents'' Day"],["2029-05-28","Memorial Day"],["2029-06-19","Juneteenth"],["2029-07-04","Independence Day"],["2029-09-03","Labor Day"],["2029-10-08","Columbus Day"],["2029-11-11","Veterans Day"],["2029-11-22","Thanksgiving Day"],["2029-12-25","Christmas Day"],["2030-01-01","New Year''s Day"],["2030-01-21","Martin Luther King Jr. Day"],["2030-02-18","Presidents'' Day"],["2030-05-27","Memorial Day"],["2030-06-19","Juneteenth"],["2030-07-04","Independence Day"],["2030-09-02","Labor Day"],["2030-10-14","Columbus Day"],["2030-11-11","Veterans Day"],["2030-11-28","Thanksgiving Day"],["2030-12-25","Christmas Day"]]}}'::jsonb;
  v_country text := upper(trim(seed_public_holidays.country));
  v_region text := nullif(upper(trim(coalesce(seed_public_holidays.region, ''))), '');
  v_calendar jsonb;
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', seed_public_holidays.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_region is not null and not (v_data -> v_country ? v_region) then
    raise exception 'no built-in days for that region; add them by hand' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  v_calendar := "better_supabase"."save_holiday_calendar"(seed_public_holidays.tenant, v_country, v_region, null);
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = (v_calendar ->> 'id')::uuid;
  insert into "better_supabase"."public_holidays" ("tenant_id", "calendar_id", "on_date", "name")
  select v_row."tenant_id", v_row."id", (d ->> 0)::date, d ->> 1
  from jsonb_array_elements(coalesce(v_data -> v_country -> '', '[]'::jsonb) || case when v_region is null then '[]'::jsonb else coalesce(v_data -> v_country -> v_region, '[]'::jsonb) end) d
  on conflict ("calendar_id", "on_date") do nothing;
  get diagnostics v_added = row_count;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = v_row."id")) || jsonb_build_object('added', v_added);
end;
$$;
revoke execute on function "better_supabase"."seed_public_holidays"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."seed_public_holidays"(uuid, text, text) to authenticated, service_role;

-- Adds a day to a calendar, or renames the day it already has on that date.
create or replace function "better_supabase"."upsert_public_holiday"(calendar_id uuid, on_date date, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = upsert_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  if upsert_public_holiday.on_date is null or nullif(trim(upsert_public_holiday.name), '') is null then
    raise exception 'a holiday has a date and a name' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  insert into "better_supabase"."public_holidays" ("tenant_id", "calendar_id", "on_date", "name")
  values (v_row."tenant_id", v_row."id", upsert_public_holiday.on_date, trim(upsert_public_holiday.name))
  on conflict ("calendar_id", "on_date") do update set "name" = excluded."name";
  return jsonb_build_object('calendarId', v_row."id", 'on', upsert_public_holiday.on_date, 'name', trim(upsert_public_holiday.name));
end;
$$;
revoke execute on function "better_supabase"."upsert_public_holiday"(uuid, date, text) from public, anon;
grant execute on function "better_supabase"."upsert_public_holiday"(uuid, date, text) to authenticated, service_role;

-- Removes the day a calendar has on a date. Returns whether it had one.
create or replace function "better_supabase"."delete_public_holiday"(calendar_id uuid, on_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = delete_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  delete from "better_supabase"."public_holidays" x where x."calendar_id" = v_row."id" and x."on_date" = delete_public_holiday.on_date;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."delete_public_holiday"(uuid, date) from public, anon;
grant execute on function "better_supabase"."delete_public_holiday"(uuid, date) to authenticated, service_role;

-- The organization's holiday calendars with how many days each holds.
create or replace function "better_supabase"."list_holiday_calendars"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_holiday_calendars.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'country', x."country",
      'region', x."region", 'name', x."name", 'createdAt', x."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = x."id")) order by x."country", x."region" nulls first), '[]'::jsonb)
    from "better_supabase"."holiday_calendars" x where x."tenant_id" = list_holiday_calendars.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_holiday_calendars"(uuid) from public, anon;
grant execute on function "better_supabase"."list_holiday_calendars"(uuid) to authenticated, service_role;

-- The calendar a place uses: its region's when it has one, else the country's.
create or replace function "better_supabase"."holiday_calendar_for"(tenant uuid, country text, region text default null)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."id" from "better_supabase"."holiday_calendars" x
  where x."tenant_id" = holiday_calendar_for.tenant and x."country" = upper(holiday_calendar_for.country)
    and (x."region" is null or x."region" = upper(holiday_calendar_for.region))
  order by (x."region" is not null) desc
  limit 1
$$;
revoke execute on function "better_supabase"."holiday_calendar_for"(uuid, text, text) from public, anon, authenticated;

-- The name of the public holiday on a date at a place, or null. The other
-- blocks that skip holidays call this; it checks no permission.
create or replace function "better_supabase"."public_holiday_name"(tenant uuid, on_date date, country text, region text default null)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select x."name" from "better_supabase"."public_holidays" x
  where x."calendar_id" = "better_supabase"."holiday_calendar_for"(public_holiday_name.tenant, public_holiday_name.country, public_holiday_name.region)
    and x."on_date" = public_holiday_name.on_date
$$;
revoke execute on function "better_supabase"."public_holiday_name"(uuid, date, text, text) from public, anon, authenticated;

-- Whether a date is a public holiday at a place: { isHoliday, name }.
create or replace function "better_supabase"."public_holiday_on"(tenant uuid, on_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', public_holiday_on.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  v_name := "better_supabase"."public_holiday_name"(public_holiday_on.tenant, public_holiday_on.on_date, public_holiday_on.country, public_holiday_on.region);
  return jsonb_build_object('on', public_holiday_on.on_date, 'isHoliday', v_name is not null, 'name', v_name);
end;
$$;
revoke execute on function "better_supabase"."public_holiday_on"(uuid, date, text, text) from public, anon;
grant execute on function "better_supabase"."public_holiday_on"(uuid, date, text, text) to authenticated, service_role;

-- The holidays of a place between two dates, oldest first.
create or replace function "better_supabase"."list_public_holidays"(tenant uuid, from_date date, to_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_public_holidays.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('on', x."on_date", 'name', x."name") order by x."on_date"), '[]'::jsonb)
    from "better_supabase"."public_holidays" x
    where x."calendar_id" = "better_supabase"."holiday_calendar_for"(list_public_holidays.tenant, list_public_holidays.country, list_public_holidays.region)
      and x."on_date" between list_public_holidays.from_date and list_public_holidays.to_date
  );
end;
$$;
revoke execute on function "better_supabase"."list_public_holidays"(uuid, date, date, text, text) from public, anon;
grant execute on function "better_supabase"."list_public_holidays"(uuid, date, date, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."holiday_calendars" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."holiday_calendars" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."holiday_calendars" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."holiday_calendars" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."public_holidays" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."public_holidays" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."public_holidays" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."public_holidays" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What public-holidays declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_public_holidays"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"public-holidays","level":3,"operations":{"read":"public_holidays.read","manage":"public_holidays.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_public_holidays"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_public_holidays"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block-data public-holidays
-- @bsb-hash sha256:39d83cc8c62f777c923302332df57e91a123352c659ae810eec5db13a5a0b04b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('public-holidays', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block public-holidays@1 managed
-- @bsb-hash sha256:a20907bfbe6e26e3dc0b69918c6097e9d9251371a304259a64ca5ee394c92cb2
-- Public holiday calendars per country and region, seeded from built-in days for 2026 to 2030 and edited by hand, with a lookup that attendance, sick leave and time rules use to tell a holiday from a working day.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Public holidays: a calendar per country or region, seeded from built-in
-- days for 2026 to 2030 and edited by hand. Attendance, sick leave and time
-- rules read it; nothing here posts or blocks anything.

-- A holiday calendar of one country, or of one region of it, which holds the
-- national days and the region's own.
create table "better_supabase"."holiday_calendars" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "country" char(2) not null constraint bsb_holiday_calendars_country_check check ("country" ~ '^[A-Z]{2}$'),
  "region" text constraint bsb_holiday_calendars_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$'),
  "name" text not null constraint bsb_holiday_calendars_name_check check (length("name") >= 1 and length("name") <= 200),
  "created_at" timestamptz not null default now()
);
create unique index "holiday_calendars_place_key" on "better_supabase"."holiday_calendars" ("tenant_id", "country", coalesce("region", ''));
alter table "better_supabase"."holiday_calendars" enable row level security;
revoke all on "better_supabase"."holiday_calendars" from public, anon, authenticated;
grant select on "better_supabase"."holiday_calendars" to authenticated;
grant all on "better_supabase"."holiday_calendars" to service_role;
create policy bsb_holiday_calendars_read on "better_supabase"."holiday_calendars"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

create table "better_supabase"."public_holidays" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "calendar_id" uuid not null references "better_supabase"."holiday_calendars" ("id") on delete cascade,
  "on_date" date not null,
  "name" text not null constraint bsb_public_holidays_name_check check (length("name") >= 1 and length("name") <= 200),
  unique ("calendar_id", "on_date")
);
create index "public_holidays_on_idx" on "better_supabase"."public_holidays" ("tenant_id", "on_date");
alter table "better_supabase"."public_holidays" enable row level security;
revoke all on "better_supabase"."public_holidays" from public, anon, authenticated;
grant select on "better_supabase"."public_holidays" to authenticated;
grant all on "better_supabase"."public_holidays" to service_role;
create policy bsb_public_holidays_read on "better_supabase"."public_holidays"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

-- The calendar of a country or region, created when it is missing. region is
-- null for the country's national calendar.

create or replace function "better_supabase"."save_holiday_calendar"(tenant uuid, country text, region text default null, name text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_country text := upper(trim(save_holiday_calendar.country));
  v_region text := nullif(upper(trim(coalesce(save_holiday_calendar.region, ''))), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_holiday_calendar.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_country !~ '^[A-Z]{2}$' or (v_region is not null and v_region !~ '^[A-Z0-9]{1,6}$') then
    raise exception 'country is a two-letter code and region is up to six letters or digits' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x
    where x."tenant_id" = save_holiday_calendar.tenant and x."country" = v_country and x."region" is not distinct from v_region;
  if found then
    if nullif(trim(save_holiday_calendar.name), '') is not null then
      update "better_supabase"."holiday_calendars" x set "name" = trim(save_holiday_calendar.name) where x."id" = v_row."id" returning * into v_row;
    end if;
  else
    insert into "better_supabase"."holiday_calendars" ("tenant_id", "country", "region", "name")
    values (save_holiday_calendar.tenant, v_country, v_region,
      coalesce(nullif(trim(save_holiday_calendar.name), ''), 'Public holidays (' || v_country || coalesce(' ' || v_region, '') || ')'))
    returning * into v_row;
    perform "better_supabase".emit_event('holiday_calendar.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'country', v_row."country", 'region', v_row."region", 'name', v_row."name"), 'holiday-calendars/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/public-holidays');
  perform better_supabase.audit_event(
    event_type => 'holiday_calendar.created',
    category => 'configuration',
    target_type => 'holiday_calendar',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'created a holiday calendar',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'country', v_row."country", 'region', v_row."region", 'name', v_row."name")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_holiday_calendar"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."save_holiday_calendar"(uuid, text, text, text) to authenticated, service_role;

-- Fills the calendar of a country, or of one of its regions, with the built-in
-- days of 2026 to 2030: the national days, and for a region its own on top.
-- Days already on the calendar keep their names. Returns the calendar and how
-- many days were added. A country the module has no days for gets an empty
-- calendar to fill by hand.
create or replace function "better_supabase"."seed_public_holidays"(tenant uuid, country text, region text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_data jsonb := '{"NL":{"":[["2026-01-01","Nieuwjaarsdag"],["2026-04-03","Goede Vrijdag"],["2026-04-05","Eerste Paasdag"],["2026-04-06","Tweede Paasdag"],["2026-04-27","Koningsdag"],["2026-05-14","Hemelvaartsdag"],["2026-05-24","Eerste Pinksterdag"],["2026-05-25","Tweede Pinksterdag"],["2026-12-25","Eerste Kerstdag"],["2026-12-26","Tweede Kerstdag"],["2027-01-01","Nieuwjaarsdag"],["2027-03-26","Goede Vrijdag"],["2027-03-28","Eerste Paasdag"],["2027-03-29","Tweede Paasdag"],["2027-04-27","Koningsdag"],["2027-05-06","Hemelvaartsdag"],["2027-05-16","Eerste Pinksterdag"],["2027-05-17","Tweede Pinksterdag"],["2027-12-25","Eerste Kerstdag"],["2027-12-26","Tweede Kerstdag"],["2028-01-01","Nieuwjaarsdag"],["2028-04-14","Goede Vrijdag"],["2028-04-16","Eerste Paasdag"],["2028-04-17","Tweede Paasdag"],["2028-04-27","Koningsdag"],["2028-05-25","Hemelvaartsdag"],["2028-06-04","Eerste Pinksterdag"],["2028-06-05","Tweede Pinksterdag"],["2028-12-25","Eerste Kerstdag"],["2028-12-26","Tweede Kerstdag"],["2029-01-01","Nieuwjaarsdag"],["2029-03-30","Goede Vrijdag"],["2029-04-01","Eerste Paasdag"],["2029-04-02","Tweede Paasdag"],["2029-04-27","Koningsdag"],["2029-05-10","Hemelvaartsdag"],["2029-05-20","Eerste Pinksterdag"],["2029-05-21","Tweede Pinksterdag"],["2029-12-25","Eerste Kerstdag"],["2029-12-26","Tweede Kerstdag"],["2030-01-01","Nieuwjaarsdag"],["2030-04-19","Goede Vrijdag"],["2030-04-21","Eerste Paasdag"],["2030-04-22","Tweede Paasdag"],["2030-04-27","Koningsdag"],["2030-05-30","Hemelvaartsdag"],["2030-06-09","Eerste Pinksterdag"],["2030-06-10","Tweede Pinksterdag"],["2030-12-25","Eerste Kerstdag"],["2030-12-26","Tweede Kerstdag"]]},"DE":{"":[["2026-01-01","Neujahr"],["2026-04-03","Karfreitag"],["2026-04-06","Ostermontag"],["2026-05-01","Tag der Arbeit"],["2026-05-14","Christi Himmelfahrt"],["2026-05-25","Pfingstmontag"],["2026-10-03","Tag der Deutschen Einheit"],["2026-12-25","1. Weihnachtstag"],["2026-12-26","2. Weihnachtstag"],["2027-01-01","Neujahr"],["2027-03-26","Karfreitag"],["2027-03-29","Ostermontag"],["2027-05-01","Tag der Arbeit"],["2027-05-06","Christi Himmelfahrt"],["2027-05-17","Pfingstmontag"],["2027-10-03","Tag der Deutschen Einheit"],["2027-12-25","1. Weihnachtstag"],["2027-12-26","2. Weihnachtstag"],["2028-01-01","Neujahr"],["2028-04-14","Karfreitag"],["2028-04-17","Ostermontag"],["2028-05-01","Tag der Arbeit"],["2028-05-25","Christi Himmelfahrt"],["2028-06-05","Pfingstmontag"],["2028-10-03","Tag der Deutschen Einheit"],["2028-12-25","1. Weihnachtstag"],["2028-12-26","2. Weihnachtstag"],["2029-01-01","Neujahr"],["2029-03-30","Karfreitag"],["2029-04-02","Ostermontag"],["2029-05-01","Tag der Arbeit"],["2029-05-10","Christi Himmelfahrt"],["2029-05-21","Pfingstmontag"],["2029-10-03","Tag der Deutschen Einheit"],["2029-12-25","1. Weihnachtstag"],["2029-12-26","2. Weihnachtstag"],["2030-01-01","Neujahr"],["2030-04-19","Karfreitag"],["2030-04-22","Ostermontag"],["2030-05-01","Tag der Arbeit"],["2030-05-30","Christi Himmelfahrt"],["2030-06-10","Pfingstmontag"],["2030-10-03","Tag der Deutschen Einheit"],["2030-12-25","1. Weihnachtstag"],["2030-12-26","2. Weihnachtstag"]],"BW":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BY":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BE":[["2026-03-08","Internationaler Frauentag"],["2027-03-08","Internationaler Frauentag"],["2028-03-08","Internationaler Frauentag"],["2029-03-08","Internationaler Frauentag"],["2030-03-08","Internationaler Frauentag"]],"NW":[["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]]},"FR":{"":[["2026-01-01","Jour de l''An"],["2026-04-06","Lundi de Pâques"],["2026-05-01","Fête du Travail"],["2026-05-08","Victoire 1945"],["2026-05-14","Ascension"],["2026-05-25","Lundi de Pentecôte"],["2026-07-14","Fête nationale"],["2026-08-15","Assomption"],["2026-11-01","Toussaint"],["2026-11-11","Armistice 1918"],["2026-12-25","Noël"],["2027-01-01","Jour de l''An"],["2027-03-29","Lundi de Pâques"],["2027-05-01","Fête du Travail"],["2027-05-08","Victoire 1945"],["2027-05-06","Ascension"],["2027-05-17","Lundi de Pentecôte"],["2027-07-14","Fête nationale"],["2027-08-15","Assomption"],["2027-11-01","Toussaint"],["2027-11-11","Armistice 1918"],["2027-12-25","Noël"],["2028-01-01","Jour de l''An"],["2028-04-17","Lundi de Pâques"],["2028-05-01","Fête du Travail"],["2028-05-08","Victoire 1945"],["2028-05-25","Ascension"],["2028-06-05","Lundi de Pentecôte"],["2028-07-14","Fête nationale"],["2028-08-15","Assomption"],["2028-11-01","Toussaint"],["2028-11-11","Armistice 1918"],["2028-12-25","Noël"],["2029-01-01","Jour de l''An"],["2029-04-02","Lundi de Pâques"],["2029-05-01","Fête du Travail"],["2029-05-08","Victoire 1945"],["2029-05-10","Ascension"],["2029-05-21","Lundi de Pentecôte"],["2029-07-14","Fête nationale"],["2029-08-15","Assomption"],["2029-11-01","Toussaint"],["2029-11-11","Armistice 1918"],["2029-12-25","Noël"],["2030-01-01","Jour de l''An"],["2030-04-22","Lundi de Pâques"],["2030-05-01","Fête du Travail"],["2030-05-08","Victoire 1945"],["2030-05-30","Ascension"],["2030-06-10","Lundi de Pentecôte"],["2030-07-14","Fête nationale"],["2030-08-15","Assomption"],["2030-11-01","Toussaint"],["2030-11-11","Armistice 1918"],["2030-12-25","Noël"]],"AM":[["2026-04-03","Vendredi saint"],["2026-12-26","Saint-Étienne"],["2027-03-26","Vendredi saint"],["2027-12-26","Saint-Étienne"],["2028-04-14","Vendredi saint"],["2028-12-26","Saint-Étienne"],["2029-03-30","Vendredi saint"],["2029-12-26","Saint-Étienne"],["2030-04-19","Vendredi saint"],["2030-12-26","Saint-Étienne"]]},"GB":{"":[["2026-01-01","New Year''s Day"],["2026-04-03","Good Friday"],["2026-04-06","Easter Monday"],["2026-05-04","Early May bank holiday"],["2026-05-25","Spring bank holiday"],["2026-08-31","Summer bank holiday"],["2026-12-25","Christmas Day"],["2026-12-28","Boxing Day"],["2027-01-01","New Year''s Day"],["2027-03-26","Good Friday"],["2027-03-29","Easter Monday"],["2027-05-03","Early May bank holiday"],["2027-05-31","Spring bank holiday"],["2027-08-30","Summer bank holiday"],["2027-12-27","Christmas Day"],["2027-12-28","Boxing Day"],["2028-01-03","New Year''s Day"],["2028-04-14","Good Friday"],["2028-04-17","Easter Monday"],["2028-05-01","Early May bank holiday"],["2028-05-29","Spring bank holiday"],["2028-08-28","Summer bank holiday"],["2028-12-25","Christmas Day"],["2028-12-26","Boxing Day"],["2029-01-01","New Year''s Day"],["2029-03-30","Good Friday"],["2029-04-02","Easter Monday"],["2029-05-07","Early May bank holiday"],["2029-05-28","Spring bank holiday"],["2029-08-27","Summer bank holiday"],["2029-12-25","Christmas Day"],["2029-12-26","Boxing Day"],["2030-01-01","New Year''s Day"],["2030-04-19","Good Friday"],["2030-04-22","Easter Monday"],["2030-05-06","Early May bank holiday"],["2030-05-27","Spring bank holiday"],["2030-08-26","Summer bank holiday"],["2030-12-25","Christmas Day"],["2030-12-26","Boxing Day"]],"SCT":[["2026-01-02","2nd January"],["2026-11-30","St Andrew''s Day"],["2027-01-02","2nd January"],["2027-11-30","St Andrew''s Day"],["2028-01-02","2nd January"],["2028-11-30","St Andrew''s Day"],["2029-01-02","2nd January"],["2029-11-30","St Andrew''s Day"],["2030-01-02","2nd January"],["2030-11-30","St Andrew''s Day"]],"NIR":[["2026-03-17","St Patrick''s Day"],["2026-07-12","Battle of the Boyne"],["2027-03-17","St Patrick''s Day"],["2027-07-12","Battle of the Boyne"],["2028-03-17","St Patrick''s Day"],["2028-07-12","Battle of the Boyne"],["2029-03-17","St Patrick''s Day"],["2029-07-12","Battle of the Boyne"],["2030-03-17","St Patrick''s Day"],["2030-07-12","Battle of the Boyne"]]},"US":{"":[["2026-01-01","New Year''s Day"],["2026-01-19","Martin Luther King Jr. Day"],["2026-02-16","Presidents'' Day"],["2026-05-25","Memorial Day"],["2026-06-19","Juneteenth"],["2026-07-04","Independence Day"],["2026-09-07","Labor Day"],["2026-10-12","Columbus Day"],["2026-11-11","Veterans Day"],["2026-11-26","Thanksgiving Day"],["2026-12-25","Christmas Day"],["2027-01-01","New Year''s Day"],["2027-01-18","Martin Luther King Jr. Day"],["2027-02-15","Presidents'' Day"],["2027-05-31","Memorial Day"],["2027-06-19","Juneteenth"],["2027-07-04","Independence Day"],["2027-09-06","Labor Day"],["2027-10-11","Columbus Day"],["2027-11-11","Veterans Day"],["2027-11-25","Thanksgiving Day"],["2027-12-25","Christmas Day"],["2028-01-01","New Year''s Day"],["2028-01-17","Martin Luther King Jr. Day"],["2028-02-21","Presidents'' Day"],["2028-05-29","Memorial Day"],["2028-06-19","Juneteenth"],["2028-07-04","Independence Day"],["2028-09-04","Labor Day"],["2028-10-09","Columbus Day"],["2028-11-11","Veterans Day"],["2028-11-23","Thanksgiving Day"],["2028-12-25","Christmas Day"],["2029-01-01","New Year''s Day"],["2029-01-15","Martin Luther King Jr. Day"],["2029-02-19","Presidents'' Day"],["2029-05-28","Memorial Day"],["2029-06-19","Juneteenth"],["2029-07-04","Independence Day"],["2029-09-03","Labor Day"],["2029-10-08","Columbus Day"],["2029-11-11","Veterans Day"],["2029-11-22","Thanksgiving Day"],["2029-12-25","Christmas Day"],["2030-01-01","New Year''s Day"],["2030-01-21","Martin Luther King Jr. Day"],["2030-02-18","Presidents'' Day"],["2030-05-27","Memorial Day"],["2030-06-19","Juneteenth"],["2030-07-04","Independence Day"],["2030-09-02","Labor Day"],["2030-10-14","Columbus Day"],["2030-11-11","Veterans Day"],["2030-11-28","Thanksgiving Day"],["2030-12-25","Christmas Day"]]}}'::jsonb;
  v_country text := upper(trim(seed_public_holidays.country));
  v_region text := nullif(upper(trim(coalesce(seed_public_holidays.region, ''))), '');
  v_calendar jsonb;
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', seed_public_holidays.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_region is not null and not (v_data -> v_country ? v_region) then
    raise exception 'no built-in days for that region; add them by hand' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  v_calendar := "better_supabase"."save_holiday_calendar"(seed_public_holidays.tenant, v_country, v_region, null);
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = (v_calendar ->> 'id')::uuid;
  insert into "better_supabase"."public_holidays" ("tenant_id", "calendar_id", "on_date", "name")
  select v_row."tenant_id", v_row."id", (d ->> 0)::date, d ->> 1
  from jsonb_array_elements(coalesce(v_data -> v_country -> '', '[]'::jsonb) || case when v_region is null then '[]'::jsonb else coalesce(v_data -> v_country -> v_region, '[]'::jsonb) end) d
  on conflict ("calendar_id", "on_date") do nothing;
  get diagnostics v_added = row_count;
  perform "better_supabase".emit_event('holiday_calendar.seeded', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'country', v_row."country", 'region', v_row."region", 'name', v_row."name", 'added', v_added), 'holiday-calendars/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/public-holidays');
  perform better_supabase.audit_event(
    event_type => 'holiday_calendar.seeded',
    category => 'configuration',
    target_type => 'holiday_calendar',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'seeded a holiday calendar',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'country', v_row."country", 'region', v_row."region", 'name', v_row."name", 'added', v_added)
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = v_row."id")) || jsonb_build_object('added', v_added);
end;
$$;
revoke execute on function "better_supabase"."seed_public_holidays"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."seed_public_holidays"(uuid, text, text) to authenticated, service_role;

-- Adds a day to a calendar, or renames the day it already has on that date.
create or replace function "better_supabase"."upsert_public_holiday"(calendar_id uuid, on_date date, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = upsert_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  if upsert_public_holiday.on_date is null or nullif(trim(upsert_public_holiday.name), '') is null then
    raise exception 'a holiday has a date and a name' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  insert into "better_supabase"."public_holidays" ("tenant_id", "calendar_id", "on_date", "name")
  values (v_row."tenant_id", v_row."id", upsert_public_holiday.on_date, trim(upsert_public_holiday.name))
  on conflict ("calendar_id", "on_date") do update set "name" = excluded."name";
  return jsonb_build_object('calendarId', v_row."id", 'on', upsert_public_holiday.on_date, 'name', trim(upsert_public_holiday.name));
end;
$$;
revoke execute on function "better_supabase"."upsert_public_holiday"(uuid, date, text) from public, anon;
grant execute on function "better_supabase"."upsert_public_holiday"(uuid, date, text) to authenticated, service_role;

-- Removes the day a calendar has on a date. Returns whether it had one.
create or replace function "better_supabase"."delete_public_holiday"(calendar_id uuid, on_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = delete_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  delete from "better_supabase"."public_holidays" x where x."calendar_id" = v_row."id" and x."on_date" = delete_public_holiday.on_date;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."delete_public_holiday"(uuid, date) from public, anon;
grant execute on function "better_supabase"."delete_public_holiday"(uuid, date) to authenticated, service_role;

-- The organization's holiday calendars with how many days each holds.
create or replace function "better_supabase"."list_holiday_calendars"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_holiday_calendars.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'country', x."country",
      'region', x."region", 'name', x."name", 'createdAt', x."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = x."id")) order by x."country", x."region" nulls first), '[]'::jsonb)
    from "better_supabase"."holiday_calendars" x where x."tenant_id" = list_holiday_calendars.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_holiday_calendars"(uuid) from public, anon;
grant execute on function "better_supabase"."list_holiday_calendars"(uuid) to authenticated, service_role;

-- The calendar a place uses: its region's when it has one, else the country's.
create or replace function "better_supabase"."holiday_calendar_for"(tenant uuid, country text, region text default null)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."id" from "better_supabase"."holiday_calendars" x
  where x."tenant_id" = holiday_calendar_for.tenant and x."country" = upper(holiday_calendar_for.country)
    and (x."region" is null or x."region" = upper(holiday_calendar_for.region))
  order by (x."region" is not null) desc
  limit 1
$$;
revoke execute on function "better_supabase"."holiday_calendar_for"(uuid, text, text) from public, anon, authenticated;

-- The name of the public holiday on a date at a place, or null. The other
-- blocks that skip holidays call this; it checks no permission.
create or replace function "better_supabase"."public_holiday_name"(tenant uuid, on_date date, country text, region text default null)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select x."name" from "better_supabase"."public_holidays" x
  where x."calendar_id" = "better_supabase"."holiday_calendar_for"(public_holiday_name.tenant, public_holiday_name.country, public_holiday_name.region)
    and x."on_date" = public_holiday_name.on_date
$$;
revoke execute on function "better_supabase"."public_holiday_name"(uuid, date, text, text) from public, anon, authenticated;

-- Whether a date is a public holiday at a place: { isHoliday, name }.
create or replace function "better_supabase"."public_holiday_on"(tenant uuid, on_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', public_holiday_on.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  v_name := "better_supabase"."public_holiday_name"(public_holiday_on.tenant, public_holiday_on.on_date, public_holiday_on.country, public_holiday_on.region);
  return jsonb_build_object('on', public_holiday_on.on_date, 'isHoliday', v_name is not null, 'name', v_name);
end;
$$;
revoke execute on function "better_supabase"."public_holiday_on"(uuid, date, text, text) from public, anon;
grant execute on function "better_supabase"."public_holiday_on"(uuid, date, text, text) to authenticated, service_role;

-- The holidays of a place between two dates, oldest first.
create or replace function "better_supabase"."list_public_holidays"(tenant uuid, from_date date, to_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_public_holidays.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('on', x."on_date", 'name', x."name") order by x."on_date"), '[]'::jsonb)
    from "better_supabase"."public_holidays" x
    where x."calendar_id" = "better_supabase"."holiday_calendar_for"(list_public_holidays.tenant, list_public_holidays.country, list_public_holidays.region)
      and x."on_date" between list_public_holidays.from_date and list_public_holidays.to_date
  );
end;
$$;
revoke execute on function "better_supabase"."list_public_holidays"(uuid, date, date, text, text) from public, anon;
grant execute on function "better_supabase"."list_public_holidays"(uuid, date, date, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."holiday_calendars" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."holiday_calendars" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."holiday_calendars" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."holiday_calendars" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."public_holidays" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."public_holidays" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."public_holidays" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."public_holidays" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What public-holidays declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_public_holidays"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"public-holidays","level":3,"operations":{"read":"public_holidays.read","manage":"public_holidays.manage"},"tables":[
  {"name":"better_supabase.holiday_calendars","table":"\"better_supabase\".\"holiday_calendars\"","tenant":"tenant_id"},
  {"name":"better_supabase.public_holidays","table":"\"better_supabase\".\"public_holidays\"","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_public_holidays"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_public_holidays"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.holiday_calendars deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"holiday_calendar","event_prefix":"holiday_calendar"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block-data public-holidays
-- @bsb-hash sha256:39d83cc8c62f777c923302332df57e91a123352c659ae810eec5db13a5a0b04b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('public-holidays', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block public-holidays@1 managed
-- @bsb-hash sha256:9c7206c415a13ef38faa21dc843ca3ae0ad1be8701cf80ecaf0d4bc81ef2bdeb
-- Public holiday calendars per country and region, seeded from built-in days for 2026 to 2030 and edited by hand, with a lookup that attendance, sick leave and time rules use to tell a holiday from a working day.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Public holidays: a calendar per country or region, seeded from built-in
-- days for 2026 to 2030 and edited by hand. Attendance, sick leave and time
-- rules read it; nothing here posts or blocks anything.

-- A holiday calendar of one country, or of one region of it, which holds the
-- national days and the region's own.
create table "app_private"."holiday_calendars" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "country" char(2) not null constraint bsb_holiday_calendars_country_check check ("country" ~ '^[A-Z]{2}$'),
  "region" text constraint bsb_holiday_calendars_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$'),
  "name" text not null constraint bsb_holiday_calendars_name_check check (length("name") >= 1 and length("name") <= 200),
  "created_at" timestamptz not null default now()
);
create unique index "holiday_calendars_place_key" on "app_private"."holiday_calendars" ("tenant_id", "country", coalesce("region", ''));
alter table "app_private"."holiday_calendars" enable row level security;
revoke all on "app_private"."holiday_calendars" from public, anon, authenticated;
grant select on "app_private"."holiday_calendars" to authenticated;
grant all on "app_private"."holiday_calendars" to service_role;
create policy bsb_holiday_calendars_read on "app_private"."holiday_calendars"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

create table "app_private"."public_holidays" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "calendar_id" uuid not null references "app_private"."holiday_calendars" ("id") on delete cascade,
  "on_date" date not null,
  "name" text not null constraint bsb_public_holidays_name_check check (length("name") >= 1 and length("name") <= 200),
  unique ("calendar_id", "on_date")
);
create index "public_holidays_on_idx" on "app_private"."public_holidays" ("tenant_id", "on_date");
alter table "app_private"."public_holidays" enable row level security;
revoke all on "app_private"."public_holidays" from public, anon, authenticated;
grant select on "app_private"."public_holidays" to authenticated;
grant all on "app_private"."public_holidays" to service_role;
create policy bsb_public_holidays_read on "app_private"."public_holidays"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

-- The calendar of a country or region, created when it is missing. region is
-- null for the country's national calendar.

create or replace function "app_private"."save_holiday_calendar"(tenant uuid, country text, region text default null, name text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."holiday_calendars"%rowtype;
  v_country text := upper(trim(save_holiday_calendar.country));
  v_region text := nullif(upper(trim(coalesce(save_holiday_calendar.region, ''))), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_holiday_calendar.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_country !~ '^[A-Z]{2}$' or (v_region is not null and v_region !~ '^[A-Z0-9]{1,6}$') then
    raise exception 'country is a two-letter code and region is up to six letters or digits' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  select * into v_row from "app_private"."holiday_calendars" x
    where x."tenant_id" = save_holiday_calendar.tenant and x."country" = v_country and x."region" is not distinct from v_region;
  if found then
    if nullif(trim(save_holiday_calendar.name), '') is not null then
      update "app_private"."holiday_calendars" x set "name" = trim(save_holiday_calendar.name) where x."id" = v_row."id" returning * into v_row;
    end if;
  else
    insert into "app_private"."holiday_calendars" ("tenant_id", "country", "region", "name")
    values (save_holiday_calendar.tenant, v_country, v_region,
      coalesce(nullif(trim(save_holiday_calendar.name), ''), 'Public holidays (' || v_country || coalesce(' ' || v_region, '') || ')'))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "app_private"."public_holidays" y where y."calendar_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."save_holiday_calendar"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."save_holiday_calendar"(uuid, text, text, text) to authenticated, service_role;

-- Fills the calendar of a country, or of one of its regions, with the built-in
-- days of 2026 to 2030: the national days, and for a region its own on top.
-- Days already on the calendar keep their names. Returns the calendar and how
-- many days were added. A country the module has no days for gets an empty
-- calendar to fill by hand.
create or replace function "app_private"."seed_public_holidays"(tenant uuid, country text, region text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_data jsonb := '{"NL":{"":[["2026-01-01","Nieuwjaarsdag"],["2026-04-03","Goede Vrijdag"],["2026-04-05","Eerste Paasdag"],["2026-04-06","Tweede Paasdag"],["2026-04-27","Koningsdag"],["2026-05-14","Hemelvaartsdag"],["2026-05-24","Eerste Pinksterdag"],["2026-05-25","Tweede Pinksterdag"],["2026-12-25","Eerste Kerstdag"],["2026-12-26","Tweede Kerstdag"],["2027-01-01","Nieuwjaarsdag"],["2027-03-26","Goede Vrijdag"],["2027-03-28","Eerste Paasdag"],["2027-03-29","Tweede Paasdag"],["2027-04-27","Koningsdag"],["2027-05-06","Hemelvaartsdag"],["2027-05-16","Eerste Pinksterdag"],["2027-05-17","Tweede Pinksterdag"],["2027-12-25","Eerste Kerstdag"],["2027-12-26","Tweede Kerstdag"],["2028-01-01","Nieuwjaarsdag"],["2028-04-14","Goede Vrijdag"],["2028-04-16","Eerste Paasdag"],["2028-04-17","Tweede Paasdag"],["2028-04-27","Koningsdag"],["2028-05-25","Hemelvaartsdag"],["2028-06-04","Eerste Pinksterdag"],["2028-06-05","Tweede Pinksterdag"],["2028-12-25","Eerste Kerstdag"],["2028-12-26","Tweede Kerstdag"],["2029-01-01","Nieuwjaarsdag"],["2029-03-30","Goede Vrijdag"],["2029-04-01","Eerste Paasdag"],["2029-04-02","Tweede Paasdag"],["2029-04-27","Koningsdag"],["2029-05-10","Hemelvaartsdag"],["2029-05-20","Eerste Pinksterdag"],["2029-05-21","Tweede Pinksterdag"],["2029-12-25","Eerste Kerstdag"],["2029-12-26","Tweede Kerstdag"],["2030-01-01","Nieuwjaarsdag"],["2030-04-19","Goede Vrijdag"],["2030-04-21","Eerste Paasdag"],["2030-04-22","Tweede Paasdag"],["2030-04-27","Koningsdag"],["2030-05-30","Hemelvaartsdag"],["2030-06-09","Eerste Pinksterdag"],["2030-06-10","Tweede Pinksterdag"],["2030-12-25","Eerste Kerstdag"],["2030-12-26","Tweede Kerstdag"]]},"DE":{"":[["2026-01-01","Neujahr"],["2026-04-03","Karfreitag"],["2026-04-06","Ostermontag"],["2026-05-01","Tag der Arbeit"],["2026-05-14","Christi Himmelfahrt"],["2026-05-25","Pfingstmontag"],["2026-10-03","Tag der Deutschen Einheit"],["2026-12-25","1. Weihnachtstag"],["2026-12-26","2. Weihnachtstag"],["2027-01-01","Neujahr"],["2027-03-26","Karfreitag"],["2027-03-29","Ostermontag"],["2027-05-01","Tag der Arbeit"],["2027-05-06","Christi Himmelfahrt"],["2027-05-17","Pfingstmontag"],["2027-10-03","Tag der Deutschen Einheit"],["2027-12-25","1. Weihnachtstag"],["2027-12-26","2. Weihnachtstag"],["2028-01-01","Neujahr"],["2028-04-14","Karfreitag"],["2028-04-17","Ostermontag"],["2028-05-01","Tag der Arbeit"],["2028-05-25","Christi Himmelfahrt"],["2028-06-05","Pfingstmontag"],["2028-10-03","Tag der Deutschen Einheit"],["2028-12-25","1. Weihnachtstag"],["2028-12-26","2. Weihnachtstag"],["2029-01-01","Neujahr"],["2029-03-30","Karfreitag"],["2029-04-02","Ostermontag"],["2029-05-01","Tag der Arbeit"],["2029-05-10","Christi Himmelfahrt"],["2029-05-21","Pfingstmontag"],["2029-10-03","Tag der Deutschen Einheit"],["2029-12-25","1. Weihnachtstag"],["2029-12-26","2. Weihnachtstag"],["2030-01-01","Neujahr"],["2030-04-19","Karfreitag"],["2030-04-22","Ostermontag"],["2030-05-01","Tag der Arbeit"],["2030-05-30","Christi Himmelfahrt"],["2030-06-10","Pfingstmontag"],["2030-10-03","Tag der Deutschen Einheit"],["2030-12-25","1. Weihnachtstag"],["2030-12-26","2. Weihnachtstag"]],"BW":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BY":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BE":[["2026-03-08","Internationaler Frauentag"],["2027-03-08","Internationaler Frauentag"],["2028-03-08","Internationaler Frauentag"],["2029-03-08","Internationaler Frauentag"],["2030-03-08","Internationaler Frauentag"]],"NW":[["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]]},"FR":{"":[["2026-01-01","Jour de l''An"],["2026-04-06","Lundi de Pâques"],["2026-05-01","Fête du Travail"],["2026-05-08","Victoire 1945"],["2026-05-14","Ascension"],["2026-05-25","Lundi de Pentecôte"],["2026-07-14","Fête nationale"],["2026-08-15","Assomption"],["2026-11-01","Toussaint"],["2026-11-11","Armistice 1918"],["2026-12-25","Noël"],["2027-01-01","Jour de l''An"],["2027-03-29","Lundi de Pâques"],["2027-05-01","Fête du Travail"],["2027-05-08","Victoire 1945"],["2027-05-06","Ascension"],["2027-05-17","Lundi de Pentecôte"],["2027-07-14","Fête nationale"],["2027-08-15","Assomption"],["2027-11-01","Toussaint"],["2027-11-11","Armistice 1918"],["2027-12-25","Noël"],["2028-01-01","Jour de l''An"],["2028-04-17","Lundi de Pâques"],["2028-05-01","Fête du Travail"],["2028-05-08","Victoire 1945"],["2028-05-25","Ascension"],["2028-06-05","Lundi de Pentecôte"],["2028-07-14","Fête nationale"],["2028-08-15","Assomption"],["2028-11-01","Toussaint"],["2028-11-11","Armistice 1918"],["2028-12-25","Noël"],["2029-01-01","Jour de l''An"],["2029-04-02","Lundi de Pâques"],["2029-05-01","Fête du Travail"],["2029-05-08","Victoire 1945"],["2029-05-10","Ascension"],["2029-05-21","Lundi de Pentecôte"],["2029-07-14","Fête nationale"],["2029-08-15","Assomption"],["2029-11-01","Toussaint"],["2029-11-11","Armistice 1918"],["2029-12-25","Noël"],["2030-01-01","Jour de l''An"],["2030-04-22","Lundi de Pâques"],["2030-05-01","Fête du Travail"],["2030-05-08","Victoire 1945"],["2030-05-30","Ascension"],["2030-06-10","Lundi de Pentecôte"],["2030-07-14","Fête nationale"],["2030-08-15","Assomption"],["2030-11-01","Toussaint"],["2030-11-11","Armistice 1918"],["2030-12-25","Noël"]],"AM":[["2026-04-03","Vendredi saint"],["2026-12-26","Saint-Étienne"],["2027-03-26","Vendredi saint"],["2027-12-26","Saint-Étienne"],["2028-04-14","Vendredi saint"],["2028-12-26","Saint-Étienne"],["2029-03-30","Vendredi saint"],["2029-12-26","Saint-Étienne"],["2030-04-19","Vendredi saint"],["2030-12-26","Saint-Étienne"]]},"GB":{"":[["2026-01-01","New Year''s Day"],["2026-04-03","Good Friday"],["2026-04-06","Easter Monday"],["2026-05-04","Early May bank holiday"],["2026-05-25","Spring bank holiday"],["2026-08-31","Summer bank holiday"],["2026-12-25","Christmas Day"],["2026-12-28","Boxing Day"],["2027-01-01","New Year''s Day"],["2027-03-26","Good Friday"],["2027-03-29","Easter Monday"],["2027-05-03","Early May bank holiday"],["2027-05-31","Spring bank holiday"],["2027-08-30","Summer bank holiday"],["2027-12-27","Christmas Day"],["2027-12-28","Boxing Day"],["2028-01-03","New Year''s Day"],["2028-04-14","Good Friday"],["2028-04-17","Easter Monday"],["2028-05-01","Early May bank holiday"],["2028-05-29","Spring bank holiday"],["2028-08-28","Summer bank holiday"],["2028-12-25","Christmas Day"],["2028-12-26","Boxing Day"],["2029-01-01","New Year''s Day"],["2029-03-30","Good Friday"],["2029-04-02","Easter Monday"],["2029-05-07","Early May bank holiday"],["2029-05-28","Spring bank holiday"],["2029-08-27","Summer bank holiday"],["2029-12-25","Christmas Day"],["2029-12-26","Boxing Day"],["2030-01-01","New Year''s Day"],["2030-04-19","Good Friday"],["2030-04-22","Easter Monday"],["2030-05-06","Early May bank holiday"],["2030-05-27","Spring bank holiday"],["2030-08-26","Summer bank holiday"],["2030-12-25","Christmas Day"],["2030-12-26","Boxing Day"]],"SCT":[["2026-01-02","2nd January"],["2026-11-30","St Andrew''s Day"],["2027-01-02","2nd January"],["2027-11-30","St Andrew''s Day"],["2028-01-02","2nd January"],["2028-11-30","St Andrew''s Day"],["2029-01-02","2nd January"],["2029-11-30","St Andrew''s Day"],["2030-01-02","2nd January"],["2030-11-30","St Andrew''s Day"]],"NIR":[["2026-03-17","St Patrick''s Day"],["2026-07-12","Battle of the Boyne"],["2027-03-17","St Patrick''s Day"],["2027-07-12","Battle of the Boyne"],["2028-03-17","St Patrick''s Day"],["2028-07-12","Battle of the Boyne"],["2029-03-17","St Patrick''s Day"],["2029-07-12","Battle of the Boyne"],["2030-03-17","St Patrick''s Day"],["2030-07-12","Battle of the Boyne"]]},"US":{"":[["2026-01-01","New Year''s Day"],["2026-01-19","Martin Luther King Jr. Day"],["2026-02-16","Presidents'' Day"],["2026-05-25","Memorial Day"],["2026-06-19","Juneteenth"],["2026-07-04","Independence Day"],["2026-09-07","Labor Day"],["2026-10-12","Columbus Day"],["2026-11-11","Veterans Day"],["2026-11-26","Thanksgiving Day"],["2026-12-25","Christmas Day"],["2027-01-01","New Year''s Day"],["2027-01-18","Martin Luther King Jr. Day"],["2027-02-15","Presidents'' Day"],["2027-05-31","Memorial Day"],["2027-06-19","Juneteenth"],["2027-07-04","Independence Day"],["2027-09-06","Labor Day"],["2027-10-11","Columbus Day"],["2027-11-11","Veterans Day"],["2027-11-25","Thanksgiving Day"],["2027-12-25","Christmas Day"],["2028-01-01","New Year''s Day"],["2028-01-17","Martin Luther King Jr. Day"],["2028-02-21","Presidents'' Day"],["2028-05-29","Memorial Day"],["2028-06-19","Juneteenth"],["2028-07-04","Independence Day"],["2028-09-04","Labor Day"],["2028-10-09","Columbus Day"],["2028-11-11","Veterans Day"],["2028-11-23","Thanksgiving Day"],["2028-12-25","Christmas Day"],["2029-01-01","New Year''s Day"],["2029-01-15","Martin Luther King Jr. Day"],["2029-02-19","Presidents'' Day"],["2029-05-28","Memorial Day"],["2029-06-19","Juneteenth"],["2029-07-04","Independence Day"],["2029-09-03","Labor Day"],["2029-10-08","Columbus Day"],["2029-11-11","Veterans Day"],["2029-11-22","Thanksgiving Day"],["2029-12-25","Christmas Day"],["2030-01-01","New Year''s Day"],["2030-01-21","Martin Luther King Jr. Day"],["2030-02-18","Presidents'' Day"],["2030-05-27","Memorial Day"],["2030-06-19","Juneteenth"],["2030-07-04","Independence Day"],["2030-09-02","Labor Day"],["2030-10-14","Columbus Day"],["2030-11-11","Veterans Day"],["2030-11-28","Thanksgiving Day"],["2030-12-25","Christmas Day"]]}}'::jsonb;
  v_country text := upper(trim(seed_public_holidays.country));
  v_region text := nullif(upper(trim(coalesce(seed_public_holidays.region, ''))), '');
  v_calendar jsonb;
  v_row "app_private"."holiday_calendars"%rowtype;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', seed_public_holidays.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_region is not null and not (v_data -> v_country ? v_region) then
    raise exception 'no built-in days for that region; add them by hand' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  v_calendar := "app_private"."save_holiday_calendar"(seed_public_holidays.tenant, v_country, v_region, null);
  select * into v_row from "app_private"."holiday_calendars" x where x."id" = (v_calendar ->> 'id')::uuid;
  insert into "app_private"."public_holidays" ("tenant_id", "calendar_id", "on_date", "name")
  select v_row."tenant_id", v_row."id", (d ->> 0)::date, d ->> 1
  from jsonb_array_elements(coalesce(v_data -> v_country -> '', '[]'::jsonb) || case when v_region is null then '[]'::jsonb else coalesce(v_data -> v_country -> v_region, '[]'::jsonb) end) d
  on conflict ("calendar_id", "on_date") do nothing;
  get diagnostics v_added = row_count;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "app_private"."public_holidays" y where y."calendar_id" = v_row."id")) || jsonb_build_object('added', v_added);
end;
$$;
revoke execute on function "app_private"."seed_public_holidays"(uuid, text, text) from public, anon;
grant execute on function "app_private"."seed_public_holidays"(uuid, text, text) to authenticated, service_role;

-- Adds a day to a calendar, or renames the day it already has on that date.
create or replace function "app_private"."upsert_public_holiday"(calendar_id uuid, on_date date, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."holiday_calendars"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."holiday_calendars" x where x."id" = upsert_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  if upsert_public_holiday.on_date is null or nullif(trim(upsert_public_holiday.name), '') is null then
    raise exception 'a holiday has a date and a name' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  insert into "app_private"."public_holidays" ("tenant_id", "calendar_id", "on_date", "name")
  values (v_row."tenant_id", v_row."id", upsert_public_holiday.on_date, trim(upsert_public_holiday.name))
  on conflict ("calendar_id", "on_date") do update set "name" = excluded."name";
  return jsonb_build_object('calendarId', v_row."id", 'on', upsert_public_holiday.on_date, 'name', trim(upsert_public_holiday.name));
end;
$$;
revoke execute on function "app_private"."upsert_public_holiday"(uuid, date, text) from public, anon;
grant execute on function "app_private"."upsert_public_holiday"(uuid, date, text) to authenticated, service_role;

-- Removes the day a calendar has on a date. Returns whether it had one.
create or replace function "app_private"."delete_public_holiday"(calendar_id uuid, on_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."holiday_calendars"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."holiday_calendars" x where x."id" = delete_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  delete from "app_private"."public_holidays" x where x."calendar_id" = v_row."id" and x."on_date" = delete_public_holiday.on_date;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "app_private"."delete_public_holiday"(uuid, date) from public, anon;
grant execute on function "app_private"."delete_public_holiday"(uuid, date) to authenticated, service_role;

-- The organization's holiday calendars with how many days each holds.
create or replace function "app_private"."list_holiday_calendars"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_holiday_calendars.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'country', x."country",
      'region', x."region", 'name', x."name", 'createdAt', x."created_at",
      'holidays', (select count(*) from "app_private"."public_holidays" y where y."calendar_id" = x."id")) order by x."country", x."region" nulls first), '[]'::jsonb)
    from "app_private"."holiday_calendars" x where x."tenant_id" = list_holiday_calendars.tenant
  );
end;
$$;
revoke execute on function "app_private"."list_holiday_calendars"(uuid) from public, anon;
grant execute on function "app_private"."list_holiday_calendars"(uuid) to authenticated, service_role;

-- The calendar a place uses: its region's when it has one, else the country's.
create or replace function "app_private"."holiday_calendar_for"(tenant uuid, country text, region text default null)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."id" from "app_private"."holiday_calendars" x
  where x."tenant_id" = holiday_calendar_for.tenant and x."country" = upper(holiday_calendar_for.country)
    and (x."region" is null or x."region" = upper(holiday_calendar_for.region))
  order by (x."region" is not null) desc
  limit 1
$$;
revoke execute on function "app_private"."holiday_calendar_for"(uuid, text, text) from public, anon, authenticated;

-- The name of the public holiday on a date at a place, or null. The other
-- blocks that skip holidays call this; it checks no permission.
create or replace function "app_private"."public_holiday_name"(tenant uuid, on_date date, country text, region text default null)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select x."name" from "app_private"."public_holidays" x
  where x."calendar_id" = "app_private"."holiday_calendar_for"(public_holiday_name.tenant, public_holiday_name.country, public_holiday_name.region)
    and x."on_date" = public_holiday_name.on_date
$$;
revoke execute on function "app_private"."public_holiday_name"(uuid, date, text, text) from public, anon, authenticated;

-- Whether a date is a public holiday at a place: { isHoliday, name }.
create or replace function "app_private"."public_holiday_on"(tenant uuid, on_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', public_holiday_on.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  v_name := "app_private"."public_holiday_name"(public_holiday_on.tenant, public_holiday_on.on_date, public_holiday_on.country, public_holiday_on.region);
  return jsonb_build_object('on', public_holiday_on.on_date, 'isHoliday', v_name is not null, 'name', v_name);
end;
$$;
revoke execute on function "app_private"."public_holiday_on"(uuid, date, text, text) from public, anon;
grant execute on function "app_private"."public_holiday_on"(uuid, date, text, text) to authenticated, service_role;

-- The holidays of a place between two dates, oldest first.
create or replace function "app_private"."list_public_holidays"(tenant uuid, from_date date, to_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_public_holidays.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('on', x."on_date", 'name', x."name") order by x."on_date"), '[]'::jsonb)
    from "app_private"."public_holidays" x
    where x."calendar_id" = "app_private"."holiday_calendar_for"(list_public_holidays.tenant, list_public_holidays.country, list_public_holidays.region)
      and x."on_date" between list_public_holidays.from_date and list_public_holidays.to_date
  );
end;
$$;
revoke execute on function "app_private"."list_public_holidays"(uuid, date, date, text, text) from public, anon;
grant execute on function "app_private"."list_public_holidays"(uuid, date, date, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."holiday_calendars" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."holiday_calendars" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."holiday_calendars" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."holiday_calendars" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."public_holidays" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."public_holidays" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."public_holidays" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."public_holidays" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What public-holidays declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_public_holidays"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"public-holidays","level":3,"operations":{"read":"public_holidays.read","manage":"public_holidays.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_public_holidays"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_public_holidays"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block-data public-holidays
-- @bsb-hash sha256:39d83cc8c62f777c923302332df57e91a123352c659ae810eec5db13a5a0b04b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('public-holidays', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block public-holidays@1 managed
-- @bsb-hash sha256:89767028cf54d003822358e6c2c9b34859d259456cb5beb69e0a1b40f6a002a8
-- Public holiday calendars per country and region, seeded from built-in days for 2026 to 2030 and edited by hand, with a lookup that attendance, sick leave and time rules use to tell a holiday from a working day.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Public holidays: a calendar per country or region, seeded from built-in
-- days for 2026 to 2030 and edited by hand. Attendance, sick leave and time
-- rules read it; nothing here posts or blocks anything.

-- A holiday calendar of one country, or of one region of it, which holds the
-- national days and the region's own.
create table "better_supabase"."holiday_calendars" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "country" char(2) not null constraint bsb_holiday_calendars_country_check check ("country" ~ '^[A-Z]{2}$'),
  "region" text constraint bsb_holiday_calendars_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$'),
  "name" text not null constraint bsb_holiday_calendars_name_check check (length("name") >= 1 and length("name") <= 200),
  "created_at" timestamptz not null default now()
);
create unique index "holiday_calendars_place_key" on "better_supabase"."holiday_calendars" ("tenant_id", "country", coalesce("region", ''));
alter table "better_supabase"."holiday_calendars" enable row level security;
revoke all on "better_supabase"."holiday_calendars" from public, anon, authenticated;
grant select on "better_supabase"."holiday_calendars" to authenticated;
grant all on "better_supabase"."holiday_calendars" to service_role;
create policy bsb_holiday_calendars_read on "better_supabase"."holiday_calendars"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

create table "better_supabase"."public_holidays" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "calendar_id" uuid not null references "better_supabase"."holiday_calendars" ("id") on delete cascade,
  "on_date" date not null,
  "name" text not null constraint bsb_public_holidays_name_check check (length("name") >= 1 and length("name") <= 200),
  unique ("calendar_id", "on_date")
);
create index "public_holidays_on_idx" on "better_supabase"."public_holidays" ("tenant_id", "on_date");
alter table "better_supabase"."public_holidays" enable row level security;
revoke all on "better_supabase"."public_holidays" from public, anon, authenticated;
grant select on "better_supabase"."public_holidays" to authenticated;
grant all on "better_supabase"."public_holidays" to service_role;
create policy bsb_public_holidays_read on "better_supabase"."public_holidays"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

-- The calendar of a country or region, created when it is missing. region is
-- null for the country's national calendar.

create or replace function "better_supabase"."save_holiday_calendar"(tenant uuid, country text, region text default null, name text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_country text := upper(trim(save_holiday_calendar.country));
  v_region text := nullif(upper(trim(coalesce(save_holiday_calendar.region, ''))), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_holiday_calendar.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_country !~ '^[A-Z]{2}$' or (v_region is not null and v_region !~ '^[A-Z0-9]{1,6}$') then
    raise exception 'country is a two-letter code and region is up to six letters or digits' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x
    where x."tenant_id" = save_holiday_calendar.tenant and x."country" = v_country and x."region" is not distinct from v_region;
  if found then
    if nullif(trim(save_holiday_calendar.name), '') is not null then
      update "better_supabase"."holiday_calendars" x set "name" = trim(save_holiday_calendar.name) where x."id" = v_row."id" returning * into v_row;
    end if;
  else
    insert into "better_supabase"."holiday_calendars" ("tenant_id", "country", "region", "name")
    values (save_holiday_calendar.tenant, v_country, v_region,
      coalesce(nullif(trim(save_holiday_calendar.name), ''), 'Public holidays (' || v_country || coalesce(' ' || v_region, '') || ')'))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_holiday_calendar"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."save_holiday_calendar"(uuid, text, text, text) to authenticated, service_role;

-- Fills the calendar of a country, or of one of its regions, with the built-in
-- days of 2026 to 2030: the national days, and for a region its own on top.
-- Days already on the calendar keep their names. Returns the calendar and how
-- many days were added. A country the module has no days for gets an empty
-- calendar to fill by hand.
create or replace function "better_supabase"."seed_public_holidays"(tenant uuid, country text, region text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_data jsonb := '{"NL":{"":[["2026-01-01","Nieuwjaarsdag"],["2026-04-03","Goede Vrijdag"],["2026-04-05","Eerste Paasdag"],["2026-04-06","Tweede Paasdag"],["2026-04-27","Koningsdag"],["2026-05-14","Hemelvaartsdag"],["2026-05-24","Eerste Pinksterdag"],["2026-05-25","Tweede Pinksterdag"],["2026-12-25","Eerste Kerstdag"],["2026-12-26","Tweede Kerstdag"],["2027-01-01","Nieuwjaarsdag"],["2027-03-26","Goede Vrijdag"],["2027-03-28","Eerste Paasdag"],["2027-03-29","Tweede Paasdag"],["2027-04-27","Koningsdag"],["2027-05-06","Hemelvaartsdag"],["2027-05-16","Eerste Pinksterdag"],["2027-05-17","Tweede Pinksterdag"],["2027-12-25","Eerste Kerstdag"],["2027-12-26","Tweede Kerstdag"],["2028-01-01","Nieuwjaarsdag"],["2028-04-14","Goede Vrijdag"],["2028-04-16","Eerste Paasdag"],["2028-04-17","Tweede Paasdag"],["2028-04-27","Koningsdag"],["2028-05-25","Hemelvaartsdag"],["2028-06-04","Eerste Pinksterdag"],["2028-06-05","Tweede Pinksterdag"],["2028-12-25","Eerste Kerstdag"],["2028-12-26","Tweede Kerstdag"],["2029-01-01","Nieuwjaarsdag"],["2029-03-30","Goede Vrijdag"],["2029-04-01","Eerste Paasdag"],["2029-04-02","Tweede Paasdag"],["2029-04-27","Koningsdag"],["2029-05-10","Hemelvaartsdag"],["2029-05-20","Eerste Pinksterdag"],["2029-05-21","Tweede Pinksterdag"],["2029-12-25","Eerste Kerstdag"],["2029-12-26","Tweede Kerstdag"],["2030-01-01","Nieuwjaarsdag"],["2030-04-19","Goede Vrijdag"],["2030-04-21","Eerste Paasdag"],["2030-04-22","Tweede Paasdag"],["2030-04-27","Koningsdag"],["2030-05-30","Hemelvaartsdag"],["2030-06-09","Eerste Pinksterdag"],["2030-06-10","Tweede Pinksterdag"],["2030-12-25","Eerste Kerstdag"],["2030-12-26","Tweede Kerstdag"]]},"DE":{"":[["2026-01-01","Neujahr"],["2026-04-03","Karfreitag"],["2026-04-06","Ostermontag"],["2026-05-01","Tag der Arbeit"],["2026-05-14","Christi Himmelfahrt"],["2026-05-25","Pfingstmontag"],["2026-10-03","Tag der Deutschen Einheit"],["2026-12-25","1. Weihnachtstag"],["2026-12-26","2. Weihnachtstag"],["2027-01-01","Neujahr"],["2027-03-26","Karfreitag"],["2027-03-29","Ostermontag"],["2027-05-01","Tag der Arbeit"],["2027-05-06","Christi Himmelfahrt"],["2027-05-17","Pfingstmontag"],["2027-10-03","Tag der Deutschen Einheit"],["2027-12-25","1. Weihnachtstag"],["2027-12-26","2. Weihnachtstag"],["2028-01-01","Neujahr"],["2028-04-14","Karfreitag"],["2028-04-17","Ostermontag"],["2028-05-01","Tag der Arbeit"],["2028-05-25","Christi Himmelfahrt"],["2028-06-05","Pfingstmontag"],["2028-10-03","Tag der Deutschen Einheit"],["2028-12-25","1. Weihnachtstag"],["2028-12-26","2. Weihnachtstag"],["2029-01-01","Neujahr"],["2029-03-30","Karfreitag"],["2029-04-02","Ostermontag"],["2029-05-01","Tag der Arbeit"],["2029-05-10","Christi Himmelfahrt"],["2029-05-21","Pfingstmontag"],["2029-10-03","Tag der Deutschen Einheit"],["2029-12-25","1. Weihnachtstag"],["2029-12-26","2. Weihnachtstag"],["2030-01-01","Neujahr"],["2030-04-19","Karfreitag"],["2030-04-22","Ostermontag"],["2030-05-01","Tag der Arbeit"],["2030-05-30","Christi Himmelfahrt"],["2030-06-10","Pfingstmontag"],["2030-10-03","Tag der Deutschen Einheit"],["2030-12-25","1. Weihnachtstag"],["2030-12-26","2. Weihnachtstag"]],"BW":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BY":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BE":[["2026-03-08","Internationaler Frauentag"],["2027-03-08","Internationaler Frauentag"],["2028-03-08","Internationaler Frauentag"],["2029-03-08","Internationaler Frauentag"],["2030-03-08","Internationaler Frauentag"]],"NW":[["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]]},"FR":{"":[["2026-01-01","Jour de l''An"],["2026-04-06","Lundi de Pâques"],["2026-05-01","Fête du Travail"],["2026-05-08","Victoire 1945"],["2026-05-14","Ascension"],["2026-05-25","Lundi de Pentecôte"],["2026-07-14","Fête nationale"],["2026-08-15","Assomption"],["2026-11-01","Toussaint"],["2026-11-11","Armistice 1918"],["2026-12-25","Noël"],["2027-01-01","Jour de l''An"],["2027-03-29","Lundi de Pâques"],["2027-05-01","Fête du Travail"],["2027-05-08","Victoire 1945"],["2027-05-06","Ascension"],["2027-05-17","Lundi de Pentecôte"],["2027-07-14","Fête nationale"],["2027-08-15","Assomption"],["2027-11-01","Toussaint"],["2027-11-11","Armistice 1918"],["2027-12-25","Noël"],["2028-01-01","Jour de l''An"],["2028-04-17","Lundi de Pâques"],["2028-05-01","Fête du Travail"],["2028-05-08","Victoire 1945"],["2028-05-25","Ascension"],["2028-06-05","Lundi de Pentecôte"],["2028-07-14","Fête nationale"],["2028-08-15","Assomption"],["2028-11-01","Toussaint"],["2028-11-11","Armistice 1918"],["2028-12-25","Noël"],["2029-01-01","Jour de l''An"],["2029-04-02","Lundi de Pâques"],["2029-05-01","Fête du Travail"],["2029-05-08","Victoire 1945"],["2029-05-10","Ascension"],["2029-05-21","Lundi de Pentecôte"],["2029-07-14","Fête nationale"],["2029-08-15","Assomption"],["2029-11-01","Toussaint"],["2029-11-11","Armistice 1918"],["2029-12-25","Noël"],["2030-01-01","Jour de l''An"],["2030-04-22","Lundi de Pâques"],["2030-05-01","Fête du Travail"],["2030-05-08","Victoire 1945"],["2030-05-30","Ascension"],["2030-06-10","Lundi de Pentecôte"],["2030-07-14","Fête nationale"],["2030-08-15","Assomption"],["2030-11-01","Toussaint"],["2030-11-11","Armistice 1918"],["2030-12-25","Noël"]],"AM":[["2026-04-03","Vendredi saint"],["2026-12-26","Saint-Étienne"],["2027-03-26","Vendredi saint"],["2027-12-26","Saint-Étienne"],["2028-04-14","Vendredi saint"],["2028-12-26","Saint-Étienne"],["2029-03-30","Vendredi saint"],["2029-12-26","Saint-Étienne"],["2030-04-19","Vendredi saint"],["2030-12-26","Saint-Étienne"]]},"GB":{"":[["2026-01-01","New Year''s Day"],["2026-04-03","Good Friday"],["2026-04-06","Easter Monday"],["2026-05-04","Early May bank holiday"],["2026-05-25","Spring bank holiday"],["2026-08-31","Summer bank holiday"],["2026-12-25","Christmas Day"],["2026-12-28","Boxing Day"],["2027-01-01","New Year''s Day"],["2027-03-26","Good Friday"],["2027-03-29","Easter Monday"],["2027-05-03","Early May bank holiday"],["2027-05-31","Spring bank holiday"],["2027-08-30","Summer bank holiday"],["2027-12-27","Christmas Day"],["2027-12-28","Boxing Day"],["2028-01-03","New Year''s Day"],["2028-04-14","Good Friday"],["2028-04-17","Easter Monday"],["2028-05-01","Early May bank holiday"],["2028-05-29","Spring bank holiday"],["2028-08-28","Summer bank holiday"],["2028-12-25","Christmas Day"],["2028-12-26","Boxing Day"],["2029-01-01","New Year''s Day"],["2029-03-30","Good Friday"],["2029-04-02","Easter Monday"],["2029-05-07","Early May bank holiday"],["2029-05-28","Spring bank holiday"],["2029-08-27","Summer bank holiday"],["2029-12-25","Christmas Day"],["2029-12-26","Boxing Day"],["2030-01-01","New Year''s Day"],["2030-04-19","Good Friday"],["2030-04-22","Easter Monday"],["2030-05-06","Early May bank holiday"],["2030-05-27","Spring bank holiday"],["2030-08-26","Summer bank holiday"],["2030-12-25","Christmas Day"],["2030-12-26","Boxing Day"]],"SCT":[["2026-01-02","2nd January"],["2026-11-30","St Andrew''s Day"],["2027-01-02","2nd January"],["2027-11-30","St Andrew''s Day"],["2028-01-02","2nd January"],["2028-11-30","St Andrew''s Day"],["2029-01-02","2nd January"],["2029-11-30","St Andrew''s Day"],["2030-01-02","2nd January"],["2030-11-30","St Andrew''s Day"]],"NIR":[["2026-03-17","St Patrick''s Day"],["2026-07-12","Battle of the Boyne"],["2027-03-17","St Patrick''s Day"],["2027-07-12","Battle of the Boyne"],["2028-03-17","St Patrick''s Day"],["2028-07-12","Battle of the Boyne"],["2029-03-17","St Patrick''s Day"],["2029-07-12","Battle of the Boyne"],["2030-03-17","St Patrick''s Day"],["2030-07-12","Battle of the Boyne"]]},"US":{"":[["2026-01-01","New Year''s Day"],["2026-01-19","Martin Luther King Jr. Day"],["2026-02-16","Presidents'' Day"],["2026-05-25","Memorial Day"],["2026-06-19","Juneteenth"],["2026-07-04","Independence Day"],["2026-09-07","Labor Day"],["2026-10-12","Columbus Day"],["2026-11-11","Veterans Day"],["2026-11-26","Thanksgiving Day"],["2026-12-25","Christmas Day"],["2027-01-01","New Year''s Day"],["2027-01-18","Martin Luther King Jr. Day"],["2027-02-15","Presidents'' Day"],["2027-05-31","Memorial Day"],["2027-06-19","Juneteenth"],["2027-07-04","Independence Day"],["2027-09-06","Labor Day"],["2027-10-11","Columbus Day"],["2027-11-11","Veterans Day"],["2027-11-25","Thanksgiving Day"],["2027-12-25","Christmas Day"],["2028-01-01","New Year''s Day"],["2028-01-17","Martin Luther King Jr. Day"],["2028-02-21","Presidents'' Day"],["2028-05-29","Memorial Day"],["2028-06-19","Juneteenth"],["2028-07-04","Independence Day"],["2028-09-04","Labor Day"],["2028-10-09","Columbus Day"],["2028-11-11","Veterans Day"],["2028-11-23","Thanksgiving Day"],["2028-12-25","Christmas Day"],["2029-01-01","New Year''s Day"],["2029-01-15","Martin Luther King Jr. Day"],["2029-02-19","Presidents'' Day"],["2029-05-28","Memorial Day"],["2029-06-19","Juneteenth"],["2029-07-04","Independence Day"],["2029-09-03","Labor Day"],["2029-10-08","Columbus Day"],["2029-11-11","Veterans Day"],["2029-11-22","Thanksgiving Day"],["2029-12-25","Christmas Day"],["2030-01-01","New Year''s Day"],["2030-01-21","Martin Luther King Jr. Day"],["2030-02-18","Presidents'' Day"],["2030-05-27","Memorial Day"],["2030-06-19","Juneteenth"],["2030-07-04","Independence Day"],["2030-09-02","Labor Day"],["2030-10-14","Columbus Day"],["2030-11-11","Veterans Day"],["2030-11-28","Thanksgiving Day"],["2030-12-25","Christmas Day"]]}}'::jsonb;
  v_country text := upper(trim(seed_public_holidays.country));
  v_region text := nullif(upper(trim(coalesce(seed_public_holidays.region, ''))), '');
  v_calendar jsonb;
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', seed_public_holidays.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_region is not null and not (v_data -> v_country ? v_region) then
    raise exception 'no built-in days for that region; add them by hand' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  v_calendar := "better_supabase"."save_holiday_calendar"(seed_public_holidays.tenant, v_country, v_region, null);
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = (v_calendar ->> 'id')::uuid;
  insert into "better_supabase"."public_holidays" ("tenant_id", "calendar_id", "on_date", "name")
  select v_row."tenant_id", v_row."id", (d ->> 0)::date, d ->> 1
  from jsonb_array_elements(coalesce(v_data -> v_country -> '', '[]'::jsonb) || case when v_region is null then '[]'::jsonb else coalesce(v_data -> v_country -> v_region, '[]'::jsonb) end) d
  on conflict ("calendar_id", "on_date") do nothing;
  get diagnostics v_added = row_count;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = v_row."id")) || jsonb_build_object('added', v_added);
end;
$$;
revoke execute on function "better_supabase"."seed_public_holidays"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."seed_public_holidays"(uuid, text, text) to authenticated, service_role;

-- Adds a day to a calendar, or renames the day it already has on that date.
create or replace function "better_supabase"."upsert_public_holiday"(calendar_id uuid, on_date date, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = upsert_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  if upsert_public_holiday.on_date is null or nullif(trim(upsert_public_holiday.name), '') is null then
    raise exception 'a holiday has a date and a name' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  insert into "better_supabase"."public_holidays" ("tenant_id", "calendar_id", "on_date", "name")
  values (v_row."tenant_id", v_row."id", upsert_public_holiday.on_date, trim(upsert_public_holiday.name))
  on conflict ("calendar_id", "on_date") do update set "name" = excluded."name";
  return jsonb_build_object('calendarId', v_row."id", 'on', upsert_public_holiday.on_date, 'name', trim(upsert_public_holiday.name));
end;
$$;
revoke execute on function "better_supabase"."upsert_public_holiday"(uuid, date, text) from public, anon;
grant execute on function "better_supabase"."upsert_public_holiday"(uuid, date, text) to authenticated, service_role;

-- Removes the day a calendar has on a date. Returns whether it had one.
create or replace function "better_supabase"."delete_public_holiday"(calendar_id uuid, on_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = delete_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  delete from "better_supabase"."public_holidays" x where x."calendar_id" = v_row."id" and x."on_date" = delete_public_holiday.on_date;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."delete_public_holiday"(uuid, date) from public, anon;
grant execute on function "better_supabase"."delete_public_holiday"(uuid, date) to authenticated, service_role;

-- The organization's holiday calendars with how many days each holds.
create or replace function "better_supabase"."list_holiday_calendars"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_holiday_calendars.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'country', x."country",
      'region', x."region", 'name', x."name", 'createdAt', x."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = x."id")) order by x."country", x."region" nulls first), '[]'::jsonb)
    from "better_supabase"."holiday_calendars" x where x."tenant_id" = list_holiday_calendars.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_holiday_calendars"(uuid) from public, anon;
grant execute on function "better_supabase"."list_holiday_calendars"(uuid) to authenticated, service_role;

-- The calendar a place uses: its region's when it has one, else the country's.
create or replace function "better_supabase"."holiday_calendar_for"(tenant uuid, country text, region text default null)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."id" from "better_supabase"."holiday_calendars" x
  where x."tenant_id" = holiday_calendar_for.tenant and x."country" = upper(holiday_calendar_for.country)
    and (x."region" is null or x."region" = upper(holiday_calendar_for.region))
  order by (x."region" is not null) desc
  limit 1
$$;
revoke execute on function "better_supabase"."holiday_calendar_for"(uuid, text, text) from public, anon, authenticated;

-- The name of the public holiday on a date at a place, or null. The other
-- blocks that skip holidays call this; it checks no permission.
create or replace function "better_supabase"."public_holiday_name"(tenant uuid, on_date date, country text, region text default null)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select x."name" from "better_supabase"."public_holidays" x
  where x."calendar_id" = "better_supabase"."holiday_calendar_for"(public_holiday_name.tenant, public_holiday_name.country, public_holiday_name.region)
    and x."on_date" = public_holiday_name.on_date
$$;
revoke execute on function "better_supabase"."public_holiday_name"(uuid, date, text, text) from public, anon, authenticated;

-- Whether a date is a public holiday at a place: { isHoliday, name }.
create or replace function "better_supabase"."public_holiday_on"(tenant uuid, on_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', public_holiday_on.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  v_name := "better_supabase"."public_holiday_name"(public_holiday_on.tenant, public_holiday_on.on_date, public_holiday_on.country, public_holiday_on.region);
  return jsonb_build_object('on', public_holiday_on.on_date, 'isHoliday', v_name is not null, 'name', v_name);
end;
$$;
revoke execute on function "better_supabase"."public_holiday_on"(uuid, date, text, text) from public, anon;
grant execute on function "better_supabase"."public_holiday_on"(uuid, date, text, text) to authenticated, service_role;

-- The holidays of a place between two dates, oldest first.
create or replace function "better_supabase"."list_public_holidays"(tenant uuid, from_date date, to_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_public_holidays.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('on', x."on_date", 'name', x."name") order by x."on_date"), '[]'::jsonb)
    from "better_supabase"."public_holidays" x
    where x."calendar_id" = "better_supabase"."holiday_calendar_for"(list_public_holidays.tenant, list_public_holidays.country, list_public_holidays.region)
      and x."on_date" between list_public_holidays.from_date and list_public_holidays.to_date
  );
end;
$$;
revoke execute on function "better_supabase"."list_public_holidays"(uuid, date, date, text, text) from public, anon;
grant execute on function "better_supabase"."list_public_holidays"(uuid, date, date, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."holiday_calendars" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."holiday_calendars" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."holiday_calendars" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."holiday_calendars" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."public_holidays" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."public_holidays" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."public_holidays" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."public_holidays" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What public-holidays declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_public_holidays"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"public-holidays","level":3,"operations":{"read":"public_holidays.read","manage":"public_holidays.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_public_holidays"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_public_holidays"() to service_role;

-- blocks.public-holidays.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."save_holiday_calendar"(tenant uuid, country text, region text default null, name text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_holiday_calendar"($1, $2, $3, $4) $$;
revoke execute on function "api"."save_holiday_calendar"(uuid, text, text, text) from public, anon;
grant execute on function "api"."save_holiday_calendar"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."seed_public_holidays"(tenant uuid, country text, region text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."seed_public_holidays"($1, $2, $3) $$;
revoke execute on function "api"."seed_public_holidays"(uuid, text, text) from public, anon;
grant execute on function "api"."seed_public_holidays"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."upsert_public_holiday"(calendar_id uuid, on_date date, name text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_public_holiday"($1, $2, $3) $$;
revoke execute on function "api"."upsert_public_holiday"(uuid, date, text) from public, anon;
grant execute on function "api"."upsert_public_holiday"(uuid, date, text) to authenticated, service_role;

create or replace function "api"."delete_public_holiday"(calendar_id uuid, on_date date)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_public_holiday"($1, $2) $$;
revoke execute on function "api"."delete_public_holiday"(uuid, date) from public, anon;
grant execute on function "api"."delete_public_holiday"(uuid, date) to authenticated, service_role;

create or replace function "api"."list_holiday_calendars"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_holiday_calendars"($1) $$;
revoke execute on function "api"."list_holiday_calendars"(uuid) from public, anon;
grant execute on function "api"."list_holiday_calendars"(uuid) to authenticated, service_role;

create or replace function "api"."public_holiday_on"(tenant uuid, on_date date, country text, region text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."public_holiday_on"($1, $2, $3, $4) $$;
revoke execute on function "api"."public_holiday_on"(uuid, date, text, text) from public, anon;
grant execute on function "api"."public_holiday_on"(uuid, date, text, text) to authenticated, service_role;

create or replace function "api"."list_public_holidays"(tenant uuid, from_date date, to_date date, country text, region text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_public_holidays"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_public_holidays"(uuid, date, date, text, text) from public, anon;
grant execute on function "api"."list_public_holidays"(uuid, date, date, text, text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block-data public-holidays
-- @bsb-hash sha256:39d83cc8c62f777c923302332df57e91a123352c659ae810eec5db13a5a0b04b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('public-holidays', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block public-holidays@1 managed
-- @bsb-hash sha256:78bfca7bf822a73bca8d8c96d9b81b5d0043372515e98e90238437bedfdc1514
-- Public holiday calendars per country and region, seeded from built-in days for 2026 to 2030 and edited by hand, with a lookup that attendance, sick leave and time rules use to tell a holiday from a working day.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Public holidays: a calendar per country or region, seeded from built-in
-- days for 2026 to 2030 and edited by hand. Attendance, sick leave and time
-- rules read it; nothing here posts or blocks anything.

-- A holiday calendar of one country, or of one region of it, which holds the
-- national days and the region's own.
-- better_supabase.holiday_calendars is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."holiday_calendars" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."holiday_calendars" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."holiday_calendars" add column if not exists "country" char(2) constraint bsb_holiday_calendars_country_check check ("country" ~ '^[A-Z]{2}$');
alter table "better_supabase"."holiday_calendars" add column if not exists "region" text constraint bsb_holiday_calendars_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$');
alter table "better_supabase"."holiday_calendars" add column if not exists "name" text constraint bsb_holiday_calendars_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."holiday_calendars" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "holiday_calendars_id_idx" on "better_supabase"."holiday_calendars" ("id");
create unique index if not exists "holiday_calendars_place_key" on "better_supabase"."holiday_calendars" ("tenant_id", "country", coalesce("region", ''));
alter table "better_supabase"."holiday_calendars" enable row level security;
grant select on "better_supabase"."holiday_calendars" to authenticated;
grant all on "better_supabase"."holiday_calendars" to service_role;
create policy bsb_holiday_calendars_select on "better_supabase"."holiday_calendars"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

-- better_supabase.public_holidays is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."public_holidays" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."public_holidays" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."public_holidays" add column if not exists "calendar_id" uuid references "better_supabase"."holiday_calendars" ("id") on delete cascade;
alter table "better_supabase"."public_holidays" add column if not exists "on_date" date;
alter table "better_supabase"."public_holidays" add column if not exists "name" text constraint bsb_public_holidays_name_check check (length("name") >= 1 and length("name") <= 200);
create index if not exists "public_holidays_id_idx" on "better_supabase"."public_holidays" ("id");
create index if not exists "public_holidays_calendar_id_idx" on "better_supabase"."public_holidays" ("calendar_id");
create index if not exists "public_holidays_on_idx" on "better_supabase"."public_holidays" ("tenant_id", "on_date");
alter table "better_supabase"."public_holidays" enable row level security;
grant select on "better_supabase"."public_holidays" to authenticated;
grant all on "better_supabase"."public_holidays" to service_role;
create policy bsb_public_holidays_select on "better_supabase"."public_holidays"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

-- The calendar of a country or region, created when it is missing. region is
-- null for the country's national calendar.

create or replace function "better_supabase"."save_holiday_calendar"(tenant uuid, country text, region text default null, name text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_country text := upper(trim(save_holiday_calendar.country));
  v_region text := nullif(upper(trim(coalesce(save_holiday_calendar.region, ''))), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_holiday_calendar.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_country !~ '^[A-Z]{2}$' or (v_region is not null and v_region !~ '^[A-Z0-9]{1,6}$') then
    raise exception 'country is a two-letter code and region is up to six letters or digits' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x
    where x."tenant_id" = save_holiday_calendar.tenant and x."country" = v_country and x."region" is not distinct from v_region;
  if found then
    if nullif(trim(save_holiday_calendar.name), '') is not null then
      update "better_supabase"."holiday_calendars" x set "name" = trim(save_holiday_calendar.name) where x."id" = v_row."id" returning * into v_row;
    end if;
  else
    insert into "better_supabase"."holiday_calendars" ("tenant_id", "country", "region", "name")
    values (save_holiday_calendar.tenant, v_country, v_region,
      coalesce(nullif(trim(save_holiday_calendar.name), ''), 'Public holidays (' || v_country || coalesce(' ' || v_region, '') || ')'))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_holiday_calendar"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."save_holiday_calendar"(uuid, text, text, text) to authenticated, service_role;

-- Fills the calendar of a country, or of one of its regions, with the built-in
-- days of 2026 to 2030: the national days, and for a region its own on top.
-- Days already on the calendar keep their names. Returns the calendar and how
-- many days were added. A country the module has no days for gets an empty
-- calendar to fill by hand.
create or replace function "better_supabase"."seed_public_holidays"(tenant uuid, country text, region text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_data jsonb := '{"NL":{"":[["2026-01-01","Nieuwjaarsdag"],["2026-04-03","Goede Vrijdag"],["2026-04-05","Eerste Paasdag"],["2026-04-06","Tweede Paasdag"],["2026-04-27","Koningsdag"],["2026-05-14","Hemelvaartsdag"],["2026-05-24","Eerste Pinksterdag"],["2026-05-25","Tweede Pinksterdag"],["2026-12-25","Eerste Kerstdag"],["2026-12-26","Tweede Kerstdag"],["2027-01-01","Nieuwjaarsdag"],["2027-03-26","Goede Vrijdag"],["2027-03-28","Eerste Paasdag"],["2027-03-29","Tweede Paasdag"],["2027-04-27","Koningsdag"],["2027-05-06","Hemelvaartsdag"],["2027-05-16","Eerste Pinksterdag"],["2027-05-17","Tweede Pinksterdag"],["2027-12-25","Eerste Kerstdag"],["2027-12-26","Tweede Kerstdag"],["2028-01-01","Nieuwjaarsdag"],["2028-04-14","Goede Vrijdag"],["2028-04-16","Eerste Paasdag"],["2028-04-17","Tweede Paasdag"],["2028-04-27","Koningsdag"],["2028-05-25","Hemelvaartsdag"],["2028-06-04","Eerste Pinksterdag"],["2028-06-05","Tweede Pinksterdag"],["2028-12-25","Eerste Kerstdag"],["2028-12-26","Tweede Kerstdag"],["2029-01-01","Nieuwjaarsdag"],["2029-03-30","Goede Vrijdag"],["2029-04-01","Eerste Paasdag"],["2029-04-02","Tweede Paasdag"],["2029-04-27","Koningsdag"],["2029-05-10","Hemelvaartsdag"],["2029-05-20","Eerste Pinksterdag"],["2029-05-21","Tweede Pinksterdag"],["2029-12-25","Eerste Kerstdag"],["2029-12-26","Tweede Kerstdag"],["2030-01-01","Nieuwjaarsdag"],["2030-04-19","Goede Vrijdag"],["2030-04-21","Eerste Paasdag"],["2030-04-22","Tweede Paasdag"],["2030-04-27","Koningsdag"],["2030-05-30","Hemelvaartsdag"],["2030-06-09","Eerste Pinksterdag"],["2030-06-10","Tweede Pinksterdag"],["2030-12-25","Eerste Kerstdag"],["2030-12-26","Tweede Kerstdag"]]},"DE":{"":[["2026-01-01","Neujahr"],["2026-04-03","Karfreitag"],["2026-04-06","Ostermontag"],["2026-05-01","Tag der Arbeit"],["2026-05-14","Christi Himmelfahrt"],["2026-05-25","Pfingstmontag"],["2026-10-03","Tag der Deutschen Einheit"],["2026-12-25","1. Weihnachtstag"],["2026-12-26","2. Weihnachtstag"],["2027-01-01","Neujahr"],["2027-03-26","Karfreitag"],["2027-03-29","Ostermontag"],["2027-05-01","Tag der Arbeit"],["2027-05-06","Christi Himmelfahrt"],["2027-05-17","Pfingstmontag"],["2027-10-03","Tag der Deutschen Einheit"],["2027-12-25","1. Weihnachtstag"],["2027-12-26","2. Weihnachtstag"],["2028-01-01","Neujahr"],["2028-04-14","Karfreitag"],["2028-04-17","Ostermontag"],["2028-05-01","Tag der Arbeit"],["2028-05-25","Christi Himmelfahrt"],["2028-06-05","Pfingstmontag"],["2028-10-03","Tag der Deutschen Einheit"],["2028-12-25","1. Weihnachtstag"],["2028-12-26","2. Weihnachtstag"],["2029-01-01","Neujahr"],["2029-03-30","Karfreitag"],["2029-04-02","Ostermontag"],["2029-05-01","Tag der Arbeit"],["2029-05-10","Christi Himmelfahrt"],["2029-05-21","Pfingstmontag"],["2029-10-03","Tag der Deutschen Einheit"],["2029-12-25","1. Weihnachtstag"],["2029-12-26","2. Weihnachtstag"],["2030-01-01","Neujahr"],["2030-04-19","Karfreitag"],["2030-04-22","Ostermontag"],["2030-05-01","Tag der Arbeit"],["2030-05-30","Christi Himmelfahrt"],["2030-06-10","Pfingstmontag"],["2030-10-03","Tag der Deutschen Einheit"],["2030-12-25","1. Weihnachtstag"],["2030-12-26","2. Weihnachtstag"]],"BW":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BY":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BE":[["2026-03-08","Internationaler Frauentag"],["2027-03-08","Internationaler Frauentag"],["2028-03-08","Internationaler Frauentag"],["2029-03-08","Internationaler Frauentag"],["2030-03-08","Internationaler Frauentag"]],"NW":[["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]]},"FR":{"":[["2026-01-01","Jour de l''An"],["2026-04-06","Lundi de Pâques"],["2026-05-01","Fête du Travail"],["2026-05-08","Victoire 1945"],["2026-05-14","Ascension"],["2026-05-25","Lundi de Pentecôte"],["2026-07-14","Fête nationale"],["2026-08-15","Assomption"],["2026-11-01","Toussaint"],["2026-11-11","Armistice 1918"],["2026-12-25","Noël"],["2027-01-01","Jour de l''An"],["2027-03-29","Lundi de Pâques"],["2027-05-01","Fête du Travail"],["2027-05-08","Victoire 1945"],["2027-05-06","Ascension"],["2027-05-17","Lundi de Pentecôte"],["2027-07-14","Fête nationale"],["2027-08-15","Assomption"],["2027-11-01","Toussaint"],["2027-11-11","Armistice 1918"],["2027-12-25","Noël"],["2028-01-01","Jour de l''An"],["2028-04-17","Lundi de Pâques"],["2028-05-01","Fête du Travail"],["2028-05-08","Victoire 1945"],["2028-05-25","Ascension"],["2028-06-05","Lundi de Pentecôte"],["2028-07-14","Fête nationale"],["2028-08-15","Assomption"],["2028-11-01","Toussaint"],["2028-11-11","Armistice 1918"],["2028-12-25","Noël"],["2029-01-01","Jour de l''An"],["2029-04-02","Lundi de Pâques"],["2029-05-01","Fête du Travail"],["2029-05-08","Victoire 1945"],["2029-05-10","Ascension"],["2029-05-21","Lundi de Pentecôte"],["2029-07-14","Fête nationale"],["2029-08-15","Assomption"],["2029-11-01","Toussaint"],["2029-11-11","Armistice 1918"],["2029-12-25","Noël"],["2030-01-01","Jour de l''An"],["2030-04-22","Lundi de Pâques"],["2030-05-01","Fête du Travail"],["2030-05-08","Victoire 1945"],["2030-05-30","Ascension"],["2030-06-10","Lundi de Pentecôte"],["2030-07-14","Fête nationale"],["2030-08-15","Assomption"],["2030-11-01","Toussaint"],["2030-11-11","Armistice 1918"],["2030-12-25","Noël"]],"AM":[["2026-04-03","Vendredi saint"],["2026-12-26","Saint-Étienne"],["2027-03-26","Vendredi saint"],["2027-12-26","Saint-Étienne"],["2028-04-14","Vendredi saint"],["2028-12-26","Saint-Étienne"],["2029-03-30","Vendredi saint"],["2029-12-26","Saint-Étienne"],["2030-04-19","Vendredi saint"],["2030-12-26","Saint-Étienne"]]},"GB":{"":[["2026-01-01","New Year''s Day"],["2026-04-03","Good Friday"],["2026-04-06","Easter Monday"],["2026-05-04","Early May bank holiday"],["2026-05-25","Spring bank holiday"],["2026-08-31","Summer bank holiday"],["2026-12-25","Christmas Day"],["2026-12-28","Boxing Day"],["2027-01-01","New Year''s Day"],["2027-03-26","Good Friday"],["2027-03-29","Easter Monday"],["2027-05-03","Early May bank holiday"],["2027-05-31","Spring bank holiday"],["2027-08-30","Summer bank holiday"],["2027-12-27","Christmas Day"],["2027-12-28","Boxing Day"],["2028-01-03","New Year''s Day"],["2028-04-14","Good Friday"],["2028-04-17","Easter Monday"],["2028-05-01","Early May bank holiday"],["2028-05-29","Spring bank holiday"],["2028-08-28","Summer bank holiday"],["2028-12-25","Christmas Day"],["2028-12-26","Boxing Day"],["2029-01-01","New Year''s Day"],["2029-03-30","Good Friday"],["2029-04-02","Easter Monday"],["2029-05-07","Early May bank holiday"],["2029-05-28","Spring bank holiday"],["2029-08-27","Summer bank holiday"],["2029-12-25","Christmas Day"],["2029-12-26","Boxing Day"],["2030-01-01","New Year''s Day"],["2030-04-19","Good Friday"],["2030-04-22","Easter Monday"],["2030-05-06","Early May bank holiday"],["2030-05-27","Spring bank holiday"],["2030-08-26","Summer bank holiday"],["2030-12-25","Christmas Day"],["2030-12-26","Boxing Day"]],"SCT":[["2026-01-02","2nd January"],["2026-11-30","St Andrew''s Day"],["2027-01-02","2nd January"],["2027-11-30","St Andrew''s Day"],["2028-01-02","2nd January"],["2028-11-30","St Andrew''s Day"],["2029-01-02","2nd January"],["2029-11-30","St Andrew''s Day"],["2030-01-02","2nd January"],["2030-11-30","St Andrew''s Day"]],"NIR":[["2026-03-17","St Patrick''s Day"],["2026-07-12","Battle of the Boyne"],["2027-03-17","St Patrick''s Day"],["2027-07-12","Battle of the Boyne"],["2028-03-17","St Patrick''s Day"],["2028-07-12","Battle of the Boyne"],["2029-03-17","St Patrick''s Day"],["2029-07-12","Battle of the Boyne"],["2030-03-17","St Patrick''s Day"],["2030-07-12","Battle of the Boyne"]]},"US":{"":[["2026-01-01","New Year''s Day"],["2026-01-19","Martin Luther King Jr. Day"],["2026-02-16","Presidents'' Day"],["2026-05-25","Memorial Day"],["2026-06-19","Juneteenth"],["2026-07-04","Independence Day"],["2026-09-07","Labor Day"],["2026-10-12","Columbus Day"],["2026-11-11","Veterans Day"],["2026-11-26","Thanksgiving Day"],["2026-12-25","Christmas Day"],["2027-01-01","New Year''s Day"],["2027-01-18","Martin Luther King Jr. Day"],["2027-02-15","Presidents'' Day"],["2027-05-31","Memorial Day"],["2027-06-19","Juneteenth"],["2027-07-04","Independence Day"],["2027-09-06","Labor Day"],["2027-10-11","Columbus Day"],["2027-11-11","Veterans Day"],["2027-11-25","Thanksgiving Day"],["2027-12-25","Christmas Day"],["2028-01-01","New Year''s Day"],["2028-01-17","Martin Luther King Jr. Day"],["2028-02-21","Presidents'' Day"],["2028-05-29","Memorial Day"],["2028-06-19","Juneteenth"],["2028-07-04","Independence Day"],["2028-09-04","Labor Day"],["2028-10-09","Columbus Day"],["2028-11-11","Veterans Day"],["2028-11-23","Thanksgiving Day"],["2028-12-25","Christmas Day"],["2029-01-01","New Year''s Day"],["2029-01-15","Martin Luther King Jr. Day"],["2029-02-19","Presidents'' Day"],["2029-05-28","Memorial Day"],["2029-06-19","Juneteenth"],["2029-07-04","Independence Day"],["2029-09-03","Labor Day"],["2029-10-08","Columbus Day"],["2029-11-11","Veterans Day"],["2029-11-22","Thanksgiving Day"],["2029-12-25","Christmas Day"],["2030-01-01","New Year''s Day"],["2030-01-21","Martin Luther King Jr. Day"],["2030-02-18","Presidents'' Day"],["2030-05-27","Memorial Day"],["2030-06-19","Juneteenth"],["2030-07-04","Independence Day"],["2030-09-02","Labor Day"],["2030-10-14","Columbus Day"],["2030-11-11","Veterans Day"],["2030-11-28","Thanksgiving Day"],["2030-12-25","Christmas Day"]]}}'::jsonb;
  v_country text := upper(trim(seed_public_holidays.country));
  v_region text := nullif(upper(trim(coalesce(seed_public_holidays.region, ''))), '');
  v_calendar jsonb;
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', seed_public_holidays.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_region is not null and not (v_data -> v_country ? v_region) then
    raise exception 'no built-in days for that region; add them by hand' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  v_calendar := "better_supabase"."save_holiday_calendar"(seed_public_holidays.tenant, v_country, v_region, null);
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = (v_calendar ->> 'id')::uuid;
  insert into "better_supabase"."public_holidays" ("tenant_id", "calendar_id", "on_date", "name")
  select v_row."tenant_id", v_row."id", (d ->> 0)::date, d ->> 1
  from jsonb_array_elements(coalesce(v_data -> v_country -> '', '[]'::jsonb) || case when v_region is null then '[]'::jsonb else coalesce(v_data -> v_country -> v_region, '[]'::jsonb) end) d
  on conflict ("calendar_id", "on_date") do nothing;
  get diagnostics v_added = row_count;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = v_row."id")) || jsonb_build_object('added', v_added);
end;
$$;
revoke execute on function "better_supabase"."seed_public_holidays"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."seed_public_holidays"(uuid, text, text) to authenticated, service_role;

-- Adds a day to a calendar, or renames the day it already has on that date.
create or replace function "better_supabase"."upsert_public_holiday"(calendar_id uuid, on_date date, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = upsert_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  if upsert_public_holiday.on_date is null or nullif(trim(upsert_public_holiday.name), '') is null then
    raise exception 'a holiday has a date and a name' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  insert into "better_supabase"."public_holidays" ("tenant_id", "calendar_id", "on_date", "name")
  values (v_row."tenant_id", v_row."id", upsert_public_holiday.on_date, trim(upsert_public_holiday.name))
  on conflict ("calendar_id", "on_date") do update set "name" = excluded."name";
  return jsonb_build_object('calendarId', v_row."id", 'on', upsert_public_holiday.on_date, 'name', trim(upsert_public_holiday.name));
end;
$$;
revoke execute on function "better_supabase"."upsert_public_holiday"(uuid, date, text) from public, anon;
grant execute on function "better_supabase"."upsert_public_holiday"(uuid, date, text) to authenticated, service_role;

-- Removes the day a calendar has on a date. Returns whether it had one.
create or replace function "better_supabase"."delete_public_holiday"(calendar_id uuid, on_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = delete_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  delete from "better_supabase"."public_holidays" x where x."calendar_id" = v_row."id" and x."on_date" = delete_public_holiday.on_date;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."delete_public_holiday"(uuid, date) from public, anon;
grant execute on function "better_supabase"."delete_public_holiday"(uuid, date) to authenticated, service_role;

-- The organization's holiday calendars with how many days each holds.
create or replace function "better_supabase"."list_holiday_calendars"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_holiday_calendars.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'country', x."country",
      'region', x."region", 'name', x."name", 'createdAt', x."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = x."id")) order by x."country", x."region" nulls first), '[]'::jsonb)
    from "better_supabase"."holiday_calendars" x where x."tenant_id" = list_holiday_calendars.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_holiday_calendars"(uuid) from public, anon;
grant execute on function "better_supabase"."list_holiday_calendars"(uuid) to authenticated, service_role;

-- The calendar a place uses: its region's when it has one, else the country's.
create or replace function "better_supabase"."holiday_calendar_for"(tenant uuid, country text, region text default null)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."id" from "better_supabase"."holiday_calendars" x
  where x."tenant_id" = holiday_calendar_for.tenant and x."country" = upper(holiday_calendar_for.country)
    and (x."region" is null or x."region" = upper(holiday_calendar_for.region))
  order by (x."region" is not null) desc
  limit 1
$$;
revoke execute on function "better_supabase"."holiday_calendar_for"(uuid, text, text) from public, anon, authenticated;

-- The name of the public holiday on a date at a place, or null. The other
-- blocks that skip holidays call this; it checks no permission.
create or replace function "better_supabase"."public_holiday_name"(tenant uuid, on_date date, country text, region text default null)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select x."name" from "better_supabase"."public_holidays" x
  where x."calendar_id" = "better_supabase"."holiday_calendar_for"(public_holiday_name.tenant, public_holiday_name.country, public_holiday_name.region)
    and x."on_date" = public_holiday_name.on_date
$$;
revoke execute on function "better_supabase"."public_holiday_name"(uuid, date, text, text) from public, anon, authenticated;

-- Whether a date is a public holiday at a place: { isHoliday, name }.
create or replace function "better_supabase"."public_holiday_on"(tenant uuid, on_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', public_holiday_on.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  v_name := "better_supabase"."public_holiday_name"(public_holiday_on.tenant, public_holiday_on.on_date, public_holiday_on.country, public_holiday_on.region);
  return jsonb_build_object('on', public_holiday_on.on_date, 'isHoliday', v_name is not null, 'name', v_name);
end;
$$;
revoke execute on function "better_supabase"."public_holiday_on"(uuid, date, text, text) from public, anon;
grant execute on function "better_supabase"."public_holiday_on"(uuid, date, text, text) to authenticated, service_role;

-- The holidays of a place between two dates, oldest first.
create or replace function "better_supabase"."list_public_holidays"(tenant uuid, from_date date, to_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_public_holidays.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('on', x."on_date", 'name', x."name") order by x."on_date"), '[]'::jsonb)
    from "better_supabase"."public_holidays" x
    where x."calendar_id" = "better_supabase"."holiday_calendar_for"(list_public_holidays.tenant, list_public_holidays.country, list_public_holidays.region)
      and x."on_date" between list_public_holidays.from_date and list_public_holidays.to_date
  );
end;
$$;
revoke execute on function "better_supabase"."list_public_holidays"(uuid, date, date, text, text) from public, anon;
grant execute on function "better_supabase"."list_public_holidays"(uuid, date, date, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."holiday_calendars" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."holiday_calendars" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."holiday_calendars" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."holiday_calendars" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."public_holidays" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."public_holidays" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."public_holidays" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."public_holidays" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What public-holidays declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_public_holidays"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"public-holidays","level":3,"operations":{"read":"public_holidays.read","manage":"public_holidays.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_public_holidays"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_public_holidays"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block-data public-holidays
-- @bsb-hash sha256:39d83cc8c62f777c923302332df57e91a123352c659ae810eec5db13a5a0b04b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('public-holidays', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block public-holidays@1 managed
-- @bsb-hash sha256:ae41d2cf94cf874bb49394793e9063b5430a165618155e4bae98dd4e48ba4e4a
-- Public holiday calendars per country and region, seeded from built-in days for 2026 to 2030 and edited by hand, with a lookup that attendance, sick leave and time rules use to tell a holiday from a working day.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Public holidays: a calendar per country or region, seeded from built-in
-- days for 2026 to 2030 and edited by hand. Attendance, sick leave and time
-- rules read it; nothing here posts or blocks anything.

-- A holiday calendar of one country, or of one region of it, which holds the
-- national days and the region's own.
create table "better_supabase"."holiday_calendars" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "country" char(2) not null constraint bsb_holiday_calendars_country_check check ("country" ~ '^[A-Z]{2}$'),
  "region" text constraint bsb_holiday_calendars_region_check check ("region" is null or "region" ~ '^[A-Z0-9]{1,6}$'),
  "name" text not null constraint bsb_holiday_calendars_name_check check (length("name") >= 1 and length("name") <= 200),
  "created_at" timestamptz not null default now()
);
create unique index "holiday_calendars_place_key" on "better_supabase"."holiday_calendars" ("org_id", "country", coalesce("region", ''));
alter table "better_supabase"."holiday_calendars" enable row level security;
revoke all on "better_supabase"."holiday_calendars" from public, anon, authenticated;
grant select on "better_supabase"."holiday_calendars" to authenticated;
grant all on "better_supabase"."holiday_calendars" to service_role;
create policy bsb_holiday_calendars_read on "better_supabase"."holiday_calendars"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

create table "better_supabase"."public_holidays" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "calendar_id" uuid not null references "better_supabase"."holiday_calendars" ("id") on delete cascade,
  "on_date" date not null,
  "name" text not null constraint bsb_public_holidays_name_check check (length("name") >= 1 and length("name") <= 200),
  unique ("calendar_id", "on_date")
);
create index "public_holidays_on_idx" on "better_supabase"."public_holidays" ("org_id", "on_date");
alter table "better_supabase"."public_holidays" enable row level security;
revoke all on "better_supabase"."public_holidays" from public, anon, authenticated;
grant select on "better_supabase"."public_holidays" to authenticated;
grant all on "better_supabase"."public_holidays" to service_role;
create policy bsb_public_holidays_read on "better_supabase"."public_holidays"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))));

-- The calendar of a country or region, created when it is missing. region is
-- null for the country's national calendar.

create or replace function "better_supabase"."save_holiday_calendar"(tenant uuid, country text, region text default null, name text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_country text := upper(trim(save_holiday_calendar.country));
  v_region text := nullif(upper(trim(coalesce(save_holiday_calendar.region, ''))), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_holiday_calendar.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_country !~ '^[A-Z]{2}$' or (v_region is not null and v_region !~ '^[A-Z0-9]{1,6}$') then
    raise exception 'country is a two-letter code and region is up to six letters or digits' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x
    where x."org_id" = save_holiday_calendar.tenant and x."country" = v_country and x."region" is not distinct from v_region;
  if found then
    if nullif(trim(save_holiday_calendar.name), '') is not null then
      update "better_supabase"."holiday_calendars" x set "name" = trim(save_holiday_calendar.name) where x."id" = v_row."id" returning * into v_row;
    end if;
  else
    insert into "better_supabase"."holiday_calendars" ("org_id", "country", "region", "name")
    values (save_holiday_calendar.tenant, v_country, v_region,
      coalesce(nullif(trim(save_holiday_calendar.name), ''), 'Public holidays (' || v_country || coalesce(' ' || v_region, '') || ')'))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_holiday_calendar"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."save_holiday_calendar"(uuid, text, text, text) to authenticated, service_role;

-- Fills the calendar of a country, or of one of its regions, with the built-in
-- days of 2026 to 2030: the national days, and for a region its own on top.
-- Days already on the calendar keep their names. Returns the calendar and how
-- many days were added. A country the module has no days for gets an empty
-- calendar to fill by hand.
create or replace function "better_supabase"."seed_public_holidays"(tenant uuid, country text, region text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_data jsonb := '{"NL":{"":[["2026-01-01","Nieuwjaarsdag"],["2026-04-03","Goede Vrijdag"],["2026-04-05","Eerste Paasdag"],["2026-04-06","Tweede Paasdag"],["2026-04-27","Koningsdag"],["2026-05-14","Hemelvaartsdag"],["2026-05-24","Eerste Pinksterdag"],["2026-05-25","Tweede Pinksterdag"],["2026-12-25","Eerste Kerstdag"],["2026-12-26","Tweede Kerstdag"],["2027-01-01","Nieuwjaarsdag"],["2027-03-26","Goede Vrijdag"],["2027-03-28","Eerste Paasdag"],["2027-03-29","Tweede Paasdag"],["2027-04-27","Koningsdag"],["2027-05-06","Hemelvaartsdag"],["2027-05-16","Eerste Pinksterdag"],["2027-05-17","Tweede Pinksterdag"],["2027-12-25","Eerste Kerstdag"],["2027-12-26","Tweede Kerstdag"],["2028-01-01","Nieuwjaarsdag"],["2028-04-14","Goede Vrijdag"],["2028-04-16","Eerste Paasdag"],["2028-04-17","Tweede Paasdag"],["2028-04-27","Koningsdag"],["2028-05-25","Hemelvaartsdag"],["2028-06-04","Eerste Pinksterdag"],["2028-06-05","Tweede Pinksterdag"],["2028-12-25","Eerste Kerstdag"],["2028-12-26","Tweede Kerstdag"],["2029-01-01","Nieuwjaarsdag"],["2029-03-30","Goede Vrijdag"],["2029-04-01","Eerste Paasdag"],["2029-04-02","Tweede Paasdag"],["2029-04-27","Koningsdag"],["2029-05-10","Hemelvaartsdag"],["2029-05-20","Eerste Pinksterdag"],["2029-05-21","Tweede Pinksterdag"],["2029-12-25","Eerste Kerstdag"],["2029-12-26","Tweede Kerstdag"],["2030-01-01","Nieuwjaarsdag"],["2030-04-19","Goede Vrijdag"],["2030-04-21","Eerste Paasdag"],["2030-04-22","Tweede Paasdag"],["2030-04-27","Koningsdag"],["2030-05-30","Hemelvaartsdag"],["2030-06-09","Eerste Pinksterdag"],["2030-06-10","Tweede Pinksterdag"],["2030-12-25","Eerste Kerstdag"],["2030-12-26","Tweede Kerstdag"]]},"DE":{"":[["2026-01-01","Neujahr"],["2026-04-03","Karfreitag"],["2026-04-06","Ostermontag"],["2026-05-01","Tag der Arbeit"],["2026-05-14","Christi Himmelfahrt"],["2026-05-25","Pfingstmontag"],["2026-10-03","Tag der Deutschen Einheit"],["2026-12-25","1. Weihnachtstag"],["2026-12-26","2. Weihnachtstag"],["2027-01-01","Neujahr"],["2027-03-26","Karfreitag"],["2027-03-29","Ostermontag"],["2027-05-01","Tag der Arbeit"],["2027-05-06","Christi Himmelfahrt"],["2027-05-17","Pfingstmontag"],["2027-10-03","Tag der Deutschen Einheit"],["2027-12-25","1. Weihnachtstag"],["2027-12-26","2. Weihnachtstag"],["2028-01-01","Neujahr"],["2028-04-14","Karfreitag"],["2028-04-17","Ostermontag"],["2028-05-01","Tag der Arbeit"],["2028-05-25","Christi Himmelfahrt"],["2028-06-05","Pfingstmontag"],["2028-10-03","Tag der Deutschen Einheit"],["2028-12-25","1. Weihnachtstag"],["2028-12-26","2. Weihnachtstag"],["2029-01-01","Neujahr"],["2029-03-30","Karfreitag"],["2029-04-02","Ostermontag"],["2029-05-01","Tag der Arbeit"],["2029-05-10","Christi Himmelfahrt"],["2029-05-21","Pfingstmontag"],["2029-10-03","Tag der Deutschen Einheit"],["2029-12-25","1. Weihnachtstag"],["2029-12-26","2. Weihnachtstag"],["2030-01-01","Neujahr"],["2030-04-19","Karfreitag"],["2030-04-22","Ostermontag"],["2030-05-01","Tag der Arbeit"],["2030-05-30","Christi Himmelfahrt"],["2030-06-10","Pfingstmontag"],["2030-10-03","Tag der Deutschen Einheit"],["2030-12-25","1. Weihnachtstag"],["2030-12-26","2. Weihnachtstag"]],"BW":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BY":[["2026-01-06","Heilige Drei Könige"],["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-01-06","Heilige Drei Könige"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-01-06","Heilige Drei Könige"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-01-06","Heilige Drei Könige"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-01-06","Heilige Drei Könige"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]],"BE":[["2026-03-08","Internationaler Frauentag"],["2027-03-08","Internationaler Frauentag"],["2028-03-08","Internationaler Frauentag"],["2029-03-08","Internationaler Frauentag"],["2030-03-08","Internationaler Frauentag"]],"NW":[["2026-06-04","Fronleichnam"],["2026-11-01","Allerheiligen"],["2027-05-27","Fronleichnam"],["2027-11-01","Allerheiligen"],["2028-06-15","Fronleichnam"],["2028-11-01","Allerheiligen"],["2029-05-31","Fronleichnam"],["2029-11-01","Allerheiligen"],["2030-06-20","Fronleichnam"],["2030-11-01","Allerheiligen"]]},"FR":{"":[["2026-01-01","Jour de l''An"],["2026-04-06","Lundi de Pâques"],["2026-05-01","Fête du Travail"],["2026-05-08","Victoire 1945"],["2026-05-14","Ascension"],["2026-05-25","Lundi de Pentecôte"],["2026-07-14","Fête nationale"],["2026-08-15","Assomption"],["2026-11-01","Toussaint"],["2026-11-11","Armistice 1918"],["2026-12-25","Noël"],["2027-01-01","Jour de l''An"],["2027-03-29","Lundi de Pâques"],["2027-05-01","Fête du Travail"],["2027-05-08","Victoire 1945"],["2027-05-06","Ascension"],["2027-05-17","Lundi de Pentecôte"],["2027-07-14","Fête nationale"],["2027-08-15","Assomption"],["2027-11-01","Toussaint"],["2027-11-11","Armistice 1918"],["2027-12-25","Noël"],["2028-01-01","Jour de l''An"],["2028-04-17","Lundi de Pâques"],["2028-05-01","Fête du Travail"],["2028-05-08","Victoire 1945"],["2028-05-25","Ascension"],["2028-06-05","Lundi de Pentecôte"],["2028-07-14","Fête nationale"],["2028-08-15","Assomption"],["2028-11-01","Toussaint"],["2028-11-11","Armistice 1918"],["2028-12-25","Noël"],["2029-01-01","Jour de l''An"],["2029-04-02","Lundi de Pâques"],["2029-05-01","Fête du Travail"],["2029-05-08","Victoire 1945"],["2029-05-10","Ascension"],["2029-05-21","Lundi de Pentecôte"],["2029-07-14","Fête nationale"],["2029-08-15","Assomption"],["2029-11-01","Toussaint"],["2029-11-11","Armistice 1918"],["2029-12-25","Noël"],["2030-01-01","Jour de l''An"],["2030-04-22","Lundi de Pâques"],["2030-05-01","Fête du Travail"],["2030-05-08","Victoire 1945"],["2030-05-30","Ascension"],["2030-06-10","Lundi de Pentecôte"],["2030-07-14","Fête nationale"],["2030-08-15","Assomption"],["2030-11-01","Toussaint"],["2030-11-11","Armistice 1918"],["2030-12-25","Noël"]],"AM":[["2026-04-03","Vendredi saint"],["2026-12-26","Saint-Étienne"],["2027-03-26","Vendredi saint"],["2027-12-26","Saint-Étienne"],["2028-04-14","Vendredi saint"],["2028-12-26","Saint-Étienne"],["2029-03-30","Vendredi saint"],["2029-12-26","Saint-Étienne"],["2030-04-19","Vendredi saint"],["2030-12-26","Saint-Étienne"]]},"GB":{"":[["2026-01-01","New Year''s Day"],["2026-04-03","Good Friday"],["2026-04-06","Easter Monday"],["2026-05-04","Early May bank holiday"],["2026-05-25","Spring bank holiday"],["2026-08-31","Summer bank holiday"],["2026-12-25","Christmas Day"],["2026-12-28","Boxing Day"],["2027-01-01","New Year''s Day"],["2027-03-26","Good Friday"],["2027-03-29","Easter Monday"],["2027-05-03","Early May bank holiday"],["2027-05-31","Spring bank holiday"],["2027-08-30","Summer bank holiday"],["2027-12-27","Christmas Day"],["2027-12-28","Boxing Day"],["2028-01-03","New Year''s Day"],["2028-04-14","Good Friday"],["2028-04-17","Easter Monday"],["2028-05-01","Early May bank holiday"],["2028-05-29","Spring bank holiday"],["2028-08-28","Summer bank holiday"],["2028-12-25","Christmas Day"],["2028-12-26","Boxing Day"],["2029-01-01","New Year''s Day"],["2029-03-30","Good Friday"],["2029-04-02","Easter Monday"],["2029-05-07","Early May bank holiday"],["2029-05-28","Spring bank holiday"],["2029-08-27","Summer bank holiday"],["2029-12-25","Christmas Day"],["2029-12-26","Boxing Day"],["2030-01-01","New Year''s Day"],["2030-04-19","Good Friday"],["2030-04-22","Easter Monday"],["2030-05-06","Early May bank holiday"],["2030-05-27","Spring bank holiday"],["2030-08-26","Summer bank holiday"],["2030-12-25","Christmas Day"],["2030-12-26","Boxing Day"]],"SCT":[["2026-01-02","2nd January"],["2026-11-30","St Andrew''s Day"],["2027-01-02","2nd January"],["2027-11-30","St Andrew''s Day"],["2028-01-02","2nd January"],["2028-11-30","St Andrew''s Day"],["2029-01-02","2nd January"],["2029-11-30","St Andrew''s Day"],["2030-01-02","2nd January"],["2030-11-30","St Andrew''s Day"]],"NIR":[["2026-03-17","St Patrick''s Day"],["2026-07-12","Battle of the Boyne"],["2027-03-17","St Patrick''s Day"],["2027-07-12","Battle of the Boyne"],["2028-03-17","St Patrick''s Day"],["2028-07-12","Battle of the Boyne"],["2029-03-17","St Patrick''s Day"],["2029-07-12","Battle of the Boyne"],["2030-03-17","St Patrick''s Day"],["2030-07-12","Battle of the Boyne"]]},"US":{"":[["2026-01-01","New Year''s Day"],["2026-01-19","Martin Luther King Jr. Day"],["2026-02-16","Presidents'' Day"],["2026-05-25","Memorial Day"],["2026-06-19","Juneteenth"],["2026-07-04","Independence Day"],["2026-09-07","Labor Day"],["2026-10-12","Columbus Day"],["2026-11-11","Veterans Day"],["2026-11-26","Thanksgiving Day"],["2026-12-25","Christmas Day"],["2027-01-01","New Year''s Day"],["2027-01-18","Martin Luther King Jr. Day"],["2027-02-15","Presidents'' Day"],["2027-05-31","Memorial Day"],["2027-06-19","Juneteenth"],["2027-07-04","Independence Day"],["2027-09-06","Labor Day"],["2027-10-11","Columbus Day"],["2027-11-11","Veterans Day"],["2027-11-25","Thanksgiving Day"],["2027-12-25","Christmas Day"],["2028-01-01","New Year''s Day"],["2028-01-17","Martin Luther King Jr. Day"],["2028-02-21","Presidents'' Day"],["2028-05-29","Memorial Day"],["2028-06-19","Juneteenth"],["2028-07-04","Independence Day"],["2028-09-04","Labor Day"],["2028-10-09","Columbus Day"],["2028-11-11","Veterans Day"],["2028-11-23","Thanksgiving Day"],["2028-12-25","Christmas Day"],["2029-01-01","New Year''s Day"],["2029-01-15","Martin Luther King Jr. Day"],["2029-02-19","Presidents'' Day"],["2029-05-28","Memorial Day"],["2029-06-19","Juneteenth"],["2029-07-04","Independence Day"],["2029-09-03","Labor Day"],["2029-10-08","Columbus Day"],["2029-11-11","Veterans Day"],["2029-11-22","Thanksgiving Day"],["2029-12-25","Christmas Day"],["2030-01-01","New Year''s Day"],["2030-01-21","Martin Luther King Jr. Day"],["2030-02-18","Presidents'' Day"],["2030-05-27","Memorial Day"],["2030-06-19","Juneteenth"],["2030-07-04","Independence Day"],["2030-09-02","Labor Day"],["2030-10-14","Columbus Day"],["2030-11-11","Veterans Day"],["2030-11-28","Thanksgiving Day"],["2030-12-25","Christmas Day"]]}}'::jsonb;
  v_country text := upper(trim(seed_public_holidays.country));
  v_region text := nullif(upper(trim(coalesce(seed_public_holidays.region, ''))), '');
  v_calendar jsonb;
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', seed_public_holidays.tenant, 'public_holidays.manage'), false)) then
    raise exception 'not allowed to manage public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  if v_region is not null and not (v_data -> v_country ? v_region) then
    raise exception 'no built-in days for that region; add them by hand' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  v_calendar := "better_supabase"."save_holiday_calendar"(seed_public_holidays.tenant, v_country, v_region, null);
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = (v_calendar ->> 'id')::uuid;
  insert into "better_supabase"."public_holidays" ("org_id", "calendar_id", "on_date", "name")
  select v_row."org_id", v_row."id", (d ->> 0)::date, d ->> 1
  from jsonb_array_elements(coalesce(v_data -> v_country -> '', '[]'::jsonb) || case when v_region is null then '[]'::jsonb else coalesce(v_data -> v_country -> v_region, '[]'::jsonb) end) d
  on conflict ("calendar_id", "on_date") do nothing;
  get diagnostics v_added = row_count;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'country', v_row."country",
      'region', v_row."region", 'name', v_row."name", 'createdAt', v_row."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = v_row."id")) || jsonb_build_object('added', v_added);
end;
$$;
revoke execute on function "better_supabase"."seed_public_holidays"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."seed_public_holidays"(uuid, text, text) to authenticated, service_role;

-- Adds a day to a calendar, or renames the day it already has on that date.
create or replace function "better_supabase"."upsert_public_holiday"(calendar_id uuid, on_date date, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = upsert_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  if upsert_public_holiday.on_date is null or nullif(trim(upsert_public_holiday.name), '') is null then
    raise exception 'a holiday has a date and a name' using errcode = '22023', hint = 'PUBLIC_HOLIDAYS_INVALID';
  end if;
  insert into "better_supabase"."public_holidays" ("org_id", "calendar_id", "on_date", "name")
  values (v_row."org_id", v_row."id", upsert_public_holiday.on_date, trim(upsert_public_holiday.name))
  on conflict ("calendar_id", "on_date") do update set "name" = excluded."name";
  return jsonb_build_object('calendarId', v_row."id", 'on', upsert_public_holiday.on_date, 'name', trim(upsert_public_holiday.name));
end;
$$;
revoke execute on function "better_supabase"."upsert_public_holiday"(uuid, date, text) from public, anon;
grant execute on function "better_supabase"."upsert_public_holiday"(uuid, date, text) to authenticated, service_role;

-- Removes the day a calendar has on a date. Returns whether it had one.
create or replace function "better_supabase"."delete_public_holiday"(calendar_id uuid, on_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."holiday_calendars"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."holiday_calendars" x where x."id" = delete_public_holiday.calendar_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'public_holidays.manage'), false)) then
    raise exception 'no such holiday calendar you can read' using errcode = 'P0002', hint = 'PUBLIC_HOLIDAYS_CALENDAR_NOT_FOUND';
  end if;
  delete from "better_supabase"."public_holidays" x where x."calendar_id" = v_row."id" and x."on_date" = delete_public_holiday.on_date;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."delete_public_holiday"(uuid, date) from public, anon;
grant execute on function "better_supabase"."delete_public_holiday"(uuid, date) to authenticated, service_role;

-- The organization's holiday calendars with how many days each holds.
create or replace function "better_supabase"."list_holiday_calendars"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_holiday_calendars.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'country', x."country",
      'region', x."region", 'name', x."name", 'createdAt', x."created_at",
      'holidays', (select count(*) from "better_supabase"."public_holidays" y where y."calendar_id" = x."id")) order by x."country", x."region" nulls first), '[]'::jsonb)
    from "better_supabase"."holiday_calendars" x where x."org_id" = list_holiday_calendars.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_holiday_calendars"(uuid) from public, anon;
grant execute on function "better_supabase"."list_holiday_calendars"(uuid) to authenticated, service_role;

-- The calendar a place uses: its region's when it has one, else the country's.
create or replace function "better_supabase"."holiday_calendar_for"(tenant uuid, country text, region text default null)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."id" from "better_supabase"."holiday_calendars" x
  where x."org_id" = holiday_calendar_for.tenant and x."country" = upper(holiday_calendar_for.country)
    and (x."region" is null or x."region" = upper(holiday_calendar_for.region))
  order by (x."region" is not null) desc
  limit 1
$$;
revoke execute on function "better_supabase"."holiday_calendar_for"(uuid, text, text) from public, anon, authenticated;

-- The name of the public holiday on a date at a place, or null. The other
-- blocks that skip holidays call this; it checks no permission.
create or replace function "better_supabase"."public_holiday_name"(tenant uuid, on_date date, country text, region text default null)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select x."name" from "better_supabase"."public_holidays" x
  where x."calendar_id" = "better_supabase"."holiday_calendar_for"(public_holiday_name.tenant, public_holiday_name.country, public_holiday_name.region)
    and x."on_date" = public_holiday_name.on_date
$$;
revoke execute on function "better_supabase"."public_holiday_name"(uuid, date, text, text) from public, anon, authenticated;

-- Whether a date is a public holiday at a place: { isHoliday, name }.
create or replace function "better_supabase"."public_holiday_on"(tenant uuid, on_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', public_holiday_on.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  v_name := "better_supabase"."public_holiday_name"(public_holiday_on.tenant, public_holiday_on.on_date, public_holiday_on.country, public_holiday_on.region);
  return jsonb_build_object('on', public_holiday_on.on_date, 'isHoliday', v_name is not null, 'name', v_name);
end;
$$;
revoke execute on function "better_supabase"."public_holiday_on"(uuid, date, text, text) from public, anon;
grant execute on function "better_supabase"."public_holiday_on"(uuid, date, text, text) to authenticated, service_role;

-- The holidays of a place between two dates, oldest first.
create or replace function "better_supabase"."list_public_holidays"(tenant uuid, from_date date, to_date date, country text, region text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_public_holidays.tenant, 'public_holidays.read'), false)) then
    raise exception 'not allowed to read public holidays' using errcode = '42501', hint = 'PUBLIC_HOLIDAYS_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('on', x."on_date", 'name', x."name") order by x."on_date"), '[]'::jsonb)
    from "better_supabase"."public_holidays" x
    where x."calendar_id" = "better_supabase"."holiday_calendar_for"(list_public_holidays.tenant, list_public_holidays.country, list_public_holidays.region)
      and x."on_date" between list_public_holidays.from_date and list_public_holidays.to_date
  );
end;
$$;
revoke execute on function "better_supabase"."list_public_holidays"(uuid, date, date, text, text) from public, anon;
grant execute on function "better_supabase"."list_public_holidays"(uuid, date, date, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."holiday_calendars" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."holiday_calendars" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."holiday_calendars" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."holiday_calendars" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."public_holidays" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('public_holidays.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."public_holidays" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."public_holidays" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."public_holidays" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- What public-holidays declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_public_holidays"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"public-holidays","level":3,"operations":{"read":"public_holidays.read","manage":"public_holidays.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_public_holidays"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_public_holidays"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_202_public_holidays.sql
-- better-supabase module: public-holidays
-- @bsb-block-data public-holidays
-- @bsb-hash sha256:39d83cc8c62f777c923302332df57e91a123352c659ae810eec5db13a5a0b04b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('public-holidays', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
