-- webhooks.options.endpointFields: an endpoint keeps the record tables it
-- listens to, and only the service role may name the creator of an endpoint
-- it creates. The owner is …00a1 in Acme (…0001); supabase/seed.sql.
begin;
select plan(7);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select set_config('bsb.endpoint', better_supabase.create_webhook_endpoint(
  '00000000-0000-4000-8000-000000000001',
  '{"url":"https://example.com/hook","name":"Records","eventTypes":["record.changed"],"recordTables":["public.customers"],"createdBy":"00000000-0000-4000-8000-0000000000a1"}'
) ->> 'id', true);

select is(
  (select record_tables from better_supabase.webhook_endpoints where id = current_setting('bsb.endpoint')::uuid),
  array['public.customers'],
  'create stores the record tables'
);
select is(
  (select created_by::text from better_supabase.webhook_endpoints where id = current_setting('bsb.endpoint')::uuid),
  '00000000-0000-4000-8000-0000000000a1',
  'the service role names the creator'
);
select is(
  better_supabase.update_webhook_endpoint(current_setting('bsb.endpoint')::uuid,
    '{"recordTables":["public.customers","public.notes"]}') -> 'recordTables',
  '["public.customers", "public.notes"]'::jsonb,
  'update changes the record tables and reads them back'
);
select throws_ok(
  $$select better_supabase.create_webhook_endpoint('00000000-0000-4000-8000-000000000001',
    '{"url":"https://example.com/hook","name":"Bad","createdBy":"someone"}')$$,
  '22023',
  null,
  'a creator that is not a uuid is refused'
);
select throws_ok(
  $$select better_supabase.update_webhook_endpoint(current_setting('bsb.endpoint')::uuid,
    '{"createdBy":"00000000-0000-4000-8000-0000000000a1"}')$$,
  '22023',
  null,
  'update never changes the creator'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.create_webhook_endpoint('00000000-0000-4000-8000-000000000001',
    '{"url":"https://example.com/hook","name":"Mine","createdBy":"00000000-0000-4000-8000-0000000000a2"}')$$,
  '22023',
  null,
  'a member cannot name another creator'
);
select is(
  better_supabase.create_webhook_endpoint('00000000-0000-4000-8000-000000000001',
    '{"url":"https://example.com/hook","name":"Mine"}') ->> 'createdBy',
  '00000000-0000-4000-8000-0000000000a1',
  'a member is recorded as the creator'
);

select * from finish();
rollback;
