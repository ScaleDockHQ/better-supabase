-- The document-links module on the fixture's access contract: Acme (…0001)
-- with a1 as its owner. These checks cover the tables, their row level security
-- and the entry points. document_flow.test.sql traces a flow through the blocks,
-- and tests/sql/modules/document-links-run.test.ts exercises the open quantity,
-- release and cancel guards on PGlite.
begin;
select plan(11);

select has_table('better_supabase', 'document_links', 'the link table exists');
select has_table('better_supabase', 'document_closures', 'the closure table exists');
select ok(
  (select relrowsecurity from pg_class where oid = 'better_supabase.document_links'::regclass),
  'row level security is on for links'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'better_supabase.document_closures'::regclass),
  'row level security is on for closures'
);
select has_function('better_supabase', 'copy_document', 'copy_document exists');
select has_function('better_supabase', 'close_document', 'close_document exists');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.get_document_lines('00000000-0000-4000-8000-000000000001', 'ghost', 'x')$$,
  '22023',
  null,
  'a type outside blocks.document-links.on has no lines'
);
select throws_ok(
  $$delete from better_supabase.document_links$$,
  '42501',
  null,
  'an authenticated caller can''t delete links'
);
select is(
  (select count(*) from better_supabase.document_links where tenant_id <> '00000000-0000-4000-8000-000000000001'),
  0::bigint,
  'an owner reads no link of another organization'
);
select is(
  better_supabase.get_document_closure('00000000-0000-4000-8000-000000000001', 'ghost', 'x') ->> 'closed',
  'false',
  'a document with no closure row is open'
);

reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;

select throws_ok(
  $$select better_supabase.close_document('00000000-0000-4000-8000-000000000001', 'ghost', 'x')$$,
  '42501',
  null,
  'an anonymous caller can''t close a document'
);

select * from finish();
rollback;
