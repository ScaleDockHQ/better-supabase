-- The document-lifecycle module on the fixture's access contract: Acme
-- (…0001) with a1 as its owner. The fixture names no record types in
-- blocks.document-lifecycle.on, so these checks cover the state table, its
-- row level security and the entry points; the guard triggers are exercised
-- by tests/sql/modules/document-lifecycle-run.test.ts on PGlite.
begin;
select plan(9);

select has_table('better_supabase', 'lifecycle_documents', 'the state table exists');
select ok(
  (select relrowsecurity from pg_class where oid = 'better_supabase.lifecycle_documents'::regclass),
  'row level security is on for the state table'
);
select has_function('better_supabase', 'submit_document', array['text', 'text'], 'submit_document exists');
select has_function('better_supabase', 'cancel_document', array['text', 'text', 'text'], 'cancel_document exists');
select has_function('better_supabase', 'amend_document', array['text', 'text'], 'amend_document exists');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.submit_document('ghost', 'x')$$,
  '22023',
  null,
  'a type outside blocks.document-lifecycle.on can''t be submitted'
);
select throws_ok(
  $$select better_supabase.amend_document('ghost', 'x')$$,
  '22023',
  null,
  'a type outside blocks.document-lifecycle.on can''t be amended'
);
select is(
  (select count(*) from better_supabase.lifecycle_documents),
  0::bigint,
  'a new organization has no lifecycle rows'
);

reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;

select throws_ok(
  $$select better_supabase.submit_document('ghost', 'x')$$,
  '42501',
  null,
  'an anonymous caller can''t call submit_document'
);

select * from finish();
rollback;
