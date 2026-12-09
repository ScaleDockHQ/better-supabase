-- list_import_source_runs lists a tenant's runs only to a caller who manages
-- that tenant's imports: the admin (…00a1) of Acme (…0001) sees its runs, the
-- owner of another organization (…00a3) is refused. Run with
-- `supabase test db`.
begin;
select plan(3);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select lives_ok(
  $$select better_supabase.start_import_run('00000000-0000-4000-8000-000000000001', 'source-runs-access')$$,
  'the admin starts a run'
);
select ok(
  jsonb_array_length(better_supabase.list_import_source_runs('00000000-0000-4000-8000-000000000001', 'source-runs-access')) = 1,
  'the admin lists the runs of the source'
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

select * from finish();
rollback;
