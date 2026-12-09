-- Assignment strategies (BS-I7): fewest open items, a record field, approved
-- leave, working hours and daily caps. Acme (…0001) has the owner …a1 and the
-- member …a2 (supabase/seed.sql). Tickets are work items.
begin;
select plan(12);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

-- a1 holds three open tickets, a2 five, and a2 one finished ticket.
insert into better_supabase.work_items (id, tenant_id, number, identifier, title, state)
select ('00000000-0000-4000-8000-0000000d' || lpad(n::text, 4, '0'))::uuid,
  '00000000-0000-4000-8000-000000000001', 9000 + n, 'LOAD-' || n, 'Ticket ' || n,
  case when n = 9 then 'completed' else 'started' end
from generate_series(1, 9) n;
insert into better_supabase.work_item_assignees (tenant_id, work_item_id, user_id)
select '00000000-0000-4000-8000-000000000001', ('00000000-0000-4000-8000-0000000d' || lpad(n::text, 4, '0'))::uuid,
  case when n <= 3 then '00000000-0000-4000-8000-0000000000a1'::uuid else '00000000-0000-4000-8000-0000000000a2'::uuid end
from generate_series(1, 9) n;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into ids
select 'load', (api.upsert_assignment_queue('00000000-0000-4000-8000-000000000001',
  '{"name":"Tickets by load","subjectType":"work_item","strategy":"load","rank":0}') ->> 'id')::uuid;
select api.set_assignment_members((select id from ids where name = 'load'),
  '[{"userId":"00000000-0000-4000-8000-0000000000a1"},{"userId":"00000000-0000-4000-8000-0000000000a2"}]');

select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'new-1', '{}') ->> 'userId',
  '00000000-0000-4000-8000-0000000000a1',
  'with 3 and 5 open tickets the next ticket goes to the agent with 3'
);
select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'new-2', '{}') ->> 'strategy',
  'load',
  'the pick names the load strategy'
);

-- Approved leave today takes the first agent out.
reset role;
insert into better_supabase.leave_types (id, tenant_id, key, name, unit)
values ('00000000-0000-4000-8000-0000000d8001', '00000000-0000-4000-8000-000000000001', 'strategies-test', 'Strategies test leave', 'days');
insert into better_supabase.leave_requests (id, tenant_id, user_id, type_id, starts_on, ends_on, amount, approved_at)
values ('00000000-0000-4000-8000-0000000d9001', '00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1',
  '00000000-0000-4000-8000-0000000d8001', current_date - 1, current_date + 1, 3, now());
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'new-3', '{}') ->> 'userId',
  '00000000-0000-4000-8000-0000000000a2',
  'an agent on approved leave today is skipped'
);

-- A leave request that is not approved does not count.
reset role;
update better_supabase.leave_requests set approved_at = null where id = '00000000-0000-4000-8000-0000000d9001';
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'new-4', '{}') ->> 'userId',
  '00000000-0000-4000-8000-0000000000a1',
  'a pending leave request does not take an agent out'
);

select throws_ok(
  $$select api.upsert_assignment_queue('00000000-0000-4000-8000-000000000001',
    '{"name":"Persons by load","subjectType":"person","strategy":"load"}')$$,
  '22023',
  null,
  'a load queue needs a record type with open items to count'
);

-- Based on a field: the record names its assignee.
select api.delete_assignment_queue((select id from ids where name = 'load'));
insert into ids
select 'field', (api.upsert_assignment_queue('00000000-0000-4000-8000-000000000001',
  '{"name":"Account manager","subjectType":"work_item","strategy":"field","field":"owner"}') ->> 'id')::uuid;
select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'new-5',
    '{"owner":"00000000-0000-4000-8000-0000000000a2"}') ->> 'userId',
  '00000000-0000-4000-8000-0000000000a2',
  'a field queue picks the user the record names'
);
select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'new-6',
    '{"owner":"00000000-0000-4000-8000-0000000000a3"}'),
  null,
  'a user outside the organization is not picked'
);
select throws_ok(
  $$select api.upsert_assignment_queue('00000000-0000-4000-8000-000000000001',
    '{"name":"No field","subjectType":"work_item","strategy":"field"}')$$,
  '22023',
  null,
  'a field queue names its field'
);

-- Working hours: no day matches, so nobody is available.
select api.delete_assignment_queue((select id from ids where name = 'field'));
insert into ids
select 'hours', (api.upsert_assignment_queue('00000000-0000-4000-8000-000000000001',
  jsonb_build_object('name', 'Office hours', 'subjectType', 'work_item', 'strategy', 'round_robin',
    'hours', jsonb_build_object('start', '00:00', 'end', '23:59',
      'days', jsonb_build_array(((extract(isodow from now() at time zone 'UTC')::int) % 7) + 1)))) ->> 'id')::uuid;
select api.set_assignment_members((select id from ids where name = 'hours'),
  '[{"userId":"00000000-0000-4000-8000-0000000000a1"}]');
select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'new-7', '{}'),
  null,
  'outside the queue''s working days nobody is picked'
);
select throws_ok(
  $$select api.upsert_assignment_queue('00000000-0000-4000-8000-000000000001',
    '{"name":"Bad hours","subjectType":"work_item","hours":{"start":"17:00","end":"09:00"}}')$$,
  '22023',
  null,
  'hours end after they start'
);

-- A daily cap of one: each member takes one record a day.
select api.delete_assignment_queue((select id from ids where name = 'hours'));
insert into ids
select 'capped', (api.upsert_assignment_queue('00000000-0000-4000-8000-000000000001',
  '{"name":"Capped","subjectType":"work_item","strategy":"round_robin","dailyCap":1}') ->> 'id')::uuid;
select api.set_assignment_members((select id from ids where name = 'capped'),
  '[{"userId":"00000000-0000-4000-8000-0000000000a1"},{"userId":"00000000-0000-4000-8000-0000000000a2"}]');
select is(
  array[
    api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'cap-1', '{}') ->> 'userId',
    api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'cap-2', '{}') ->> 'userId'
  ],
  array['00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000a2'],
  'two members take one record each'
);
select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'cap-3', '{}'),
  null,
  'at the daily cap nobody is picked'
);

select * from finish();
rollback;
