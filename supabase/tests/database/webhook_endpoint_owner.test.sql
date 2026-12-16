-- An endpoint gets the events its owner may read, and its owner is whoever last
-- pointed it: a member who changes the URL, the event types or the record tables
-- becomes the owner, the deliveries queued for the old owner are dead-lettered
-- and cannot be redelivered, and a rename keeps the owner. A delivery's payload
-- goes only to a caller who holds the permission the event was published with.
-- …00a1 owns Acme (…0001) and …00a2 is a member (supabase/seed.sql); the
-- member gets webhooks.read and webhooks.manage here, and only the owner gets
-- hooks_test.secret.
begin;
select plan(15);

insert into better_supabase.permissions (key)
values ('webhooks.read'), ('webhooks.manage'), ('hooks_test.secret')
on conflict do nothing;
insert into better_supabase.role_permissions (role_id, permission_id)
select r.id, p.id from better_supabase.roles r, better_supabase.permissions p
where (r.key = 'member' and p.key in ('webhooks.read', 'webhooks.manage'))
  or (r.key = 'owner' and p.key = 'hooks_test.secret')
on conflict do nothing;

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select set_config('bsb.endpoint', better_supabase.create_webhook_endpoint(
  '00000000-0000-4000-8000-000000000001',
  '{"url":"https://admin.example.com/hook","name":"Admin","eventTypes":["secret.created"],"createdBy":"00000000-0000-4000-8000-0000000000a1"}'
) ->> 'id', true);

select is(
  better_supabase.publish_webhook_event('secret.created', '{"secret":"s1"}',
    '00000000-0000-4000-8000-000000000001', null, null, 'hooks_test.secret'),
  1,
  'the owner may read the event, so it is queued'
);
select set_config('bsb.delivery', (
  select id::text from better_supabase.webhook_deliveries
  where endpoint_id = current_setting('bsb.endpoint')::uuid
), true);
select is(
  (select read_permission from better_supabase.webhook_deliveries where id = current_setting('bsb.delivery')::uuid),
  'hooks_test.secret',
  'the delivery keeps the permission the event was published with'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  (select status from better_supabase.webhook_deliveries where id = current_setting('bsb.delivery')::uuid),
  'pending',
  'a member with the read permission reads the delivery status'
);
select throws_ok(
  $$select payload from better_supabase.webhook_deliveries$$,
  '42501',
  null,
  'a member cannot select the payload column'
);
select is(
  better_supabase.get_webhook_delivery(current_setting('bsb.delivery')::uuid) ? 'payload',
  false,
  'get_webhook_delivery leaves the payload out for a member without the event permission'
);
select is(
  better_supabase.get_webhook_delivery(current_setting('bsb.delivery')::uuid) ->> 'status',
  'pending',
  'get_webhook_delivery still returns the metadata'
);

select is(
  better_supabase.update_webhook_endpoint(current_setting('bsb.endpoint')::uuid, '{"name":"Renamed"}') ->> 'createdBy',
  '00000000-0000-4000-8000-0000000000a1',
  'a rename keeps the owner'
);

update better_supabase.webhook_endpoints
set url = 'https://member.example.com/hook'
where id = current_setting('bsb.endpoint')::uuid;

reset role;
select is(
  (select created_by::text from better_supabase.webhook_endpoints where id = current_setting('bsb.endpoint')::uuid),
  '00000000-0000-4000-8000-0000000000a2',
  'a member who repoints the endpoint through the table becomes its owner'
);
select isnt(
  (select owner_changed_at from better_supabase.webhook_endpoints where id = current_setting('bsb.endpoint')::uuid),
  null,
  'the endpoint records when the owner changed'
);
select is(
  (select status from better_supabase.webhook_deliveries where id = current_setting('bsb.delivery')::uuid),
  'dead',
  'the delivery queued for the old owner is dead-lettered'
);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(
  better_supabase.publish_webhook_event('secret.created', '{"secret":"s2"}',
    '00000000-0000-4000-8000-000000000001', null, null, 'hooks_test.secret'),
  0,
  'the new owner may not read the event, so nothing is queued'
);
select throws_ok(
  format('select better_supabase.redeliver_webhook(%L)', current_setting('bsb.delivery')),
  'PT409',
  null,
  'a delivery from before the owner change cannot be redelivered'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select is(
  better_supabase.update_webhook_endpoint(current_setting('bsb.endpoint')::uuid,
    '{"enabled":false}') ->> 'createdBy',
  '00000000-0000-4000-8000-0000000000a2',
  'turning an endpoint off keeps the owner'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select is(
  better_supabase.get_webhook_delivery(current_setting('bsb.delivery')::uuid) -> 'payload',
  '{"secret":"s1"}'::jsonb,
  'a caller with the event permission reads the payload'
);
select is(
  better_supabase.update_webhook_endpoint(current_setting('bsb.endpoint')::uuid,
    '{"enabled":true}') ->> 'createdBy',
  '00000000-0000-4000-8000-0000000000a1',
  'turning an endpoint back on makes the caller its owner'
);

select * from finish();
rollback;
