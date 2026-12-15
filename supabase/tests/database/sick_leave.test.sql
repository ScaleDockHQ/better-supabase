-- Sick leave on the fixture's access contract: the member (…00a2) of Acme
-- (…0001) reports oneself sick and recovers, and the admin (…00a1) reads the
-- case.
begin;
select plan(4);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

set local role authenticated;

select set_config('test.case', better_supabase.report_sick('00000000-0000-4000-8000-000000000001', null, '2026-12-14', null, 10000, null) ->> 'id', true);

select throws_ok(
  $$select better_supabase.report_sick('00000000-0000-4000-8000-000000000001', null, '2026-12-15', null, 10000, null)$$,
  null,
  null,
  'a person has one open case'
);
select is(
  better_supabase.update_sick_leave(current_setting('test.case')::uuid, 5000, null, null, '2026-12-16') ->> 'absenceBps',
  '5000',
  'the share of work out changes'
);
select is(
  better_supabase.recover_sick_leave(current_setting('test.case')::uuid, '2026-12-18') ->> 'status',
  'recovered',
  'the case closes on return'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  jsonb_array_length(better_supabase.list_sick_leave('00000000-0000-4000-8000-000000000001', null, null)),
  1,
  'the admin lists the case'
);

select * from finish();
rollback;
