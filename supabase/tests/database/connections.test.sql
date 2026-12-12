-- The connections module on the fixture's access contract: the service stores
-- a Google connection for Acme (…0001), claims a calendar sync, fails it once
-- and records two mappings. The owner (…00a1) sees and resets the sync, a
-- member of Globex (…00a3) sees nothing, and the owner deletes the connection.
begin;
select plan(11);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select set_config('test.connection', better_supabase.upsert_connection(
  '00000000-0000-4000-8000-000000000001', 'google', 'acme@example.com',
  '{"scopes":["calendar.readonly"],"credentialRef":{"provider":"vault","id":"google-acme"}}'::jsonb
) ->> 'id', true);
select set_config('test.sync', better_supabase.claim_connection_sync(
  current_setting('test.connection')::uuid, 'calendar:primary', 'calendar', 'primary'
) ->> 'id', true);

select is(
  (select claim is not null from better_supabase.connection_syncs where id = current_setting('test.sync')::uuid),
  true,
  'the service claims the first calendar sync'
);
select is(
  better_supabase.claim_connection_sync(current_setting('test.connection')::uuid, 'calendar:primary'),
  null,
  'a second claim waits for the lease'
);
select is(
  better_supabase.fail_connection_sync(
    current_setting('test.sync')::uuid,
    (select claim from better_supabase.connection_syncs where id = current_setting('test.sync')::uuid),
    'provider timeout'
  ) ->> 'failures',
  '1',
  'a failed run counts one failure'
);
select is(
  jsonb_array_length(better_supabase.upsert_connection_mappings(
    current_setting('test.connection')::uuid, 'calendar:primary',
    '[{"externalId":"evt-1","subjectType":"calendar_event","subjectId":"one","etag":"a"},{"externalId":"evt-2","subjectType":"calendar_event","subjectId":"two","etag":"a"}]'::jsonb
  )),
  2,
  'two new mappings come back as changes'
);
select is(
  jsonb_array_length(better_supabase.upsert_connection_mappings(
    current_setting('test.connection')::uuid, 'calendar:primary',
    '[{"externalId":"evt-1","subjectType":"calendar_event","subjectId":"one","etag":"a"}]'::jsonb
  )),
  0,
  'an unchanged etag is not a change'
);
reset role;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
set local role authenticated;
select is(
  better_supabase.get_connection(current_setting('test.connection')::uuid),
  null,
  'a member of another organization cannot see the connection'
);
select is(
  (select count(*)::int from better_supabase.connection_mappings),
  0,
  'nor its mappings'
);
reset role;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select is(
  jsonb_array_length(better_supabase.list_connections('00000000-0000-4000-8000-000000000001')),
  1,
  'the owner lists the connection'
);
select is(
  better_supabase.reset_connection_sync(current_setting('test.sync')::uuid, true),
  true,
  'the owner resets the failing sync'
);
select is(
  better_supabase.delete_connection(current_setting('test.connection')::uuid) ->> 'id',
  current_setting('test.connection'),
  'the owner deletes the connection'
);
select is(
  (select count(*)::int from better_supabase.connection_syncs),
  0,
  'the sync state goes with it'
);
reset role;

select * from finish();
rollback;
