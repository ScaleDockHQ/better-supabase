-- offboard_with_work (ADR 1235): people.offboard as one function. The owner
-- (…a1) of Acme (…0001) offboards an employee of the member (…a2). The
-- function ends the employment, cancels the active enrollment and releases the
-- upcoming assigned shift; a shift outside the window or in another
-- organization stays.
begin;
-- The file runs in a fresh organization made here instead of Acme, so the
-- rows other seeds add to Acme (supabase/seeds/*.sql) never change what it
-- reads. As in Acme, the admin (…a1) owns it on the pro plan and …a2 is a member.
insert into public.organizations (id, name, slug)
values ('00000000-0000-4000-8000-000000f10001', 'Acme', 'acme-pgtap');
insert into public.memberships (organization_id, user_id, role)
select '00000000-0000-4000-8000-000000f10001', m.user_id, r.id
from (values ('00000000-0000-4000-8000-0000000000a1'::uuid, 'owner'),
             ('00000000-0000-4000-8000-0000000000a2'::uuid, 'member')) m (user_id, role)
join better_supabase.roles r on r.key = m.role;
insert into public.subscriptions (organization_id, plan_key, status, current_period_end)
values ('00000000-0000-4000-8000-000000f10001', 'pro', 'active', now() + interval '18 days');
select plan(9);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated;

-- The library seed has no employees and the example seed has one for the
-- member, so the member gets one here only when it has none.
with existing as (
  select id from better_supabase.employees
  where tenant_id = '00000000-0000-4000-8000-000000f10001' and user_id = '00000000-0000-4000-8000-0000000000a2'
), created as (
  insert into better_supabase.employees (tenant_id, user_id, name, status)
  select '00000000-0000-4000-8000-000000f10001', '00000000-0000-4000-8000-0000000000a2', 'Leaver', 'active'
  where not exists (select 1 from existing)
  returning id
)
insert into ids select 'emp', id from existing union all select 'emp', id from created;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000f10001"}}',
  true
);
set local role authenticated;

select better_supabase.upsert_enrollment_program(
  '00000000-0000-4000-8000-000000f10001',
  '{"key":"leaver-setup","name":"Leaver setup","subjectTypes":["employee"],"steps":[{"id":"kickoff"}]}');
insert into ids values ('enrollment', (better_supabase.enroll(
  '00000000-0000-4000-8000-000000f10001', 'leaver-setup', 'employee',
  (select id::text from ids where name = 'emp')) ->> 'id')::uuid);

insert into ids values ('soon', (better_supabase.upsert_shift('00000000-0000-4000-8000-000000f10001',
  ((current_date + 3) + time '06:00') at time zone 'UTC',
  ((current_date + 3) + time '14:00') at time zone 'UTC') ->> 'id')::uuid);
insert into ids values ('later', (better_supabase.upsert_shift('00000000-0000-4000-8000-000000f10001',
  ((current_date + 60) + time '06:00') at time zone 'UTC',
  ((current_date + 60) + time '14:00') at time zone 'UTC') ->> 'id')::uuid);
insert into ids values ('soon_assignment', (better_supabase.assign_shift(
  (select id from ids where name = 'soon'), '00000000-0000-4000-8000-0000000000a2') ->> 'id')::uuid);
insert into ids values ('later_assignment', (better_supabase.assign_shift(
  (select id from ids where name = 'later'), '00000000-0000-4000-8000-0000000000a2') ->> 'id')::uuid);

-- The member also works a shift in Acme (…0001) inside the window; offboarding
-- them from this organization leaves it.
insert into ids values ('elsewhere', (better_supabase.upsert_shift('00000000-0000-4000-8000-000000000001',
  ((current_date + 3) + time '06:00') at time zone 'UTC',
  ((current_date + 3) + time '14:00') at time zone 'UTC') ->> 'id')::uuid);
insert into ids values ('elsewhere_assignment', (better_supabase.assign_shift(
  (select id from ids where name = 'elsewhere'), '00000000-0000-4000-8000-0000000000a2') ->> 'id')::uuid);

select set_config(
  'test.result',
  better_supabase.offboard_with_work((select id from ids where name = 'emp'), null, 'moved')::text,
  true);

select is(current_setting('test.result')::jsonb #>> '{employee,status}', 'offboarded', 'the employee is offboarded');
select is((current_setting('test.result')::jsonb ->> 'enrollments')::int, 1, 'one enrollment ended');
select is((current_setting('test.result')::jsonb ->> 'assignments')::int, 1, 'one assignment released');
select is(
  (select status from better_supabase.enrollments where id = (select id from ids where name = 'enrollment')),
  'cancelled', 'the enrollment is cancelled');
select is(
  (select status from better_supabase.shift_assignments where id = (select id from ids where name = 'soon_assignment')),
  'released', 'the shift inside the window is released');
select is(
  (select status from better_supabase.shift_assignments where id = (select id from ids where name = 'later_assignment')),
  'assigned', 'the shift outside the window stays');
select is(
  (select status from better_supabase.shift_assignments where id = (select id from ids where name = 'elsewhere_assignment')),
  'assigned', 'a shift in another organization stays');
select is(
  (better_supabase.offboard_with_work((select id from ids where name = 'emp'), null, 'moved') ->> 'enrollments')::int,
  0, 'running it again ends nothing more');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000f10001"}}',
  true);
select throws_ok(
  $$select better_supabase.offboard_with_work((select id from ids where name = 'emp'), null, null)$$,
  'P0002', null, 'a member can''t offboard');

select * from finish();
rollback;
