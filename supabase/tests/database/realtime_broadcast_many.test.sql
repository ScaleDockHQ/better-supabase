-- better_supabase.broadcast_many: one statement stores a batch of broadcasts
-- through realtime.send, checks every message's shape first, and only the
-- service role may call it. realtime.send adds an id to a payload without one.
begin;
select plan(8);

set local role service_role;

select is(
  better_supabase.broadcast_many(jsonb_build_array(
    jsonb_build_object('topic', 'bulk:test:a', 'event', 'created', 'payload', jsonb_build_object('n', 1)),
    jsonb_build_object('topic', 'bulk:test:b', 'event', 'created', 'payload', jsonb_build_object('n', 2), 'private', false),
    jsonb_build_object('topic', 'bulk:test:c', 'event', 'created')
  )),
  3,
  'returns how many messages it sent'
);

reset role;

select results_eq(
  $$select topic, event, private, payload - 'event' - 'id' from realtime.messages where topic like 'bulk:test:%' order by topic$$,
  $$values
    ('bulk:test:a'::text, 'created'::text, true, '{"n": 1}'::jsonb),
    ('bulk:test:b', 'created', false, '{"n": 2}'::jsonb),
    ('bulk:test:c', 'created', true, '{}'::jsonb)$$,
  'stores each message with its topic, event, privacy and payload'
);

select is(
  better_supabase.broadcast_many('[]'::jsonb),
  0,
  'an empty batch sends nothing'
);

select throws_ok(
  $$select better_supabase.broadcast_many('{"topic": "bulk:test:x"}'::jsonb)$$,
  '22023',
  'better_supabase.broadcast_many() takes a jsonb array of messages',
  'refuses anything but an array'
);

select throws_ok(
  $$select better_supabase.broadcast_many('[{"topic": "bulk:test:x", "event": "e"}, {"topic": "bulk:test:y"}]'::jsonb)$$,
  '22023',
  'better_supabase.broadcast_many() needs a topic and an event on every message',
  'refuses a message without an event'
);

select is(
  (select count(*)::int from realtime.messages where topic in ('bulk:test:x', 'bulk:test:y')),
  0,
  'a refused batch sends none of its messages'
);

select ok(
  not has_function_privilege('authenticated', 'better_supabase.broadcast_many(jsonb)', 'execute'),
  'signed-in users can not call it'
);

select ok(
  not has_function_privilege('anon', 'better_supabase.broadcast_many(jsonb)', 'execute'),
  'anonymous callers can not call it'
);

select * from finish();
rollback;
