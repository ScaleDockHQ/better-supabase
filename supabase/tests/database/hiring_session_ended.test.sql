-- The hiring functions are security definer, so the restrictive
-- bsb_session_active policies don't reach them: they check session_active()
-- themselves and refuse a token whose session was signed out or revoked.
begin;
select plan(3);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('t.job', better_supabase.upsert_job(
  '00000000-0000-4000-8000-000000000001', null, '{"title": "Session engineer"}'
) ->> 'id', true);
select isnt(current_setting('t.job'), null, 'a token without a session claim saves a job');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","session_id":"00000000-0000-4000-8000-00000000dead","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

select throws_ok(
  $$select better_supabase.upsert_job('00000000-0000-4000-8000-000000000001', null, '{"title": "After sign-out"}')$$,
  '42501',
  'This session has ended',
  'a token whose session is gone cannot save a job'
);
select throws_ok(
  format($$select better_supabase.upsert_job('00000000-0000-4000-8000-000000000001', %L, '{"status": "open"}')$$, current_setting('t.job')),
  '42501',
  'This session has ended',
  'a token whose session is gone cannot open a job'
);

select * from finish();
rollback;
