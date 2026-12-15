-- @bsb-migration reviewed_upgrade 0.111.0
-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed

-- sso: version 3 to 4. A SCIM group grants the role its organization maps it to (scim_group_roles), not the role its name matches. Creates the table and turns every role a group has now into a mapping, so no member's role changes.
-- Which role a SCIM group grants, chosen by each organization
-- (update_scim_group_role). Two organizations can map a group with the same
-- name to different roles.
create table if not exists "better_supabase"."scim_group_roles" (
  "group_id" uuid primary key references "better_supabase"."scim_groups" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "role" text not null check ("role" = any (array['admin', 'member', 'viewer']::text[])),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create index if not exists "scim_group_roles_tenant_idx" on "better_supabase"."scim_group_roles" ("tenant_id");
create index if not exists "scim_group_roles_created_by_idx" on "better_supabase"."scim_group_roles" ("created_by") where "created_by" is not null;
alter table "better_supabase"."scim_group_roles" enable row level security;
revoke all on "better_supabase"."scim_group_roles" from public, anon, authenticated;
grant all on "better_supabase"."scim_group_roles" to service_role;
insert into "better_supabase"."scim_group_roles" ("group_id", "tenant_id", "role")
select x."id", x."tenant_id", x."role"::text
from "better_supabase"."scim_groups" x
where x."role"::text = any (array['admin', 'member', 'viewer']::text[])
on conflict ("group_id") do nothing;
do $$ begin drop function if exists "better_supabase"."scim_group_role"(text); exception when dependent_objects_still_exist then null; end $$;


-- bookings: version 2 to 3. booking_policies.auto_confirm_percent becomes auto_confirm_bps in basis points (10000 is every seat); the step multiplies each stored percentage by 100. save_booking_policy and get_booking_policy use autoConfirmBps.
do $$
declare
  v_check record;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'better_supabase' and table_name = 'booking_policies' and column_name = 'auto_confirm_percent') then
    return;
  end if;
  for v_check in
    select k.conname from pg_constraint k
    join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any (k.conkey)
    where k.conrelid = '"better_supabase"."booking_policies"'::regclass and k.contype = 'c' and a.attname = 'auto_confirm_percent'
  loop
    execute format('alter table "better_supabase"."booking_policies" drop constraint %I', v_check.conname);
  end loop;
  alter table "better_supabase"."booking_policies" alter column "auto_confirm_percent" drop default;
  alter table "better_supabase"."booking_policies" alter column "auto_confirm_percent" type integer using round("auto_confirm_percent" * 100)::integer;
  alter table "better_supabase"."booking_policies" rename column "auto_confirm_percent" to "auto_confirm_bps";
  alter table "better_supabase"."booking_policies" alter column "auto_confirm_bps" set default 10000;
  alter table "better_supabase"."booking_policies" add check ("auto_confirm_bps" between 0 and 10000);
end $$;

-- sla: version 1 to 2. sla_policies.warn_at_percent becomes warn_at_bps, sla_escalations.at_percent becomes at_bps and the `at` of every escalation step becomes `atBps`, all in basis points (10000 is the whole time). The step multiplies each stored percentage by 100, so a step that fired does not fire again.
do $$
declare
  v_check record;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'better_supabase' and table_name = 'sla_policies' and column_name = 'warn_at_percent') then
    return;
  end if;
  for v_check in
    select k.conname from pg_constraint k
    join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any (k.conkey)
    where k.conrelid = '"better_supabase"."sla_policies"'::regclass and k.contype = 'c' and a.attname = 'warn_at_percent'
  loop
    execute format('alter table "better_supabase"."sla_policies" drop constraint %I', v_check.conname);
  end loop;
  alter table "better_supabase"."sla_policies" alter column "warn_at_percent" drop default;
  alter table "better_supabase"."sla_policies" alter column "warn_at_percent" type integer using round("warn_at_percent" * 100)::integer;
  alter table "better_supabase"."sla_policies" rename column "warn_at_percent" to "warn_at_bps";
  alter table "better_supabase"."sla_policies" alter column "warn_at_bps" set default 8000;
  alter table "better_supabase"."sla_policies" add check ("warn_at_bps" between 1 and 9999);
end $$;
do $$
declare
  v_check record;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'better_supabase' and table_name = 'sla_escalations' and column_name = 'at_percent') then
    return;
  end if;
  for v_check in
    select k.conname from pg_constraint k
    join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any (k.conkey)
    where k.conrelid = '"better_supabase"."sla_escalations"'::regclass and k.contype = 'c' and a.attname = 'at_percent'
  loop
    execute format('alter table "better_supabase"."sla_escalations" drop constraint %I', v_check.conname);
  end loop;
  alter table "better_supabase"."sla_escalations" alter column "at_percent" drop default;
  alter table "better_supabase"."sla_escalations" alter column "at_percent" type integer using round("at_percent" * 100)::integer;
  alter table "better_supabase"."sla_escalations" rename column "at_percent" to "at_bps";

end $$;
update "better_supabase"."sla_policies" set "escalations" = (
  select jsonb_agg(case when s.step ? 'at' then (s.step - 'at') || jsonb_build_object('atBps', (s.step ->> 'at')::integer * 100) else s.step end order by s.position)
  from jsonb_array_elements("escalations") with ordinality s (step, position)
)
where exists (select 1 from jsonb_array_elements("escalations") s where s ? 'at');
set constraints all immediate;

-- passes: version 2 to 3. passes.holder_email is stored in lower case and checked; the step lowercases stored emails.
do $$ begin if exists (select 1 from information_schema.columns where table_schema = 'better_supabase' and table_name = 'passes' and column_name = 'holder_email') then update "better_supabase"."passes" set "holder_email" = lower("holder_email") where "holder_email" is not null and "holder_email" is distinct from lower("holder_email");
update "better_supabase"."passes" set "holder_email" = null where "holder_email" is not null and not ("holder_email" = lower("holder_email")); end if; end $$;
set constraints all immediate;

-- billable-time: version 1 to 2. billing_charge_rules.percent numeric(5, 2) becomes threshold_bps integer in basis points (10000 is 100 percent). The step converts each stored percentage and the trigger key of every charge a percentage created, so a threshold that was billed does not bill again.
do $$
declare
  v_check record;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'better_supabase' and table_name = 'billing_charge_rules' and column_name = 'percent') then
    return;
  end if;
  for v_check in
    select k.conname from pg_constraint k
    join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any (k.conkey)
    where k.conrelid = '"better_supabase"."billing_charge_rules"'::regclass and k.contype = 'c' and a.attname = 'percent'
  loop
    execute format('alter table "better_supabase"."billing_charge_rules" drop constraint %I', v_check.conname);
  end loop;
  alter table "better_supabase"."billing_charge_rules" alter column "percent" drop default;
  alter table "better_supabase"."billing_charge_rules" alter column "percent" type integer using round("percent" * 100)::integer;
  alter table "better_supabase"."billing_charge_rules" rename column "percent" to "threshold_bps";
  alter table "better_supabase"."billing_charge_rules" add check ("threshold_bps" between 1 and 10000);
  alter table "better_supabase"."billing_charge_rules" add check ("trigger" <> 'percent' or "threshold_bps" is not null);
end $$;
do $$ begin if to_regprocedure('"better_supabase"."generate_charges"(uuid, text, text, text, numeric, date, text, text, text, bigint, text, uuid)') is not null then update "better_supabase"."billing_charges" set "trigger_key" = regexp_replace("trigger_key", ':[0-9.]+$', '') || ':' || round(substring("trigger_key" from ':([0-9.]+)$')::numeric * 100)::integer::text
where "trigger_key" ~ '^percent:.*:[0-9]+([.][0-9]+)?$';
drop function "better_supabase"."generate_charges"(uuid, text, text, text, numeric, date, text, text, text, bigint, text, uuid); end if; end $$;
set constraints all immediate;

-- sick-leave: version 1 to 2. sick_leave_cases.percent and sick_leave_updates.percent become absence_bps in basis points (10000 is fully sick); the step multiplies each stored percentage by 100. report_sick and update_sick_leave take absence_bps instead of percent.
do $$
declare
  v_check record;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'better_supabase' and table_name = 'sick_leave_cases' and column_name = 'percent') then
    return;
  end if;
  for v_check in
    select k.conname from pg_constraint k
    join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any (k.conkey)
    where k.conrelid = '"better_supabase"."sick_leave_cases"'::regclass and k.contype = 'c' and a.attname = 'percent'
  loop
    execute format('alter table "better_supabase"."sick_leave_cases" drop constraint %I', v_check.conname);
  end loop;
  alter table "better_supabase"."sick_leave_cases" alter column "percent" drop default;
  alter table "better_supabase"."sick_leave_cases" alter column "percent" type integer using round("percent" * 100)::integer;
  alter table "better_supabase"."sick_leave_cases" rename column "percent" to "absence_bps";
  alter table "better_supabase"."sick_leave_cases" alter column "absence_bps" set default 10000;
  alter table "better_supabase"."sick_leave_cases" add check ("absence_bps" between 1 and 10000);
end $$;
do $$
declare
  v_check record;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'better_supabase' and table_name = 'sick_leave_updates' and column_name = 'percent') then
    return;
  end if;
  for v_check in
    select k.conname from pg_constraint k
    join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any (k.conkey)
    where k.conrelid = '"better_supabase"."sick_leave_updates"'::regclass and k.contype = 'c' and a.attname = 'percent'
  loop
    execute format('alter table "better_supabase"."sick_leave_updates" drop constraint %I', v_check.conname);
  end loop;
  alter table "better_supabase"."sick_leave_updates" alter column "percent" drop default;
  alter table "better_supabase"."sick_leave_updates" alter column "percent" type integer using round("percent" * 100)::integer;
  alter table "better_supabase"."sick_leave_updates" rename column "percent" to "absence_bps";
  alter table "better_supabase"."sick_leave_updates" add check ("absence_bps" between 1 and 10000);
end $$;
do $$ begin drop function if exists "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text); exception when dependent_objects_still_exist then null; end $$;

do $$ begin drop function if exists "better_supabase"."report_sick"(uuid, uuid, date, date, integer, text, jsonb); exception when dependent_objects_still_exist then null; end $$;

do $$ begin drop function if exists "better_supabase"."update_sick_leave"(uuid, integer, date, text, date); exception when dependent_objects_still_exist then null; end $$;

