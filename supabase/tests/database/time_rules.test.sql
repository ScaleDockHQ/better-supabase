-- Time rules on the fixture's access contract: the admin (…00a1) of Acme
-- (…0001) saves a profile and unravels logged time as a dry run, and the
-- member (…00a2) can't run it.
begin;
select plan(4);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.profile', better_supabase.save_time_rule_profile(
  '00000000-0000-4000-8000-000000000001', '{"name":"Care","timeZone":"UTC"}'::jsonb,
  '[{"name":"Sunday","hourType":"sunday","multiplierBps":15000,"conditions":{"weekdays":[7]}},{"name":"Regular","hourType":"regular","conditions":{}}]'::jsonb) ->> 'id', true);

select is(
  jsonb_array_length(better_supabase.get_time_rule_profile(current_setting('test.profile')::uuid) -> 'rules'),
  2,
  'the admin saves a profile with two rules'
);
select is(
  better_supabase.unravel_time('00000000-0000-4000-8000-000000000001', current_setting('test.profile')::uuid, '2026-12-14', '2026-12-20', null, true) ->> 'dryRun',
  'true',
  'a dry run saves nothing'
);
select throws_ok(
  $$select better_supabase.unravel_time('00000000-0000-4000-8000-000000000001', current_setting('test.profile')::uuid, '2026-01-01', '2026-12-31', null, true)$$,
  '22023',
  null,
  'a period past 93 days is refused'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

select throws_ok(
  $$select better_supabase.unravel_time('00000000-0000-4000-8000-000000000001', current_setting('test.profile')::uuid, '2026-12-14', '2026-12-20', null, true)$$,
  '42501',
  null,
  'a member can''t unravel time'
);

select * from finish();
rollback;
