-- The expenses functions run as their owner and skip the restrictive
-- bsb_session_active policy, so each checks session_active() itself: a token
-- whose session was signed out reads and writes nothing.
begin;
select plan(4);

insert into auth.sessions (id, user_id, created_at, updated_at, not_after)
values
  ('00000000-0000-4000-8000-0000000007e1', '00000000-0000-4000-8000-0000000000a2', now(), now(), null),
  ('00000000-0000-4000-8000-0000000007e2', '00000000-0000-4000-8000-0000000000a2', now(), now(), now() - interval '1 minute');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000007e1","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select lives_ok(
  $$select better_supabase.list_expense_categories('00000000-0000-4000-8000-000000000001')$$,
  'a live session lists the categories'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000007e2","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
select throws_ok(
  $$select better_supabase.list_expense_categories('00000000-0000-4000-8000-000000000001')$$,
  '28000',
  'This session has ended',
  'an ended session lists nothing'
);
select throws_ok(
  $$select better_supabase.create_expense_report('00000000-0000-4000-8000-000000000001', 'After sign-out', 'EUR')$$,
  '28000',
  'This session has ended',
  'an ended session files no report'
);
select throws_ok(
  $$select better_supabase.expense_report_state(gen_random_uuid())$$,
  '28000',
  'This session has ended',
  'an ended session reads no report state'
);

select * from finish();
rollback;
