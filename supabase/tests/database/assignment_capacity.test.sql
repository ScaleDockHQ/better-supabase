-- Assignment by capacity: a member's limit on open items. Acme (…0001) has the
-- owner …a1 and the member …a2 (supabase/seed.sql). Tickets are work items.
begin;
select plan(5);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

-- a1 holds three open tickets, a2 five.
insert into better_supabase.work_items (id, tenant_id, number, identifier, title, state)
select ('00000000-0000-4000-8000-0000000e' || lpad(n::text, 4, '0'))::uuid,
  '00000000-0000-4000-8000-000000000001', 9100 + n, 'CAP-' || n, 'Ticket ' || n, 'started'
from generate_series(1, 8) n;
insert into better_supabase.work_item_assignees (tenant_id, work_item_id, user_id)
select '00000000-0000-4000-8000-000000000001', ('00000000-0000-4000-8000-0000000e' || lpad(n::text, 4, '0'))::uuid,
  case when n <= 3 then '00000000-0000-4000-8000-0000000000a1'::uuid else '00000000-0000-4000-8000-0000000000a2'::uuid end
from generate_series(1, 8) n;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into ids
select 'load', (api.upsert_assignment_queue('00000000-0000-4000-8000-000000000001',
  '{"name":"Tickets by capacity","subjectType":"work_item","strategy":"load"}') ->> 'id')::uuid;

select is(
  api.set_assignment_members((select id from ids where name = 'load'),
    '[{"userId":"00000000-0000-4000-8000-0000000000a1","capacity":4},{"userId":"00000000-0000-4000-8000-0000000000a2","capacity":20}]')
    -> 'members' -> 0 ->> 'capacity',
  '4',
  'a member keeps a capacity'
);
select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'cap-new-1', '{}') ->> 'userId',
  '00000000-0000-4000-8000-0000000000a2',
  'at 3 of 4 and 5 of 20 the ticket goes to the member with the lower share'
);

select api.set_assignment_members((select id from ids where name = 'load'),
  '[{"userId":"00000000-0000-4000-8000-0000000000a1","capacity":3},{"userId":"00000000-0000-4000-8000-0000000000a2","capacity":0}]');
select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'cap-new-2', '{}'),
  null,
  'a member at their capacity and a member with capacity 0 get nothing'
);

select api.set_assignment_members((select id from ids where name = 'load'),
  '[{"userId":"00000000-0000-4000-8000-0000000000a1","capacity":3},{"userId":"00000000-0000-4000-8000-0000000000a2"}]');
select is(
  api.assign_subject('00000000-0000-4000-8000-000000000001', 'work_item', 'cap-new-3', '{}') ->> 'userId',
  '00000000-0000-4000-8000-0000000000a2',
  'a member without a capacity has no limit'
);

select throws_ok(
  $$select api.set_assignment_members((select id from ids where name = 'load'),
    '[{"userId":"00000000-0000-4000-8000-0000000000a1","capacity":-1}]')$$,
  '22023',
  null,
  'a capacity is at least 0'
);

select * from finish();
rollback;
