-- periods closing (BS-I27): in a closing period only a holder of
-- periods.post_closing still passes period_is_open, lock_period then blocks
-- them too, and a schedule moves ended periods to closing once.
begin;
select plan(9);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.march', (better_supabase.create_period('00000000-0000-4000-8000-000000000001', 'close_test', '2026-03-01', '2026-03-31') ->> 'id'), true);
select set_config('test.april', (better_supabase.create_period('00000000-0000-4000-8000-000000000001', 'close_test', '2026-04-01', '2026-04-30') ->> 'id'), true);

select is(
  better_supabase.start_period_closing(current_setting('test.march')::uuid) ->> 'status',
  'closing',
  'an open period moves to closing'
);
select is(
  better_supabase.start_period_closing(current_setting('test.march')::uuid) ->> 'status',
  'closing',
  'moving a closing period again returns it unchanged'
);
select is(
  better_supabase.period_is_open('00000000-0000-4000-8000-000000000001', 'close_test', '2026-03-15'),
  true,
  'the owner holds periods.post_closing and can still post into a closing period'
);

-- A member without the permission.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
select is(
  better_supabase.period_is_open('00000000-0000-4000-8000-000000000001', 'close_test', '2026-03-15'),
  false,
  'a member without periods.post_closing can''t post into a closing period'
);
select is(
  better_supabase.period_is_open('00000000-0000-4000-8000-000000000001', 'close_test', '2026-04-15'),
  true,
  'an open period stays open to the member'
);

-- Back to the owner: lock stops everyone.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
select is(
  better_supabase.lock_period(current_setting('test.march')::uuid) ->> 'status',
  'locked',
  'a closing period locks'
);
select is(
  better_supabase.period_is_open('00000000-0000-4000-8000-000000000001', 'close_test', '2026-03-15'),
  false,
  'lock_period blocks the post-closing holder too'
);

select is(
  jsonb_array_length(better_supabase.start_ended_periods_closing('00000000-0000-4000-8000-000000000001', '2026-05-01', 'close_test')),
  1,
  'the schedule moves the ended open period to closing and skips the locked one'
);
select is(
  jsonb_array_length(better_supabase.start_ended_periods_closing('00000000-0000-4000-8000-000000000001', '2026-05-01', 'close_test')),
  0,
  'running it again moves nothing'
);

select * from finish();
rollback;
