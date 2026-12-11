-- Telephony: phone numbers, the call log and who may change them. Acme (…0001)
-- has the owner …a1 and the member …a2; Globex (…0002) has the owner …a3
-- (supabase/seed.sql). Webhook linking is covered by the PGlite tests in
-- packages/better-supabase/tests/sql/modules.
begin;
select plan(8);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select throws_ok(
  $$select api.upsert_phone_number('00000000-0000-4000-8000-000000000001',
    '{"e164":"+14155550100","provider":"twilio"}')$$,
  '42501',
  null,
  'a member without telephony.manage cannot register a number'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

insert into ids
select 'n', (api.upsert_phone_number('00000000-0000-4000-8000-000000000001',
  '{"e164":"+14155550100","provider":"twilio","label":"Support"}') ->> 'id')::uuid;

select is(
  jsonb_array_length(api.list_phone_numbers('00000000-0000-4000-8000-000000000001')),
  1,
  'the owner lists the registered number'
);
select throws_ok(
  $$select api.upsert_phone_number('00000000-0000-4000-8000-000000000001',
    '{"e164":"0123","provider":"twilio"}')$$,
  '22023',
  null,
  'a number that is not E.164 is refused'
);
select is(
  api.log_call('00000000-0000-4000-8000-000000000001',
    '{"direction":"out","status":"completed","from":"+14155550100","to":"+14155550199","note":"Follow up"}') ->> 'direction',
  'out',
  'the owner logs a call by hand'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}', true);
set local role authenticated;

select throws_ok(
  $$select api.list_phone_numbers('00000000-0000-4000-8000-000000000001')$$,
  '42501',
  null,
  'another organization cannot list the numbers'
);
select throws_ok(
  $$select api.delete_phone_number((select id from ids where name = 'n'))$$,
  '42501',
  null,
  'another organization cannot delete a number'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  api.record_call(null, '{"provider":"twilio","providerCallId":"CA1","direction":"in","status":"ringing",
    "from":"+14155550111","to":"+14155550100"}') ->> 'organizationId',
  '00000000-0000-4000-8000-000000000001',
  'a webhook call finds its organization by the number it dialed'
);
select is(
  (api.record_call(null, '{"provider":"twilio","providerCallId":"CA1","direction":"in","status":"completed",
    "from":"+14155550111","to":"+14155550100"}') ->> 'status'),
  'completed',
  'the same provider call updates one row'
);

select * from finish();
rollback;
