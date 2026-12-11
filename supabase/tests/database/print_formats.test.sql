begin;
select plan(5);

select has_table('better_supabase', 'letterheads', 'letterheads table exists');
select has_table('better_supabase', 'print_formats', 'print_formats table exists');
select has_table('better_supabase', 'printed_documents', 'printed_documents table exists');
select has_function('better_supabase', 'resolve_print_format', 'resolve_print_format exists');
set local role anon;
select throws_ok(
  $$ select better_supabase.upsert_letterhead('11111111-1111-4111-8111-111111111111'::uuid) $$,
  '42501', null, 'anon cannot save a letterhead'
);
reset role;

select * from finish();
rollback;
