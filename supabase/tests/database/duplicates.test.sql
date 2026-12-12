-- The duplicates module's tables and grants. The behavior of a scan and a merge
-- is covered by tests/sql/modules/duplicates-db.test.ts over PGlite. Run with
-- `supabase test db`.
begin;
select plan(8);

select is(
  (select count(*) from pg_catalog.pg_tables
   where schemaname = 'better_supabase'
     and tablename in ('duplicate_candidates', 'duplicate_merges')
     and rowsecurity),
  2::bigint,
  'the duplicates tables have RLS enabled'
);
select table_privs_are('better_supabase', 'duplicate_candidates', 'anon', '{}'::text[],
  'anon has no privileges on duplicate candidates');
select table_privs_are('better_supabase', 'duplicate_merges', 'anon', '{}'::text[],
  'anon has no privileges on duplicate merges');
select table_privs_are('better_supabase', 'duplicate_merges', 'authenticated', '{}'::text[],
  'signed-in users read merges only through the functions, because the snapshot holds the record');
select table_privs_are('better_supabase', 'duplicate_candidates', 'authenticated', array['SELECT'],
  'signed-in users read candidates through the read policy');
select function_privs_are('better_supabase', 'merge_duplicates', array['uuid', 'text', 'text', 'text'], 'anon', '{}'::text[],
  'anon cannot merge');
select function_privs_are('better_supabase', 'merge_duplicates', array['uuid', 'text', 'text', 'text'], 'authenticated', array['EXECUTE'],
  'signed-in users call merge_duplicates, which checks duplicates.merge itself');
select function_privs_are('better_supabase', 'merge_subject_refs', array['text', 'text', 'text'], 'authenticated', '{}'::text[],
  'the subject merge dispatcher is not callable by users');

select * from finish();
rollback;
