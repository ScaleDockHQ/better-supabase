-- Campaigns: the per-organization suppression list and who may change it.
-- Acme (…0001) has the owner …a1 and the member …a2; Globex (…0002) has the
-- owner …a3 (supabase/seed.sql). Sending, claiming and attribution are covered
-- by the PGlite tests in packages/better-supabase/tests/sql/modules.
begin;
select plan(8);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select throws_ok(
  $$select api.add_campaign_suppression('00000000-0000-4000-8000-000000000001', 'a@example.com')$$,
  '42501',
  null,
  'a member without campaigns.manage cannot suppress an address'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

insert into ids
select 'a', (api.add_campaign_suppression('00000000-0000-4000-8000-000000000001', 'A@Example.com', 'email', 'manual') ->> 'id')::uuid;

select is(
  (select address from better_supabase.campaign_suppressions where id = (select id from ids where name = 'a')),
  'a@example.com',
  'an address is stored in lower case'
);
select is(
  (api.add_campaign_suppression('00000000-0000-4000-8000-000000000001', 'a@example.com', 'email', 'manual') ->> 'id')::uuid,
  (select id from ids where name = 'a'),
  'suppressing the same address twice keeps one row'
);
select is(
  jsonb_array_length(api.list_campaign_suppressions('00000000-0000-4000-8000-000000000001')),
  1,
  'the owner lists the suppressions'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}', true);
set local role authenticated;

select throws_ok(
  $$select api.list_campaign_suppressions('00000000-0000-4000-8000-000000000001')$$,
  '42501',
  null,
  'another organization cannot list them'
);
select throws_ok(
  $$select api.remove_campaign_suppression((select id from ids where name = 'a'))$$,
  '42501',
  null,
  'another organization cannot remove a suppression'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select is(
  api.remove_campaign_suppression((select id from ids where name = 'a')),
  true,
  'the owner removes a suppression'
);

-- Still the signed-in owner: only the service role claims batches.
select throws_ok(
  $$select better_supabase.claim_campaign_batch(null, 10)$$,
  '42501',
  null,
  'claiming a batch is for the service role only'
);
reset role;

select * from finish();
rollback;
