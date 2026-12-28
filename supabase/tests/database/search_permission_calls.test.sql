-- The search functions check a result set's permissions in one can_subjects
-- call per type, also when the planner joins the answer with a nested loop.
begin;
select plan(9);

set local track_functions = 'all';

insert into public.customers (id, organization_id, name, status)
select ('00000000-0000-4000-8000-00000000c' || lpad(n::text, 3, '0'))::uuid,
  '00000000-0000-4000-8000-000000000001',
  'Quibblex ' || lpad(n::text, 2, '0'),
  'lead'
from generate_series(1, 30) n;

-- Runs a query and returns its value next to the can_subjects calls it made.
create function pg_temp.checked(p_sql text)
returns jsonb
language plpgsql
as $$
declare
  v_before bigint;
  v_after bigint;
  v_value jsonb;
begin
  select coalesce(sum(calls), 0) into v_before from pg_stat_xact_user_functions where funcname = 'can_subjects';
  execute p_sql into v_value;
  select coalesce(sum(calls), 0) into v_after from pg_stat_xact_user_functions where funcname = 'can_subjects';
  return jsonb_build_object('value', v_value, 'calls', v_after - v_before);
end;
$$;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

do $$
begin
  perform better_supabase.search_touch('customer', '00000000-0000-4000-8000-00000000c' || lpad(n::text, 3, '0')),
    better_supabase.search_star('customer', '00000000-0000-4000-8000-00000000c' || lpad(n::text, 3, '0'), true)
  from generate_series(1, 10) n;
end;
$$;

set local enable_hashjoin = off;
set local enable_mergejoin = off;
set local enable_material = off;
set local enable_memoize = off;

create temp table checked on commit drop as
select 'search' as name, pg_temp.checked($$select better_supabase.search('quibblex', array['customer'])$$) as result
union all
select 'ranked page', pg_temp.checked($$select better_supabase.search_page('quibblex', array['customer'], null, null, null, 20) -> 'items'$$)
union all
select 'browse page', pg_temp.checked($$select better_supabase.search_page(null, array['customer'], null, '{"status":"lead"}', null, 20) -> 'items'$$)
union all
select 'recents', pg_temp.checked($$select better_supabase.search_recents(10, array['customer'])$$)
union all
select 'favorites', pg_temp.checked($$select better_supabase.search_favorites(10, array['customer'])$$);

select is((select jsonb_array_length(result -> 'value') from checked where name = 'search'), 20, 'search returns the readable rows');
select is((select (result ->> 'calls')::int from checked where name = 'search'), 1, 'search checks a type once');
select is((select jsonb_array_length(result -> 'value') from checked where name = 'ranked page'), 20, 'a ranked page returns the readable rows');
select is((select (result ->> 'calls')::int from checked where name = 'ranked page'), 1, 'a ranked page checks a type once');
select is((select (result ->> 'calls')::int from checked where name = 'browse page'), 1, 'a browse batch checks a type once');
select is((select jsonb_array_length(result -> 'value') from checked where name = 'recents'), 10, 'recents returns the opened rows');
select is((select (result ->> 'calls')::int from checked where name = 'recents'), 1, 'recents checks a type once');
select is((select jsonb_array_length(result -> 'value') from checked where name = 'favorites'), 10, 'favorites returns the starred rows');
select is((select (result ->> 'calls')::int from checked where name = 'favorites'), 1, 'favorites checks a type once');

select * from finish();
rollback;
