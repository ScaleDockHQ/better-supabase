-- What a chat keeps for the prompt cache: the summary of its older messages,
-- which only the server sets, and the native form of an answer, which comes
-- back with the bytes it was saved with. Acme (…0001) has the owner …a1
-- (supabase/seed.sql).
begin;
select plan(24);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

-- Acme owner.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into ids
select 'chat', (api.create_ai_chat(
  '00000000-0000-4000-8000-000000000001',
  '{"title":"Long","visibility":"private"}'
) ->> 'id')::uuid;

select api.append_ai_user_message(
  (select id from ids where name = 'chat'),
  '{"id":"u1","role":"user","parts":[{"type":"text","text":"hi"}]}'
);

select throws_ok(
  format($$select api.set_ai_chat_summary(%L, 'Mine', 'u1')$$, (select id from ids where name = 'chat')),
  '42501',
  null,
  'the owner cannot set the summary'
);

select throws_ok(
  format($$select better_supabase.set_ai_chat_summary(%L, 'Mine', 'u1')$$, (select id from ids where name = 'chat')),
  '42501',
  null,
  'nor past the api schema'
);

select throws_ok(
  format(
    $$select api.upsert_ai_assistant_message(%L, '{"id":"a0","role":"assistant","parts":[]}', 'u1')$$,
    (select id from ids where name = 'chat')
  ),
  '42501',
  null,
  'nor save an answer'
);

reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;

select throws_ok(
  format($$select api.set_ai_chat_summary(%L, 'Mine', 'u1')$$, (select id from ids where name = 'chat')),
  '42501',
  null,
  'anon cannot set the summary'
);

reset role;

select is(
  array(
    select r || ':' || f from unnest(array['anon', 'authenticated']) r,
      unnest(array[
        'better_supabase.set_ai_chat_summary(uuid, text, text)',
        'api.set_ai_chat_summary(uuid, text, text)'
      ]) f
    where has_function_privilege(r, f, 'execute')
  ),
  '{}'::text[],
  'anon and authenticated may execute neither function'
);

-- The server.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  api.set_ai_chat_summary((select id from ids where name = 'chat'), 'They said hi.', 'u1'),
  true,
  'the service role sets the summary'
);

select is(
  (select jsonb_build_object('summary', c -> 'summary', 'through', c -> 'summary_through_id')
    from api.get_ai_chat((select id from ids where name = 'chat')) c),
  '{"summary":"They said hi.","through":"u1"}'::jsonb,
  'the chat carries it with the message it reaches'
);

select throws_ok(
  format($$select api.set_ai_chat_summary(%L, 'Other', 'nope')$$, (select id from ids where name = 'chat')),
  'P0002',
  'No message nope',
  'a summary ends at a message of the chat'
);

select throws_ok(
  format($$select api.set_ai_chat_summary(%L, 'Other', null)$$, (select id from ids where name = 'chat')),
  'P0002',
  null,
  'and names that message'
);

select throws_ok(
  format($$select api.set_ai_chat_summary(%L, 'Other', 'u1')$$, gen_random_uuid()),
  'P0002',
  null,
  'a summary belongs to a chat that exists'
);

select is(
  api.set_ai_chat_summary((select id from ids where name = 'chat'), repeat('s', 100000), 'u1'),
  true,
  'a summary of 100000 characters fits'
);

select throws_ok(
  format($$select api.set_ai_chat_summary(%L, repeat('s', 100001), 'u1')$$, (select id from ids where name = 'chat')),
  '23514',
  null,
  'one character more does not'
);

select is(
  (select length(c ->> 'summary') from api.get_ai_chat((select id from ids where name = 'chat')) c),
  100000,
  'and leaves the stored summary as it was'
);

select is(
  api.set_ai_chat_summary((select id from ids where name = 'chat'), null, null),
  true,
  'a null summary clears it'
);

select is(
  (select jsonb_build_object('summary', c -> 'summary', 'through', c -> 'summary_through_id')
    from api.get_ai_chat((select id from ids where name = 'chat')) c),
  '{"summary":null,"through":null}'::jsonb,
  'with the message it reached'
);

select is(
  api.set_ai_chat_summary((select id from ids where name = 'chat'), '', null),
  false,
  'clearing a chat without a summary changes nothing'
);

-- The native form of an answer: the keys are out of order on purpose, one is
-- repeated and the spacing is uneven, which jsonb would all normalize.
select is(
  (api.upsert_ai_assistant_message(
    (select id from ids where name = 'chat'),
    '{"id":"a1","role":"assistant","parts":[{"type":"text","text":"Hello"}]}',
    'u1', 'complete', 'model-a', 'native',
    '{"role":"assistant","content":[{"type":"text","text":"Hello","providerOptions":{"zeta":1,"alpha":{"y":null,"x":[3,1,2]}}}],  "b": 1, "a": 2, "b": 3}'
  ) ->> 'created')::boolean,
  true,
  'the service role saves an answer with its native form'
);

select is(
  (select e ->> 'native' from jsonb_array_elements(
    api.ai_message_path((select id from ids where name = 'chat'), null, true)
  ) e where e ->> 'id' = 'a1'),
  '{"role":"assistant","content":[{"type":"text","text":"Hello","providerOptions":{"zeta":1,"alpha":{"y":null,"x":[3,1,2]}}}],  "b": 1, "a": 2, "b": 3}',
  'the native form comes back byte for byte'
);

select is(
  (select e -> 'native' from jsonb_array_elements(
    api.ai_message_path((select id from ids where name = 'chat'))
  ) e where e ->> 'id' = 'a1'),
  'null'::jsonb,
  'and only when it is asked for'
);

select is(
  (api.upsert_ai_assistant_message(
    (select id from ids where name = 'chat'),
    '{"id":"a1","role":"assistant","parts":[{"type":"text","text":"Hello again"}]}',
    'u1', 'complete', 'model-a', 'native', '{"z":1,"a":[{"n":2,"m":1}]}'
  ) ->> 'created')::boolean,
  false,
  'saving the same answer again updates it'
);

-- The owner reads it.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  (select e ->> 'native' from jsonb_array_elements(
    api.ai_message_path((select id from ids where name = 'chat'), 'a1', true)
  ) e where e ->> 'id' = 'a1'),
  '{"z":1,"a":[{"n":2,"m":1}]}',
  'the update keeps its own key order, for the owner too'
);

reset role;

select is(
  (select native::text from better_supabase.ai_messages
    where chat_id = (select id from ids where name = 'chat') and id = 'a1'),
  '{"z":1,"a":[{"n":2,"m":1}]}',
  'the row holds the same text'
);

select isnt(
  (select native::jsonb::text from better_supabase.ai_messages
    where chat_id = (select id from ids where name = 'chat') and id = 'a1'),
  '{"z":1,"a":[{"n":2,"m":1}]}',
  'which jsonb would have reordered'
);

select col_type_is('better_supabase', 'ai_messages', 'native', 'json', 'native is a json column');

select * from finish();
rollback;
