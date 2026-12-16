-- Judge calibrations, dataset splits and monitors that score a sample of
-- finished ai-chat runs. Acme is …0001 and Globex …0002 (supabase/seed.sql).
begin;
select plan(38);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

select is(
  (select count(*)::integer from pg_catalog.pg_tables
   where schemaname = 'better_supabase' and rowsecurity
     and tablename in ('eval_calibrations', 'eval_monitors', 'eval_monitor_scores')),
  3,
  'the three tables have RLS enabled'
);

-- Acme owner with a chat of one question and one answer per run below.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
insert into ids
select 'chat', (api.create_ai_chat('00000000-0000-4000-8000-000000000001', '{"title":"Orders","visibility":"private"}') ->> 'id')::uuid;
select throws_ok(
  $$select api.upsert_eval_monitor('mine', 10000, '[{"name":"exact","kind":"exact_match"}]')$$,
  '42501', null,
  'a signed-in user cannot create a monitor'
);
select throws_ok(
  $$select api.record_eval_calibration('{"name":"polite"}', '[{"expected":true,"actual":true}]')$$,
  '42501', null,
  'a signed-in user cannot record a calibration'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

-- Calibrations.
create function pg_temp.judge(threshold numeric default 0.7) returns jsonb language sql as $$
  select jsonb_build_object('name', 'polite', 'kind', 'llm_judge', 'criteria', 'Polite', 'threshold', threshold, 'judgeModel', 'acme/judge-1');
$$;
create function pg_temp.labels(agreed integer, false_passes integer, false_fails integer) returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('expected', l.expected, 'actual', l.actual)) from (
    select true as expected, true as actual from generate_series(1, agreed)
    union all select false, true from generate_series(1, false_passes)
    union all select true, false from generate_series(1, false_fails)
  ) l;
$$;

select is(api.get_eval_calibration(pg_temp.judge()), null, 'a judge starts without a calibration');
select is(
  api.record_eval_calibration(pg_temp.judge(), pg_temp.labels(17, 2, 1), '00000000-0000-4000-8000-000000000001') - 'id' - 'created_at' - 'scorer' - 'scorer_hash',
  '{"tenant_id":"00000000-0000-4000-8000-000000000001","items":20,"agreed":17,"false_passes":2,"false_fails":1,"agreement_bps":8500}'::jsonb,
  'the database counts the agreement'
);
select is(
  (api.get_eval_calibration(pg_temp.judge(), '00000000-0000-4000-8000-000000000001') ->> 'agreement_bps')::integer, 8500,
  'the organization reads its own calibration'
);
select is(
  api.get_eval_calibration(pg_temp.judge(), '00000000-0000-4000-8000-000000000002'), null,
  'another organization does not'
);
select is(
  api.get_eval_calibration(pg_temp.judge(0.9), '00000000-0000-4000-8000-000000000001'), null,
  'another threshold is another judge'
);
select throws_ok(
  $$select api.record_eval_calibration(pg_temp.judge(), '[{"expected":true}]')$$, '22023', null,
  'a label needs both verdicts'
);
select throws_ok(
  $$select api.record_eval_calibration(pg_temp.judge(), '[]')$$, '22023', null,
  'a calibration needs a label'
);

-- Splits, and a run that asks for a calibrated judge.
insert into ids select 'set', (api.create_eval_dataset('polite', '00000000-0000-4000-8000-000000000001') ->> 'id')::uuid;
select is(
  api.create_eval_items((select id from ids where name = 'set'), '[{"input":"a"},{"input":"b","split":"main"},{"input":"c","split":"holdout"}]'),
  3, 'items take a split'
);
select throws_ok(
  format($$select api.create_eval_items(%L, '[{"input":"d","split":"train"}]')$$, (select id from ids where name = 'set')),
  '22023', null, 'a split is main or holdout'
);
insert into ids select 'main', (api.create_eval_run((select id from ids where name = 'set'), 'p', 1, 'acme/chat-1') ->> 'id')::uuid;
insert into ids select 'holdout', (api.create_eval_run((select id from ids where name = 'set'), 'p', 1, 'acme/chat-1', split => 'holdout') ->> 'id')::uuid;
select is(
  (select array_agg(e ->> 'input' order by e ->> 'input') from jsonb_array_elements(api.list_eval_items((select id from ids where name = 'set'), pending_run => (select id from ids where name = 'main'))) e),
  array['a', 'b'], 'a run leaves the held-out items out'
);
select is(
  jsonb_path_query_array(api.list_eval_items((select id from ids where name = 'set'), pending_run => (select id from ids where name = 'holdout')), '$[*].input'),
  '["c"]'::jsonb, 'a holdout run reads only those'
);
select throws_ok(
  format($$select api.compare_eval_runs(%L, %L)$$, (select id from ids where name = 'main'), (select id from ids where name = 'holdout')),
  null, null, 'runs of two splits do not compare'
);
select is(
  api.compare_eval_runs((select id from ids where name = 'main'), (select id from ids where name = 'holdout'), allow_mismatch => true) -> 'mismatches',
  '["split"]'::jsonb, 'and the mismatch is named'
);

create function pg_temp.run_with(judge jsonb, min_agreement integer, min_items integer default null) returns text language sql as $$
  select format('select api.create_eval_run(%L, ''p'', 1, ''acme/chat-1'', %L, calibration => %L)',
    (select id from ids where name = 'set'), jsonb_build_array(judge),
    jsonb_strip_nulls(jsonb_build_object('minAgreementBps', min_agreement, 'minItems', min_items)));
$$;
select lives_ok(pg_temp.run_with(pg_temp.judge(), 8000), 'a calibrated judge may grade');
select throws_ok(pg_temp.run_with(pg_temp.judge(), 9000), '22023', null, 'one that agrees too little may not');
select throws_ok(pg_temp.run_with(pg_temp.judge(), 8000, 50), '22023', null, 'nor one with too few labels');
select throws_ok(pg_temp.run_with(pg_temp.judge(0.9), 8000), '22023', null, 'nor one whose threshold changed since');
select api.record_eval_calibration(pg_temp.judge(0.9), pg_temp.labels(20, 0, 0));
select lives_ok(pg_temp.run_with(pg_temp.judge(0.9), 8000), 'a system calibration counts for every organization');

-- Monitors.
insert into ids select 'all', (api.upsert_eval_monitor('support', 10000, jsonb_build_array(pg_temp.judge()),
  '00000000-0000-4000-8000-000000000001', alert_below_bps => 8000, window_size => 20) ->> 'id')::uuid;
select is(
  (api.upsert_eval_monitor('support', 10000, jsonb_build_array(pg_temp.judge()),
    '00000000-0000-4000-8000-000000000001', alert_below_bps => 9000, window_size => 20) ->> 'id')::uuid,
  (select id from ids where name = 'all'), 'the same name changes the monitor'
);
insert into ids select 'half', (api.upsert_eval_monitor('half', 5000, jsonb_build_array(pg_temp.judge()), '00000000-0000-4000-8000-000000000001') ->> 'id')::uuid;
insert into ids select 'globex', (api.upsert_eval_monitor('support', 10000, jsonb_build_array(pg_temp.judge()), '00000000-0000-4000-8000-000000000002') ->> 'id')::uuid;
insert into ids select 'agent', (api.upsert_eval_monitor('agent', 10000, jsonb_build_array(pg_temp.judge()), '00000000-0000-4000-8000-000000000001', agent => 'triage') ->> 'id')::uuid;
select is(
  jsonb_path_query_array(api.list_eval_monitors('00000000-0000-4000-8000-000000000001'), '$[*].name'),
  '["agent", "half", "support"]'::jsonb, 'an organization lists its own monitors'
);
select throws_ok(
  $$select api.upsert_eval_monitor('x', 100, jsonb_build_array(pg_temp.judge(0.5)), calibration => '{"minAgreementBps":8000}')$$,
  '22023', null, 'a monitor can ask for a calibrated judge too'
);

reset role;
update better_supabase.eval_monitors set created_at = now() - interval '30 days';
insert into better_supabase.ai_messages (chat_id, owner_id, id, parent_id, role, parts)
select c.id, '00000000-0000-4000-8000-0000000000a1', m.id, m.parent, m.role, m.parts::jsonb
from (select id from ids where name = 'chat') c, (values
  (1, '00000000-0000-4000-8000-00000000f001'::uuid, null::uuid, 'user', '[{"type":"text","text":"Where is "},{"type":"text","text":"my order?"}]'),
  (2, '00000000-0000-4000-8000-00000000f002'::uuid, '00000000-0000-4000-8000-00000000f001'::uuid, 'assistant', '[{"type":"text","text":"On its way."}]'),
  (3, '00000000-0000-4000-8000-00000000f003'::uuid, '00000000-0000-4000-8000-00000000f001'::uuid, 'assistant', '[]')
) as m (seq, id, parent, role, parts)
order by m.seq;

create function pg_temp.add_runs(amount integer, message uuid, state text, ended timestamptz, agent text default null) returns void language sql as $$
  insert into better_supabase.ai_runs (chat_id, tenant_id, owner_id, assistant_message_id, model, status, agent_id, started_at, ended_at)
  select (select id from ids where name = 'chat'), '00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1',
    message, 'acme/chat-1', state, agent, ended - interval '1 second', ended
  from generate_series(1, amount);
$$;
select pg_temp.add_runs(200, '00000000-0000-4000-8000-00000000f002', 'completed', now());
select pg_temp.add_runs(3, '00000000-0000-4000-8000-00000000f003', 'completed', now());
select pg_temp.add_runs(3, '00000000-0000-4000-8000-00000000f002', 'failed', now());
select pg_temp.add_runs(3, '00000000-0000-4000-8000-00000000f002', 'completed', now() - interval '8 days');
select pg_temp.add_runs(2, '00000000-0000-4000-8000-00000000f002', 'completed', now(), 'triage');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  jsonb_array_length(api.list_eval_monitor_samples((select id from ids where name = 'all'), 500)), 202,
  'every recent finished run with a text answer is in a full sample'
);
select is(
  (api.list_eval_monitor_samples((select id from ids where name = 'all'), 1) -> 0) - 'run_id' - 'ended_at',
  '{"model":"acme/chat-1","response_id":null,"input":"Where is my order?","output":"On its way."}'::jsonb,
  'a sample has the question and the answer'
);
select is(
  jsonb_array_length(api.list_eval_monitor_samples((select id from ids where name = 'agent'))), 2,
  'a monitor of one agent reads only its runs'
);
select is(
  api.list_eval_monitor_samples((select id from ids where name = 'globex')), '[]'::jsonb,
  'another organization''s monitor reads none of them'
);
select is(
  jsonb_array_length(api.list_eval_monitor_samples((select id from ids where name = 'half'), 500)) between 60 and 142, true,
  'a sample of half the runs is about half of them'
);
select is(
  api.list_eval_monitor_samples((select id from ids where name = 'half'), 500),
  api.list_eval_monitor_samples((select id from ids where name = 'half'), 500),
  'and the same ones each time'
);

create function pg_temp.score(runs integer, passes boolean, problem text default null) returns void language sql as $$
  select api.record_eval_monitor_score((select id from ids where name = 'all'), (e ->> 'run_id')::uuid,
    jsonb_build_object('polite', jsonb_build_object('score', 1, 'passed', passes)), problem)
  from jsonb_array_elements(api.list_eval_monitor_samples((select id from ids where name = 'all'), runs)) e;
$$;
select pg_temp.score(10, true);
select is(
  api.get_eval_monitor_health((select id from ids where name = 'all')) ->> 'status', 'pending',
  'ten scores are too few for a verdict'
);
select is(
  jsonb_array_length(api.list_eval_monitor_samples((select id from ids where name = 'all'), 500)), 192,
  'a scored run leaves the sample'
);
select pg_temp.score(10, true);
select is(
  api.get_eval_monitor_health((select id from ids where name = 'all')),
  '{"scored":20,"passed":20,"errored":0,"pass_rate_bps":10000,"status":"ok","notified_status":"ok"}'::jsonb,
  'twenty passes are healthy'
);
reset role;
update better_supabase.eval_monitor_scores set passed = false
where run_id in (select run_id from better_supabase.eval_monitor_scores order by run_id limit 5);
set local role service_role;
select is(
  api.get_eval_monitor_health((select id from ids where name = 'all')) - 'errored',
  '{"scored":20,"passed":15,"pass_rate_bps":7500,"status":"failing","notified_status":"ok"}'::jsonb,
  'a pass rate under the threshold fails'
);
select api.acknowledge_eval_monitor_status((select id from ids where name = 'all'), 'failing');
select is(
  api.get_eval_monitor_health((select id from ids where name = 'all')) ->> 'notified_status', 'failing',
  'people were told'
);
select throws_ok(
  $$select api.get_eval_monitor_health('00000000-0000-4000-8000-00000000dead')$$, 'P0002', null,
  'an unknown monitor is not found'
);

-- A judge would keep a score of a chat its owner chose not to keep.
reset role;
create temporary table kept on commit drop as select jsonb_array_length(api.list_eval_monitor_samples((select id from ids where name = 'all'), 500)) as samples;
grant select on kept to service_role;
update better_supabase.ai_chats set is_temporary = true, expires_at = now() + interval '1 day' where id = (select id from ids where name = 'chat');
set local role service_role;
select is(
  array[(select samples > 0 from kept), api.list_eval_monitor_samples((select id from ids where name = 'all'), 500) = '[]'::jsonb], array[true, true],
  'the runs of a temporary chat are not in the sample'
);

select api.upsert_eval_monitor('support', 10000, jsonb_build_array(pg_temp.judge()), '00000000-0000-4000-8000-000000000001', enabled => false);
select is(
  api.list_eval_monitor_samples((select id from ids where name = 'all')), '[]'::jsonb,
  'a disabled monitor reads nothing'
);

select * from finish();
rollback;
