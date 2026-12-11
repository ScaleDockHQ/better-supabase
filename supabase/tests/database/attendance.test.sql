-- Attendance on the fixture's access contract: the member (…00a2) of Acme
-- (…0001) clocks in and out, can't clock in twice, and can't correct a record;
-- the admin (…00a1) corrects it.
begin;
select plan(5);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

set local role authenticated;

select set_config('test.record', better_supabase.clock_in('00000000-0000-4000-8000-000000000001', null, '2026-12-14 08:00+00', 'web', null, null) ->> 'id', true);

select throws_ok(
  $$select better_supabase.clock_in('00000000-0000-4000-8000-000000000001', null, '2026-12-14 08:30+00', 'web', null, null)$$,
  null,
  null,
  'a second clock in is refused while one is open'
);
select is(
  better_supabase.clock_out('00000000-0000-4000-8000-000000000001', null, '2026-12-14 16:30+00', 1800) ->> 'workedSeconds',
  '25200',
  'clocking out takes the break off'
);
select throws_ok(
  $$select better_supabase.correct_attendance(current_setting('test.record')::uuid, '2026-12-14 08:00+00', '2026-12-14 17:00+00', 0, 'late')$$,
  '42501',
  null,
  'a member can''t correct a record'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  better_supabase.correct_attendance(current_setting('test.record')::uuid, '2026-12-14 08:00+00', '2026-12-14 17:00+00', 0, 'late') ->> 'correctionReason',
  'late',
  'the admin corrects it and the reason stays'
);
select is(
  jsonb_array_length(better_supabase.attendance_summary('00000000-0000-4000-8000-000000000001', '2026-12-01', '2026-12-31', null, 'UTC', null, null)),
  1,
  'the summary has one day'
);

select * from finish();
rollback;
