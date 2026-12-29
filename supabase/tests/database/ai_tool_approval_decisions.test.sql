-- decide_ai_tool_approvals: the chat's owner decides the waiting tool calls of
-- one chat together, and the decision that settles a durable turn claims its
-- next segment. Acme (…0001) has the owner …a1 and the member …a2; …a3
-- belongs to Globex only (supabase/seed.sql). The approval ids are this
-- file's own, because an approval id is unique in the whole table.
begin;
select plan(31);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;
create temporary table answers (name text primary key, value jsonb) on commit drop;
grant all on answers to authenticated, anon, service_role;

-- Acme owner: the chat of the turn, and another chat of the same owner.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into ids
select 'chat', (api.create_ai_chat(
  '00000000-0000-4000-8000-000000000001',
  '{"title":"Refunds","visibility":"private"}'
) ->> 'id')::uuid;

insert into ids
select 'other', (api.create_ai_chat(
  '00000000-0000-4000-8000-000000000001',
  '{"title":"Orders","visibility":"private"}'
) ->> 'id')::uuid;

-- The server: a durable turn that asks for two approvals, and an approval of
-- the other chat that belongs to no run.
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

insert into ids
select 'run', (api.claim_ai_chat_stream(
  (select id from ids where name = 'chat'),
  'pgtap-decide-turn-1', null, 'pgtap-decide-m1', 'workflow', 'pgtap-decide-wrun'
) ->> 'run_id')::uuid;

select api.record_ai_tool_approval(
  (select id from ids where name = 'chat'),
  jsonb_build_object(
    'approval_id', 'pgtap-decide-a' || n, 'tool', 'refund', 'tool_call_id', 'call-' || n,
    'input', jsonb_build_object('amount', n),
    'run_id', (select id from ids where name = 'run'), 'message_id', 'pgtap-decide-m1'
  )
)
from generate_series(1, 2) n;

select api.record_ai_tool_approval(
  (select id from ids where name = 'other'),
  '{"approval_id":"pgtap-decide-b1","tool":"refund","tool_call_id":"call-b1","input":{"amount":9}}'
);

-- The segments of a turn run in transactions of their own, so the run that
-- asked started before the one that continues it. This file is one
-- transaction, in which now() stands still.
reset role;
update better_supabase.ai_runs set started_at = now() - interval '1 minute'
where id = (select id from ids where name = 'run');

-- Nobody signed in.
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-a1","approved":true}]')$$,
    (select id from ids where name = 'chat')
  ),
  '42501',
  null,
  'anon cannot decide'
);

-- An Acme member who does not own the chat.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-a1","approved":true}]')$$,
    (select id from ids where name = 'chat')
  ),
  'P0002',
  'No approval pgtap-decide-a1',
  'a member who does not own the chat cannot decide'
);

-- Someone who belongs to no organization.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000d0c1d","role":"authenticated"}',
  true
);
set local role authenticated;

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-a1","approved":true}]')$$,
    (select id from ids where name = 'chat')
  ),
  'P0002',
  'No approval pgtap-decide-a1',
  'someone outside the organization cannot decide'
);

-- Globex owner.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
set local role authenticated;

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-a1","approved":true}]')$$,
    (select id from ids where name = 'chat')
  ),
  'P0002',
  'No approval pgtap-decide-a1',
  'another tenant cannot decide'
);

select is(
  (select count(*)::int from better_supabase.ai_tool_approvals where approval_id like 'pgtap-decide-%'),
  0,
  'nor read the approvals'
);

-- An agent acting for the owner.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","act":{"kind":"agent","sub":"agent-1","read_only":false}}',
  true
);
set local role authenticated;

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-a1","approved":true}]')$$,
    (select id from ids where name = 'chat')
  ),
  '42501',
  'Only the user may do this, not an agent or client acting for them',
  'an agent acting for the owner cannot decide'
);

-- A read-only session of the owner.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","act":{"kind":"agent","sub":"agent-1","read_only":true}}',
  true
);
set local role authenticated;

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-a1","approved":true}]')$$,
    (select id from ids where name = 'chat')
  ),
  '42501',
  'This session is read-only',
  'a read-only session cannot decide'
);

-- The owner.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[]')$$,
    (select id from ids where name = 'chat')
  ),
  '22023',
  'Expected a list of decisions',
  'a call decides something'
);

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-b1","approved":true}]')$$,
    (select id from ids where name = 'chat')
  ),
  'P0002',
  'No approval pgtap-decide-b1',
  'an approval of another chat is refused, also for its owner'
);

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-a1","approved":true},{"approval_id":"pgtap-decide-b1","approved":true}]')$$,
    (select id from ids where name = 'chat')
  ),
  'P0002',
  'No approval pgtap-decide-b1',
  'a list with an approval of another chat is refused'
);

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-a1","approved":true},{"approval_id":"pgtap-decide-a2"}]')$$,
    (select id from ids where name = 'chat')
  ),
  '22023',
  'Approve or deny',
  'a list with a decision that says neither is refused'
);

select is(
  (select count(*)::int from better_supabase.ai_tool_approvals
    where approval_id like 'pgtap-decide-%' and decision is null),
  3,
  'one bad decision undoes the ones before it'
);

insert into answers
select 'first', api.decide_ai_tool_approvals(
  (select id from ids where name = 'chat'),
  '[{"approval_id":"pgtap-decide-a1","approved":true}]'
);

select is(
  (select value - 'approvals' from answers where name = 'first'),
  '{"continued":false,"reason":"pending","pending":1}'::jsonb,
  'the owner decides one of two: the turn waits for the other'
);

select is(
  (select jsonb_agg(jsonb_build_object('id', e ->> 'approval_id', 'decision', e ->> 'decision', 'by', e ->> 'decided_by'))
    from answers, jsonb_array_elements(value -> 'approvals') e where name = 'first'),
  '[{"id":"pgtap-decide-a1","decision":"approved","by":"00000000-0000-4000-8000-0000000000a1"}]'::jsonb,
  'the answer carries the decided approval'
);

insert into answers
select 'second', api.decide_ai_tool_approvals(
  (select id from ids where name = 'chat'),
  '[{"approval_id":"pgtap-decide-a2","approved":false,"reason":"Too much"}]'
);

select is(
  (select (value ->> 'continued')::boolean from answers where name = 'second'),
  true,
  'the decision that settles the turn continues it'
);

select is(
  (select jsonb_build_object('chat', value ->> 'chat_id', 'external', value ->> 'external_run_id', 'message', value ->> 'message_id', 'resumed', value -> 'resumed')
    from answers where name = 'second'),
  jsonb_build_object('chat', (select id from ids where name = 'chat'), 'external', 'pgtap-decide-wrun', 'message', 'pgtap-decide-m1', 'resumed', null),
  'with the chat, the durable run and the message of the turn'
);

select isnt(
  (select (value ->> 'run_id')::uuid from answers where name = 'second'),
  (select id from ids where name = 'run'),
  'the next segment is a run of its own'
);

select is(
  (select e ->> 'reason' from answers, jsonb_array_elements(value -> 'approvals') e where name = 'second'),
  'Too much',
  'a denial keeps its reason'
);

insert into answers
select 'again', api.decide_ai_tool_approvals(
  (select id from ids where name = 'chat'),
  '[{"approval_id":"pgtap-decide-a1","approved":true},{"approval_id":"pgtap-decide-a2","approved":false}]'
);

select is(
  (select value - 'approvals' from answers where name = 'again'),
  (select (value - 'approvals') || '{"resumed":true}'::jsonb from answers where name = 'second'),
  'the same decisions again answer the segment that was claimed'
);

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-a2","approved":true}]')$$,
    (select id from ids where name = 'chat')
  ),
  'P0001',
  'Approval pgtap-decide-a2 was already denied',
  'a decision is not turned around'
);

insert into answers
select 'plain', api.decide_ai_tool_approvals(
  (select id from ids where name = 'other'),
  '[{"approval_id":"pgtap-decide-b1","approved":true}]'
);

select is(
  (select value - 'approvals' from answers where name = 'plain'),
  '{"continued":false,"reason":"not_durable"}'::jsonb,
  'an approval outside a durable turn is decided and continues nothing'
);

select is(
  (select array_agg(decision order by approval_id) from better_supabase.ai_tool_approvals
    where approval_id like 'pgtap-decide-%'),
  array['approved', 'denied', 'approved'],
  'the owner reads the three decisions'
);

-- What the decisions left behind.
reset role;

select is(
  (select array_agg(x.stream_id order by x.started_at) from better_supabase.ai_runs x
    where x.chat_id = (select id from ids where name = 'chat')),
  array['pgtap-decide-turn-1', (select value ->> 'stream_id' from answers where name = 'second')],
  'the turn has one run per segment'
);

select is(
  (select jsonb_build_object('stream', c.active_stream_id, 'run', c.active_run_id) from better_supabase.ai_chats c
    where c.id = (select id from ids where name = 'chat')),
  (select jsonb_build_object('stream', value ->> 'stream_id', 'run', value ->> 'run_id') from answers where name = 'second'),
  'and the chat is claimed by the new segment'
);

select is(
  (select jsonb_build_object('engine', x.engine, 'external', x.external_run_id, 'message', x.assistant_message_id, 'status', x.status)
    from better_supabase.ai_runs x where x.id = (select (value ->> 'run_id')::uuid from answers where name = 'second')),
  '{"engine":"workflow","external":"pgtap-decide-wrun","message":"pgtap-decide-m1","status":"running"}'::jsonb,
  'the new run belongs to the same durable run and message'
);

select is(
  (select count(*)::int from better_supabase.ai_runs x where x.chat_id = (select id from ids where name = 'other')),
  0,
  'the other chat got no run'
);

-- The server decides for a chat too, and may decide across the owner check.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

insert into ids
select 'third', (api.claim_ai_chat_stream(
  (select id from ids where name = 'other'),
  'pgtap-decide-turn-2', null, 'pgtap-decide-m2', 'workflow', 'pgtap-decide-wrun-2'
) ->> 'run_id')::uuid;

select api.record_ai_tool_approval(
  (select id from ids where name = 'other'),
  jsonb_build_object(
    'approval_id', 'pgtap-decide-c1', 'tool', 'refund', 'tool_call_id', 'call-c1',
    'run_id', (select id from ids where name = 'third'), 'message_id', 'pgtap-decide-m2'
  )
);

select throws_ok(
  format(
    $$select api.decide_ai_tool_approvals(%L, '[{"approval_id":"pgtap-decide-c1","approved":true}]')$$,
    (select id from ids where name = 'chat')
  ),
  'P0002',
  'No approval pgtap-decide-c1',
  'the service role names the chat of the approval too'
);

insert into answers
select 'service', api.decide_ai_tool_approvals(
  (select id from ids where name = 'other'),
  '[{"approval_id":"pgtap-decide-c1","approved":true}]'
);

select is(
  (select jsonb_build_object('continued', value -> 'continued', 'external', value ->> 'external_run_id') from answers where name = 'service'),
  '{"continued":true,"external":"pgtap-decide-wrun-2"}'::jsonb,
  'the service role decides and continues the turn'
);

select is(
  (select e -> 'decided_by' from answers, jsonb_array_elements(value -> 'approvals') e where name = 'service'),
  'null'::jsonb,
  'with no user as the one who decided'
);

-- The grants.
reset role;

select is(
  has_function_privilege('anon', 'api.decide_ai_tool_approvals(uuid, jsonb)', 'execute')
    or has_function_privilege('anon', 'better_supabase.decide_ai_tool_approvals(uuid, jsonb)', 'execute'),
  false,
  'anon may not execute the function'
);

select is(
  has_function_privilege('authenticated', 'api.decide_ai_tool_approvals(uuid, jsonb)', 'execute')
    and has_function_privilege('service_role', 'api.decide_ai_tool_approvals(uuid, jsonb)', 'execute'),
  true,
  'a signed-in user and the service role may'
);

select * from finish();
rollback;
