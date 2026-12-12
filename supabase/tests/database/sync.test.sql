-- Sync: connections are visible and writable only with sync.manage, records
-- are queued with sync.request, and a write with a stale expectedVersion
-- fails. Acme (…0001) has the owner …a1 and the member …a2; Globex (…0002)
-- has the owner …a3 (supabase/seed.sql). Claiming and retries are covered by
-- the PGlite tests in packages/better-supabase/tests/sql/modules.
begin;
select plan(13);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select throws_ok(
  $$select api.connect_sync('00000000-0000-4000-8000-000000000001', 'xero')$$,
  '42501',
  null,
  'a member without sync.manage cannot connect a system'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

insert into ids
select 'c', (api.connect_sync('00000000-0000-4000-8000-000000000001', 'xero', 'default', '{"vault":"xero-acme"}') ->> 'id')::uuid;

select is(
  api.get_sync_connection((select id from ids where name = 'c')) ->> 'status',
  'active',
  'the owner connects a system with a credential and it is active'
);
select is(
  jsonb_array_length(api.list_sync_connections('00000000-0000-4000-8000-000000000001')),
  1,
  'the owner lists the connection'
);
select throws_ok(
  $$select api.connect_sync('00000000-0000-4000-8000-000000000001', 'xero', 'default', null, '{}', '{}', '{}', false, '2000-01-01 00:00+00')$$,
  'BS409',
  'the connection changed since it was read',
  'connecting again with a stale expectedVersion fails with STALE_WRITE'
);
select throws_ok(
  $$select api.set_sync_connection_status((select id from ids where name = 'c'), 'paused', '2000-01-01 00:00+00')$$,
  'BS409',
  'the connection changed since it was read',
  'a status change with a stale expectedVersion fails with STALE_WRITE'
);
select is(
  api.set_sync_connection_status(
    (select id from ids where name = 'c'),
    'paused',
    (select updated_at from better_supabase.sync_connections where id = (select id from ids where name = 'c'))
  ) ->> 'status',
  'paused',
  'a status change with the current expectedVersion pauses the connection'
);
select is(
  api.request_sync('00000000-0000-4000-8000-000000000001', (select id from ids where name = 'c'), 'invoice', 'inv-1', 'h1') ->> 'status',
  'pending',
  'the owner queues a record for sync'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select is(
  jsonb_array_length(api.list_sync_connections('00000000-0000-4000-8000-000000000001')),
  0,
  'a member without sync.manage does not see the connection'
);
select is(
  api.get_sync_connection((select id from ids where name = 'c')),
  null,
  'a member without sync.manage cannot read the connection by id'
);
select throws_ok(
  $$select api.request_sync('00000000-0000-4000-8000-000000000001', (select id from ids where name = 'c'), 'invoice', 'inv-2', 'h2')$$,
  '42501',
  null,
  'a member without sync.request cannot queue a record'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}', true);
set local role authenticated;

select is(
  jsonb_array_length(api.list_sync_connections('00000000-0000-4000-8000-000000000001')),
  0,
  'another organization does not see the connection'
);
select throws_ok(
  $$select api.set_sync_connection_status((select id from ids where name = 'c'), 'disabled')$$,
  'P0002',
  null,
  'another organization''s connection answers as a missing one on a status change'
);
select throws_ok(
  $$select api.delete_sync_connection((select id from ids where name = 'c'))$$,
  'P0002',
  null,
  'another organization''s connection answers as a missing one on delete'
);
reset role;

select * from finish();
rollback;
