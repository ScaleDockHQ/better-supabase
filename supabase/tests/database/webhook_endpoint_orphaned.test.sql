-- An endpoint without an owner gets what a service principal's endpoint gets,
-- so when its owner's account is deleted the endpoint turns off and its queued
-- deliveries are dead-lettered instead of falling open to every event.
begin;
select plan(6);

insert into auth.users (id, email, email_confirmed_at, aud, role, instance_id)
values ('00000000-0000-4000-8000-0000000009e1', 'hook-owner@example.test', now(), 'authenticated', 'authenticated', '00000000-0000-0000-0000-000000000000');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select set_config('bsb.endpoint', better_supabase.create_webhook_endpoint(
  '00000000-0000-4000-8000-000000000001',
  '{"url":"https://orphan.example.com/hook","name":"Orphan","eventTypes":["*"],"createdBy":"00000000-0000-4000-8000-0000000009e1"}'
) ->> 'id', true);

reset role;
insert into better_supabase.webhook_deliveries (endpoint_id, tenant_id, event_type, payload)
values (current_setting('bsb.endpoint')::uuid, '00000000-0000-4000-8000-000000000001', 'test.created', '{}');

delete from auth.users where id = '00000000-0000-4000-8000-0000000009e1';

select is(
  (select created_by from better_supabase.webhook_endpoints where id = current_setting('bsb.endpoint')::uuid),
  null,
  'deleting the owner clears created_by'
);
select is(
  (select enabled from better_supabase.webhook_endpoints where id = current_setting('bsb.endpoint')::uuid),
  false,
  'the ownerless endpoint is turned off'
);
select is(
  (select disabled_reason from better_supabase.webhook_endpoints where id = current_setting('bsb.endpoint')::uuid),
  'owner_removed',
  'with the reason'
);
select is(
  (select status from better_supabase.webhook_deliveries where endpoint_id = current_setting('bsb.endpoint')::uuid),
  'dead',
  'its queued delivery is dead-lettered'
);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select lives_ok(
  $$select better_supabase.publish_webhook_event('test.created', '{}', '00000000-0000-4000-8000-000000000001', 'orphan-1')$$,
  'a new event publishes'
);
select is(
  (select count(*)::integer from better_supabase.webhook_deliveries where endpoint_id = current_setting('bsb.endpoint')::uuid),
  1,
  'a new event no longer reaches it'
);

select * from finish();
rollback;
