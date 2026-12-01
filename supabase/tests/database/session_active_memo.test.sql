-- session_active() keeps its answer for the rest of the transaction, keyed on
-- the session and user ids: a second call with the same token reads nothing,
-- and a token for another session or user looks its own session up.
begin;
select plan(12);

insert into auth.sessions (id, user_id, created_at, updated_at, not_after)
values
  ('00000000-0000-4000-8000-0000000006e1', '00000000-0000-4000-8000-0000000000a1', now(), now(), null),
  ('00000000-0000-4000-8000-0000000006e2', '00000000-0000-4000-8000-0000000000a2', now(), now(), null),
  ('00000000-0000-4000-8000-0000000006e3', '00000000-0000-4000-8000-0000000000a1', now(), now(), now() - interval '1 minute');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000006e1"}',
  true
);
set local role authenticated;

select ok(better_supabase.session_active(), 'an active session passes');
select is(
  current_setting('bsb.session_active', true),
  '00000000-0000-4000-8000-0000000006e1:00000000-0000-4000-8000-0000000000a1:t',
  'the answer is kept under the session and user ids'
);

-- End the session behind the caller's back: the kept answer still holds.
reset role;
delete from auth.sessions where id = '00000000-0000-4000-8000-0000000006e1';
set local role authenticated;

select ok(
  better_supabase.session_active(),
  'a second call in the transaction answers from the memo'
);

-- Another session in the same transaction looks itself up.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000006e2"}',
  true
);
select ok(better_supabase.session_active(), 'another active session passes');

-- Back to the first token: the memo now holds the other session, so it reads
-- again and finds its session ended.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000006e1"}',
  true
);
select ok(
  not better_supabase.session_active(),
  'a token whose key is not the kept one reads again'
);
select ok(
  not better_supabase.session_active(),
  'a kept false answers false'
);

-- The same session id under another user never reuses the answer.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000006e2"}',
  true
);
select ok(
  not better_supabase.session_active(),
  'a session of another user fails'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000006e3"}',
  true
);
select ok(not better_supabase.session_active(), 'an expired session fails');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","session_id":"not-a-uuid"}',
  true
);
select ok(not better_supabase.session_active(), 'a malformed session id fails');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated"}',
  true
);
select ok(better_supabase.session_active(), 'a token without a session id passes');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000006e1","act":{"sub":"00000000-0000-4000-8000-0000000000a2"}}',
  true
);
select ok(better_supabase.session_active(), 'a support token passes');

reset role;
update auth.users
set banned_until = now() + interval '1 day'
where id = '00000000-0000-4000-8000-0000000000a2';
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000006e4"}',
  true
);
insert into auth.sessions (id, user_id, created_at, updated_at)
values ('00000000-0000-4000-8000-0000000006e4', '00000000-0000-4000-8000-0000000000a2', now(), now());
set local role authenticated;

select ok(not better_supabase.session_active(), 'a banned user fails');

select * from finish();
rollback;
