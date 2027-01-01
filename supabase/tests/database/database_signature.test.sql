begin;

create extension if not exists pgtap with schema extensions;

select plan(12);

select ok(
  (select relrowsecurity from pg_class where oid = 'better_supabase.database_signatures'::regclass),
  'the signatures have row level security'
);

select ok(
  not has_table_privilege(r, 'better_supabase.database_signatures', p),
  format('%s has no %s on the signatures', r, p)
)
from unnest(array['anon', 'authenticated', 'service_role']) r,
  unnest(array['select', 'insert']) p;

select ok(
  not has_function_privilege(r, 'better_supabase.sign_database(text, text)', 'execute'),
  format('%s can not sign the database', r)
)
from unnest(array['anon', 'authenticated', 'service_role']) r;

select lives_ok(
  $$ select better_supabase.sign_database('sha256:' || repeat('a', 64)) $$,
  'the owner signs the database'
);

select results_eq(
  $$ select storage from better_supabase.database_signatures order by id desc limit 1 $$,
  $$ values ('sha256:' || repeat('a', 64)) $$,
  'the newest row is the signature'
);

select * from finish();

rollback;
