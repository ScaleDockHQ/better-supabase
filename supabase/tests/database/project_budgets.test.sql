-- Project budgets on the fixture's access contract: the admin (…00a1) of Acme
-- (…0001) budgets a project, and the member (…00a2) reads it but can't change it.
begin;
select plan(5);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.project', better_supabase.upsert_work_project(
  '00000000-0000-4000-8000-000000000001', null, '{"key":"BUD","name":"Budgeted"}'::jsonb) ->> 'id', true);

select is(
  better_supabase.save_project_budget(
    '00000000-0000-4000-8000-000000000001', current_setting('test.project')::uuid,
    '{"name":"Budgeted","currency":"EUR","hoursBudget":10,"amountBudget":"100000","mode":"stop"}'::jsonb) ->> 'mode',
  'stop',
  'the admin saves a budget'
);
select is(
  better_supabase.project_profitability(current_setting('test.project')::uuid) ->> 'status',
  'ok',
  'a project with no time is within budget'
);
select throws_ok(
  $$select better_supabase.save_project_budget('00000000-0000-4000-8000-000000000001', current_setting('test.project')::uuid, '{"name":"x","mode":"stop"}'::jsonb)$$,
  '22023',
  null,
  'a budget needs a currency'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

select is(
  better_supabase.get_project_budget(current_setting('test.project')::uuid) ->> 'name',
  'Budgeted',
  'a member reads the budget'
);
select throws_ok(
  $$select better_supabase.delete_project_budget(current_setting('test.project')::uuid)$$,
  '42501',
  null,
  'a member cannot delete it'
);

select * from finish();
rollback;
