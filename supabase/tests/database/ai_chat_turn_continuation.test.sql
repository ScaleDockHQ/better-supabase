-- The server side of a durable turn: continue_ai_chat_turn claims the next
-- segment for a decision made outside decide_ai_tool_approvals, and
-- claim_ai_chat_stream says what a claim took over (displaced) and whether a
-- stop was asked for (stop_requested). Acme (…0001) has the owner …a1
-- (supabase/seed.sql). The approval and stream ids are this file's own.
begin;
select plan(34);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;
create temporary table answers (name text primary key, value jsonb) on commit drop;
grant all on answers to authenticated, anon, service_role;

-- Acme owner: one chat per case.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into ids
select name, (api.create_ai_chat(
  '00000000-0000-4000-8000-000000000001',
  jsonb_build_object('title', name, 'visibility', 'private')
) ->> 'id')::uuid
from unnest(array['turn', 'plain', 'busy', 'stop', 'stale', 'closed']) name;

select throws_ok(
  $$select api.continue_ai_chat_turn('pgtap-continue-a1')$$,
  '42501',
  null,
  'a signed-in user cannot continue a turn'
);

select throws_ok(
  $$select better_supabase.continue_ai_chat_turn('pgtap-continue-a1')$$,
  '42501',
  null,
  'nor past the api schema'
);

select throws_ok(
  format($$select better_supabase.ai_chat_continue_turn(%L)$$, gen_random_uuid()),
  '42501',
  null,
  'nor call the function the decisions share'
);

reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;

select throws_ok(
  $$select api.continue_ai_chat_turn('pgtap-continue-a1')$$,
  '42501',
  null,
  'anon cannot continue a turn'
);

reset role;

select is(
  array(
    select r || ':' || f from unnest(array['anon', 'authenticated']) r,
      unnest(array[
        'better_supabase.ai_chat_continue_turn(uuid)',
        'better_supabase.ai_chat_claim_stream(uuid, text, text, text, text, text)',
        'better_supabase.continue_ai_chat_turn(text)',
        'api.continue_ai_chat_turn(text)'
      ]) f
    where has_function_privilege(r, f, 'execute')
  ),
  '{}'::text[],
  'anon and authenticated may execute none of the four'
);

-- The server.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  api.continue_ai_chat_turn('pgtap-continue-unknown'),
  '{"continued":false,"reason":"not_durable"}'::jsonb,
  'an approval nobody recorded continues nothing'
);

-- An approval without a run, and one of a run no durable engine holds.
select api.record_ai_tool_approval(
  (select id from ids where name = 'plain'),
  '{"approval_id":"pgtap-continue-p1","tool":"refund","tool_call_id":"call-p1"}'
);

select is(
  api.continue_ai_chat_turn('pgtap-continue-p1'),
  '{"continued":false,"reason":"not_durable"}'::jsonb,
  'an approval without a run is not durable'
);

insert into ids
select 'plain-run', (api.claim_ai_chat_stream(
  (select id from ids where name = 'plain'), 'pgtap-continue-plain-1', null, 'pgtap-continue-pm'
) ->> 'run_id')::uuid;

select api.record_ai_tool_approval(
  (select id from ids where name = 'plain'),
  jsonb_build_object(
    'approval_id', 'pgtap-continue-p2', 'tool', 'refund', 'tool_call_id', 'call-p2',
    'run_id', (select id from ids where name = 'plain-run')
  )
);
select api.decide_ai_tool_approval('pgtap-continue-p2', true);

select is(
  api.continue_ai_chat_turn('pgtap-continue-p2'),
  '{"continued":false,"reason":"not_durable"}'::jsonb,
  'a run without an engine run id is not durable'
);

-- A durable turn that asks for two approvals.
insert into ids
select 'turn-run', (api.claim_ai_chat_stream(
  (select id from ids where name = 'turn'),
  'pgtap-continue-turn-1', 'model-a', 'pgtap-continue-m1', 'workflow', 'pgtap-continue-wrun'
) ->> 'run_id')::uuid;

select api.record_ai_tool_approval(
  (select id from ids where name = 'turn'),
  jsonb_build_object(
    'approval_id', 'pgtap-continue-a' || n, 'tool', 'refund', 'tool_call_id', 'call-' || n,
    'run_id', (select id from ids where name = 'turn-run'), 'message_id', 'pgtap-continue-m1'
  )
)
from generate_series(1, 2) n;

-- The segments of a turn run in transactions of their own, so the run that
-- asked started before the one that continues it. This file is one
-- transaction, in which now() stands still.
reset role;
update better_supabase.ai_runs set started_at = now() - interval '1 minute'
where id = (select id from ids where name = 'turn-run');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  api.continue_ai_chat_turn('pgtap-continue-a1'),
  '{"continued":false,"reason":"pending","pending":2}'::jsonb,
  'two approvals wait'
);

select api.decide_ai_tool_approval('pgtap-continue-a1', true);

select is(
  api.continue_ai_chat_turn('pgtap-continue-a1'),
  '{"continued":false,"reason":"pending","pending":1}'::jsonb,
  'one decision leaves the turn pending'
);

select api.decide_ai_tool_approval('pgtap-continue-a2', false, 'No');

select is(
  (select count(*)::int from better_supabase.ai_runs x where x.chat_id = (select id from ids where name = 'turn')),
  1,
  'a single decision claims nothing by itself'
);

insert into answers select 'continued', api.continue_ai_chat_turn('pgtap-continue-a2');

select is(
  (select value - 'stream_id' - 'run_id' from answers where name = 'continued'),
  jsonb_build_object(
    'continued', true, 'chat_id', (select id from ids where name = 'turn'),
    'external_run_id', 'pgtap-continue-wrun', 'message_id', 'pgtap-continue-m1'
  ),
  'the settled turn continues'
);

select is(
  (select jsonb_build_object('stream', x.stream_id, 'engine', x.engine, 'external', x.external_run_id, 'model', x.model, 'message', x.assistant_message_id, 'status', x.status)
    from better_supabase.ai_runs x where x.id = (select (value ->> 'run_id')::uuid from answers where name = 'continued')),
  jsonb_build_object(
    'stream', (select value ->> 'stream_id' from answers where name = 'continued'),
    'engine', 'workflow', 'external', 'pgtap-continue-wrun', 'model', 'model-a',
    'message', 'pgtap-continue-m1', 'status', 'running'
  ),
  'with a run for the next segment, on the model and message of the first'
);

select is(
  (select c.active_run_id from better_supabase.ai_chats c where c.id = (select id from ids where name = 'turn')),
  (select (value ->> 'run_id')::uuid from answers where name = 'continued'),
  'which holds the chat'
);

select is(
  api.continue_ai_chat_turn('pgtap-continue-a1'),
  (select value || '{"resumed":true}'::jsonb from answers where name = 'continued'),
  'a second call for the same turn answers that segment as resumed'
);

select is(
  (select count(*)::int from better_supabase.ai_runs x where x.chat_id = (select id from ids where name = 'turn')),
  2,
  'and claims no third run'
);

select is(
  api.release_ai_chat_stream(
    (select id from ids where name = 'turn'),
    (select value ->> 'stream_id' from answers where name = 'continued')
  ),
  true,
  'the next segment ends'
);

select is(
  api.continue_ai_chat_turn('pgtap-continue-a2'),
  '{"continued":false,"reason":"continued"}'::jsonb,
  'a turn whose next segment ran is not continued again'
);

-- A settled turn whose chat another stream holds.
insert into ids
select 'busy-run', (api.claim_ai_chat_stream(
  (select id from ids where name = 'busy'),
  'pgtap-continue-busy-1', null, 'pgtap-continue-bm', 'workflow', 'pgtap-continue-wrun-b'
) ->> 'run_id')::uuid;

select api.record_ai_tool_approval(
  (select id from ids where name = 'busy'),
  jsonb_build_object(
    'approval_id', 'pgtap-continue-b1', 'tool', 'refund', 'tool_call_id', 'call-b1',
    'run_id', (select id from ids where name = 'busy-run')
  )
);
select api.decide_ai_tool_approval('pgtap-continue-b1', true);
select api.release_ai_chat_stream((select id from ids where name = 'busy'), 'pgtap-continue-busy-1');
select api.claim_ai_chat_stream((select id from ids where name = 'busy'), 'pgtap-continue-busy-2');

select is(
  api.continue_ai_chat_turn('pgtap-continue-b1'),
  '{"continued":false,"reason":"busy"}'::jsonb,
  'a chat that answers another message is busy'
);

select is(
  (select c.active_stream_id from better_supabase.ai_chats c where c.id = (select id from ids where name = 'busy')),
  'pgtap-continue-busy-2',
  'and keeps its stream'
);

-- A claim, the same claim again and a second stream.
insert into answers
select 'stop-1', api.claim_ai_chat_stream(
  (select id from ids where name = 'stop'), 'pgtap-continue-stop-1', null, 'pgtap-continue-sm', 'workflow'
);

select is(
  (select value - 'run_id' from answers where name = 'stop-1'),
  '{"claimed":true,"stream_id":"pgtap-continue-stop-1"}'::jsonb,
  'a first claim displaces nothing and has no stop'
);

select is(
  api.claim_ai_chat_stream(
    (select id from ids where name = 'stop'), 'pgtap-continue-stop-2'
  ),
  (select value || '{"claimed":false}'::jsonb from answers where name = 'stop-1'),
  'a second stream is refused while the first one runs'
);

select is(
  api.claim_ai_chat_stream(
    (select id from ids where name = 'stop'), 'pgtap-continue-stop-1', null, null, 'workflow', 'pgtap-continue-wrun-s'
  ),
  (select value from answers where name = 'stop-1'),
  'the same stream again answers the first claim'
);

select api.claim_ai_chat_stream(
  (select id from ids where name = 'stop'), 'pgtap-continue-stop-1', null, null, 'workflow', 'pgtap-continue-wrun-other'
);

select is(
  (select x.external_run_id from better_supabase.ai_runs x where x.id = (select (value ->> 'run_id')::uuid from answers where name = 'stop-1')),
  'pgtap-continue-wrun-s',
  'and records the engine run id once'
);

-- The owner asks for a stop before the durable run claims from inside.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  api.request_ai_chat_stop((select id from ids where name = 'stop')),
  (select value - 'claimed' from answers where name = 'stop-1'),
  'the owner asks the reply to stop'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  api.claim_ai_chat_stream(
    (select id from ids where name = 'stop'), 'pgtap-continue-stop-1', null, null, 'workflow', 'pgtap-continue-wrun-s'
  ),
  (select value || '{"stop_requested":true}'::jsonb from answers where name = 'stop-1'),
  'the claim of the same stream then says a stop was asked for'
);

select is(
  api.release_ai_chat_stream((select id from ids where name = 'stop'), 'pgtap-continue-stop-1', 'cancelled'),
  true,
  'the stopped run releases the chat'
);

select is(
  (select value - 'run_id' from (select api.claim_ai_chat_stream(
    (select id from ids where name = 'stop'), 'pgtap-continue-stop-3'
  ) as value) c),
  '{"claimed":true,"stream_id":"pgtap-continue-stop-3"}'::jsonb,
  'a claim after a release displaces nothing'
);

-- A run that never ended and is older than ten minutes.
select better_supabase.stream_open(
  'pgtap-continue-stale-1', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-000000000001'
);

insert into ids
select 'stale-run', (api.claim_ai_chat_stream(
  (select id from ids where name = 'stale'),
  'pgtap-continue-stale-1', null, 'pgtap-continue-om', 'workflow', 'pgtap-continue-wrun-old'
) ->> 'run_id')::uuid;

reset role;
update better_supabase.ai_runs set started_at = now() - interval '11 minutes'
where id = (select id from ids where name = 'stale-run');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

insert into answers
select 'takeover', api.claim_ai_chat_stream(
  (select id from ids where name = 'stale'), 'pgtap-continue-stale-2'
);

select is(
  (select value - 'run_id' from answers where name = 'takeover'),
  jsonb_build_object(
    'claimed', true, 'stream_id', 'pgtap-continue-stale-2',
    'displaced', jsonb_build_object(
      'run_id', (select id from ids where name = 'stale-run'), 'stream_id', 'pgtap-continue-stale-1',
      'engine', 'workflow', 'external_run_id', 'pgtap-continue-wrun-old'
    )
  ),
  'a claim that takes over a stale stream returns the run it displaced'
);

select is(
  (select jsonb_build_object('status', x.status, 'ended', x.ended_at is not null) from better_supabase.ai_runs x
    where x.id = (select id from ids where name = 'stale-run')),
  '{"status":"cancelled","ended":true}'::jsonb,
  'the displaced run is cancelled'
);

select is(
  (api.stream_status('pgtap-continue-stale-1') ->> 'cancelled')::boolean,
  true,
  'and its stream is asked to stop'
);

select is(
  (select c.active_run_id from better_supabase.ai_chats c where c.id = (select id from ids where name = 'stale')),
  (select (value ->> 'run_id')::uuid from answers where name = 'takeover'),
  'the new run holds the chat'
);

-- A run whose stream closed without a release.
select better_supabase.stream_open(
  'pgtap-continue-closed-1', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-000000000001'
);

insert into ids
select 'closed-run', (api.claim_ai_chat_stream(
  (select id from ids where name = 'closed'), 'pgtap-continue-closed-1'
) ->> 'run_id')::uuid;

select better_supabase.stream_close('pgtap-continue-closed-1');

select is(
  api.claim_ai_chat_stream(
    (select id from ids where name = 'closed'), 'pgtap-continue-closed-2'
  ) -> 'displaced',
  jsonb_build_object(
    'run_id', (select id from ids where name = 'closed-run'), 'stream_id', 'pgtap-continue-closed-1',
    'engine', 'ai-sdk', 'external_run_id', null
  ),
  'a claim over a closed stream displaces its run too'
);

-- A takeover inside a continuation reaches the server as well: the stream
-- that kept the busy chat is now stale.
reset role;
update better_supabase.ai_runs set started_at = now() - interval '11 minutes'
where chat_id = (select id from ids where name = 'busy') and stream_id = 'pgtap-continue-busy-2';
update better_supabase.ai_runs set started_at = now() - interval '12 minutes'
where id = (select id from ids where name = 'busy-run');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  api.continue_ai_chat_turn('pgtap-continue-b1') -> 'displaced' ->> 'stream_id',
  'pgtap-continue-busy-2',
  'a continuation that takes over a stale stream returns it as displaced'
);

select * from finish();
rollback;
