-- Public holidays on the fixture's access contract: the admin (…00a1) of Acme
-- (…0001) seeds calendars and edits a day, and the member (…00a2) reads them
-- but can't change them.
begin;
select plan(5);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  (better_supabase.seed_public_holidays('00000000-0000-4000-8000-000000000001', 'DE', null) ->> 'added')::integer > 5,
  true,
  'the admin seeds the national calendar'
);
select is(
  better_supabase.public_holiday_on('00000000-0000-4000-8000-000000000001', '2026-12-25', 'DE', null) ->> 'isHoliday',
  'true',
  'Christmas Day is a holiday in Germany'
);
select throws_ok(
  $$select better_supabase.seed_public_holidays('00000000-0000-4000-8000-000000000001', 'DE', 'ZZ')$$,
  '22023',
  null,
  'a region without built-in days is refused'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

select is(
  jsonb_array_length(better_supabase.list_public_holidays('00000000-0000-4000-8000-000000000001', '2026-12-01', '2026-12-31', 'DE', null)) >= 2,
  true,
  'a member lists the holidays'
);
select throws_ok(
  $$select better_supabase.seed_public_holidays('00000000-0000-4000-8000-000000000001', 'FR', null)$$,
  '42501',
  null,
  'a member can''t seed a calendar'
);

select * from finish();
rollback;
