-- SLA policies (BS-I4): working-hours clock math across weekends and holiday
-- calendars, criteria that pick a policy, per-priority targets, and a failed
-- flag that stays after the record reaches its target stage. Acme (…0001) has
-- the owner …a1 (supabase/seed.sql). Business hours are the module default:
-- Monday to Friday, 09:00 to 17:00 UTC.
begin;
select plan(17);

insert into public.customers (id, organization_id, name, status) values
  ('00000000-0000-4000-8000-0000000c5101', '00000000-0000-4000-8000-000000000001', 'SLA lead', 'lead'),
  ('00000000-0000-4000-8000-0000000c5102', '00000000-0000-4000-8000-000000000001', 'SLA active', 'active'),
  ('00000000-0000-4000-8000-0000000c5103', '00000000-0000-4000-8000-000000000001', 'SLA late', 'active');
insert into better_supabase.automation_fields (subject_type, field_id, label, type, path, column_type, nullable)
values ('customer', 'status', 'Status', 'select', 'status', 'text', false);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

-- Friday 2027-01-15 16:00, four working hours: one on Friday, three on Monday.
select is(
  api.sla_due_at('2027-01-15 16:00:00+00', 240, true),
  '2027-01-18 12:00:00+00'::timestamptz,
  'a Friday 16:00 ticket with four working hours is due Monday 12:00'
);
select is(
  api.sla_due_at('2027-01-15 16:00:00+00', 240, true, array['2027-01-18']::date[]),
  '2027-01-19 12:00:00+00'::timestamptz,
  'it is due Tuesday 12:00 when Monday is a holiday'
);
select is(
  api.sla_due_at('2027-01-15 16:00:00+00', 240, false, array['2027-01-18']::date[]),
  '2027-01-15 20:00:00+00'::timestamptz,
  'plain minutes ignore hours and holidays'
);

insert into ids
select 'calendar', (api.upsert_sla_calendar('00000000-0000-4000-8000-000000000001', null,
  '{"name":"Test holidays","holidays":[{"on":"2027-01-18","name":"Test day"}]}') ->> 'id')::uuid;
select is(
  jsonb_array_length(api.list_sla_calendars('00000000-0000-4000-8000-000000000001')),
  1,
  'the calendar is listed'
);
select throws_ok(
  $$select api.upsert_sla_calendar('00000000-0000-4000-8000-000000000001', null,
    '{"name":"Bad","holidays":[{"on":"18-01-2027"}]}')$$,
  '22023',
  null,
  'a holiday date must be YYYY-MM-DD'
);
select throws_ok(
  $$select api.upsert_sla_policy('00000000-0000-4000-8000-000000000001', null,
    '{"subjectType":"customer","name":"Bad targets","targets":{"urgent":{"resolutionMinutes":0}}}')$$,
  '22023',
  null,
  'targets are positive minutes'
);
select throws_ok(
  $$select api.upsert_sla_policy('00000000-0000-4000-8000-000000000001', null,
    '{"subjectType":"customer","name":"Bad calendar","resolutionMinutes":60,"calendarId":"00000000-0000-4000-8000-00000000dead"}')$$,
  'P0002',
  null,
  'a policy cannot use another organization''s calendar'
);

-- A policy for leads, and a catch-all with a calendar and an urgent target.
select api.upsert_sla_policy('00000000-0000-4000-8000-000000000001', null,
  '{"subjectType":"customer","name":"Leads","resolutionMinutes":60,
    "criteria":{"id":"root","type":"group","combinator":"and","rules":[
      {"id":"r1","type":"rule","path":["status"],"operator":"is","value":"lead"}]}}');
insert into ids
select 'catchall', (api.upsert_sla_policy('00000000-0000-4000-8000-000000000001', null,
  jsonb_build_object('subjectType', 'customer', 'name', 'Everyone', 'resolutionMinutes', 600,
    'calendarId', (select id from ids where name = 'calendar'),
    'targets', jsonb_build_object('urgent', jsonb_build_object('resolutionMinutes', 30)))) ->> 'id')::uuid;

select throws_ok(
  $$select api.upsert_sla_policy('00000000-0000-4000-8000-000000000001', null,
    '{"subjectType":"customer","name":"Everyone again","resolutionMinutes":5}')$$,
  '23505',
  null,
  'only one policy without criteria covers a type and priority'
);

select api.start_sla_clocks('customer', '00000000-0000-4000-8000-0000000c5101', null);
select api.start_sla_clocks('customer', '00000000-0000-4000-8000-0000000c5102', null);

select is(
  (select c.due_at - c.started_at from better_supabase.sla_clocks c where c.subject_id = '00000000-0000-4000-8000-0000000c5101'),
  interval '60 minutes',
  'a lead record gets the policy whose criteria it meets'
);
select is(
  (select c.policy_id from better_supabase.sla_clocks c where c.subject_id = '00000000-0000-4000-8000-0000000c5102'),
  (select id from ids where name = 'catchall'),
  'a record that meets no criteria gets the catch-all policy'
);

select api.start_sla_clocks('customer', '00000000-0000-4000-8000-0000000c5102', 'urgent');
select is(
  (select c.due_at - c.started_at from better_supabase.sla_clocks c where c.subject_id = '00000000-0000-4000-8000-0000000c5102' and c.metric = 'resolution'),
  interval '30 minutes',
  'the urgent target replaces the policy minutes'
);

-- A clock that passes its due time fails, and keeps failing once met.
reset role;
update better_supabase.sla_clocks set due_at = now() - interval '1 hour'
where subject_id = '00000000-0000-4000-8000-0000000c5101';
select is(better_supabase.check_sla_clocks(), 1, 'the check records the breach');
select is(
  (select count(*)::int from better_supabase.outbox_events where type = 'sla.breached'),
  1,
  'a breach emits sla.breached'
);
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select api.record_sla_event('customer', '00000000-0000-4000-8000-0000000c5101', 'resolved');
select is(
  (select api.sla_clocks_of('customer', '00000000-0000-4000-8000-0000000c5101') -> 0 ->> 'state'),
  'met',
  'the breached clock is met once the record resolves'
);
select is(
  (select (api.sla_clocks_of('customer', '00000000-0000-4000-8000-0000000c5101') -> 0 ->> 'failed')::boolean),
  true,
  'and it stays failed'
);

-- Met late between two checks: failed all the same, with the breach event.
select api.start_sla_clocks('customer', '00000000-0000-4000-8000-0000000c5103', null);
reset role;
update better_supabase.sla_clocks set due_at = now() - interval '1 minute'
where subject_id = '00000000-0000-4000-8000-0000000c5103';
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select api.record_sla_event('customer', '00000000-0000-4000-8000-0000000c5103', 'resolved');
select is(
  (select (api.sla_clocks_of('customer', '00000000-0000-4000-8000-0000000c5103') -> 0 ->> 'failed')::boolean),
  true,
  'a clock met after its due time failed even without a check'
);
reset role;
select is(
  (select count(*)::int from better_supabase.outbox_events where type = 'sla.breached'),
  2,
  'and its breach is emitted once'
);

select * from finish();
rollback;
