-- database-policies with options.enforce: the row in
-- better_supabase.database_policies decides what raw SQL may do. The objects
-- under test are the fixture's own, because a refusal never covers something
-- the same transaction created.
begin;
-- Cascades print a notice per object.
set local client_min_messages = warning;
select plan(39);

select ok(
  not exists (
    select 1 from unnest(array['anon', 'authenticated', 'service_role']) as r(role)
    cross join unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) as p(privilege)
    where has_table_privilege(r.role, 'better_supabase.database_policies', p.privilege)
  ),
  'no API role reads or writes the policy'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'better_supabase.database_policies'::regclass),
  'row level security is on for the policy table'
);
select ok(
  not exists (
    select 1 from pg_proc p
    cross join unnest(array['anon', 'authenticated']) as r(role)
    where p.pronamespace = 'better_supabase'::regnamespace
      and p.proname in (
        'begin_database_policy', 'created_in_transaction', 'database_access_openings', 'database_policy_level',
        'refuse_access_widening', 'refuse_lossy_rewrite', 'refuse_policy_drops', 'written_in_transaction'
      )
      and has_function_privilege(r.role, p.oid, 'EXECUTE')
  ),
  'no API role calls the policy functions'
);
select is(
  (select count(*)::integer from pg_event_trigger where evtname like 'bsb\_database\_policy\_%' and evtenabled = 'O'),
  4,
  'the four event triggers are on'
);
select throws_ok(
  $$insert into better_supabase.database_policies (change) values ('{}')$$, '23514', null,
  'a policy names at least one strategy'
);
select throws_ok(
  $$insert into better_supabase.database_policies (data_loss) values ('maybe')$$, '23514', null,
  'a level is one the CLI knows'
);

-- Nothing recorded: every change runs, as it did before the block.
select is(better_supabase.database_policy_level('data_loss'), 'consent', 'nothing recorded needs consent');
select lives_ok('create policy bsb_probe on public.customers for select using (true)', 'nothing recorded refuses nothing');
select lives_ok('drop policy bsb_probe on public.customers', 'nor a dropped policy');

insert into better_supabase.database_policies (change, data_loss, access_widening)
values ('{migrate}', 'forbidden', 'forbidden');
select throws_ok(
  'insert into better_supabase.database_policies default values', '23505', null, 'there is one policy row'
);

select throws_like('drop table public.customers cascade', '%forbids data loss%', 'drop table');
select throws_like('alter table public.customers drop column name cascade', '%forbids data loss%', 'drop column');
select throws_like('drop schema rbac cascade', '%forbids data loss%', 'drop schema');
select throws_like('drop materialized view if exists public.customers_probe; drop table public.contacts cascade', '%forbids data loss%', 'the second of two statements');

select throws_like('alter table public.customers disable row level security', '%forbids access widening%', 'disable row level security');
select throws_like(
  format('drop policy %I on public.customers', (select polname from pg_policy where polrelid = 'public.customers'::regclass order by polname limit 1)),
  '%forbids access widening%', 'drop policy'
);
select throws_like('create policy bsb_probe on public.customers for select using (true)', '%forbids access widening%', 'create a permissive policy');
select throws_like(
  format('alter policy %I on public.customers to public', (select polname from pg_policy where polrelid = 'public.customers'::regclass and polpermissive and not 0 = any (polroles) order by polname limit 1)),
  '%forbids access widening%', 'alter policy to public'
);
select throws_like('grant truncate on public.customers to anon', '%forbids access widening%', 'grant on a table');
select throws_like('grant select on better_supabase.database_policies to authenticated', '%forbids access widening%', 'grant on the policy itself');
select throws_like('grant create on schema public to anon', '%forbids access widening%', 'grant on a schema');
select throws_like('grant execute on function better_supabase.database_policy_level(text) to anon', '%forbids access widening%', 'grant on a function');
select throws_like(
  'alter default privileges in schema rbac grant select on tables to anon', '%forbids access widening%', 'default privileges'
);
select throws_like(
  'create policy bsb_probe on storage.objects for select using (true)', '%forbids access widening%', 'a policy on storage.objects'
);
select throws_like(
  $t$do $$ begin execute 'alter table public.customers disable row level security'; end $$$t$,
  '%forbids access widening%', 'the same through a do block'
);
select throws_ok('grant truncate on public.customers to anon', '42501', null, 'a refusal is insufficient_privilege');

-- What an ordinary migration does.
select lives_ok('alter table public.customers add column bsb_probe text', 'add a column');
select lives_ok('create index bsb_probe_idx on public.customers (bsb_probe)', 'create an index');
select lives_ok(
  'create policy bsb_probe on public.customers as restrictive for select using (true)', 'create a restrictive policy'
);
select lives_ok('revoke all on public.customers from anon', 'revoke');
select lives_ok(
  $$create table public.bsb_probe (id integer, extra text);
    alter table public.bsb_probe enable row level security;
    create policy bsb_probe on public.bsb_probe for select to authenticated using (true);
    grant select on public.bsb_probe to authenticated;
    alter table public.bsb_probe drop column extra;$$,
  'create a table with its policies and grants, and reshape it'
);
select lives_ok('drop table public.bsb_probe', 'drop what this transaction created');
select lives_ok(
  'create temp table bsb_temp (id integer, extra text); alter table bsb_temp drop column extra; drop table bsb_temp',
  'temporary tables'
);
select lives_ok('create extension if not exists hstore with schema extensions', 'create an extension');
select lives_ok('drop extension hstore', 'drop an extension');
select lives_ok('truncate public.notes cascade', 'truncate fires no event trigger, so it is not refused');

-- Each protection on its own, and none.
update better_supabase.database_policies set data_loss = 'permitted';
select lives_ok('alter table public.customers drop column bsb_probe', 'data loss is judged alone');
select throws_like('alter table public.customers disable row level security', '%forbids access widening%', 'and so is access');
update better_supabase.database_policies set access_widening = 'consent';
select lives_ok('alter table public.customers disable row level security', 'consent is asked by the CLI, not the database');

select * from finish();
rollback;
