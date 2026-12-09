-- Who reads and cancels an import run. The admin (…00a1) of Acme (…0001)
-- lists, reads and cancels its runs. A member of Acme without the imports
-- manage permission (…00a2) is refused with IMPORT_FORBIDDEN. The owner of
-- another organization (…00a3) gets for Acme's run exactly the not-found
-- answer a run that does not exist gets. Run with `supabase test db`.
begin;
select plan(17);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select lives_ok(
  $$select set_config('test.run', better_supabase.start_import_run('00000000-0000-4000-8000-000000000001', 'source-runs-access') ->> 'id', true)$$,
  'the admin starts a run'
);
select lives_ok(
  $$select better_supabase.list_import_diff(current_setting('test.run')::uuid)$$,
  'the admin reads the diff of the run'
);
select ok(
  jsonb_array_length(better_supabase.list_import_source_runs('00000000-0000-4000-8000-000000000001', 'source-runs-access')) = 1,
  'the admin lists the runs of the source'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.get_import_run(current_setting('test.run')::uuid)$$,
  '42501', 'not allowed to read this import',
  'a member without the permission cannot read the run'
);
select throws_ok(
  $$select better_supabase.list_import_issues(current_setting('test.run')::uuid)$$,
  '42501', 'not allowed to list import issues',
  'nor list its issues'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.list_import_source_runs('00000000-0000-4000-8000-000000000001', 'source-runs-access')$$,
  '42501',
  'not allowed to list imports',
  'the owner of another organization cannot list its runs'
);
select throws_ok(
  $$select better_supabase.get_import_run(current_setting('test.run')::uuid)$$,
  'P0002', 'import not found',
  'another organization gets not found for the run'
);
select throws_ok(
  $$select better_supabase.get_import_run('00000000-0000-4000-8000-00000000dead')$$,
  'P0002', 'import not found',
  'as for a run that does not exist'
);
select throws_ok(
  $$select better_supabase.cancel_import_run(current_setting('test.run')::uuid)$$,
  'P0002', 'import not found',
  'another organization gets not found when it cancels the run'
);
select throws_ok(
  $$select better_supabase.cancel_import_run('00000000-0000-4000-8000-00000000dead')$$,
  'P0002', 'import not found',
  'as for a cancel of a run that does not exist'
);
select throws_ok(
  $$select better_supabase.list_import_issues(current_setting('test.run')::uuid)$$,
  'P0002', 'import not found',
  'another organization gets not found for the issues'
);
select throws_ok(
  $$select better_supabase.list_import_issues('00000000-0000-4000-8000-00000000dead')$$,
  'P0002', 'import not found',
  'as for the issues of a run that does not exist'
);
select throws_ok(
  $$select better_supabase.list_import_conflicts(current_setting('test.run')::uuid)$$,
  'P0002', 'import not found',
  'another organization gets not found for the conflicts'
);
select throws_ok(
  $$select better_supabase.list_import_conflicts('00000000-0000-4000-8000-00000000dead')$$,
  'P0002', 'import not found',
  'as for the conflicts of a run that does not exist'
);
select throws_ok(
  $$select better_supabase.list_import_diff(current_setting('test.run')::uuid)$$,
  'P0002', 'import not found',
  'another organization gets not found for the diff'
);
select throws_ok(
  $$select better_supabase.list_import_diff('00000000-0000-4000-8000-00000000dead')$$,
  'P0002', 'import not found',
  'as for the diff of a run that does not exist'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select ok(
  better_supabase.cancel_import_run(current_setting('test.run')::uuid),
  'the admin cancels the run'
);

select * from finish();
rollback;
