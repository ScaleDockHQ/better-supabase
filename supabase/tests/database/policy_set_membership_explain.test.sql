-- A policy that tests membership with `= any(array(select f()))` runs f() once
-- as an InitPlan and narrows the scan with the tenant index, while
-- `in (select f())` stays a SubPlan filter on every row (ADR 1301, BS246).
-- Without an index on the column the array form gains nothing and compares
-- each row with every element, so the two come as a pair (BS247).
-- Run with `supabase test db`.
begin;
select plan(6);

create function public.policy_shape_probe_tenants() returns setof uuid
language sql stable as $$ select '00000000-0000-4000-8000-000000000001'::uuid $$;
grant execute on function public.policy_shape_probe_tenants() to authenticated;

create table public.policy_shape_probe_in (
  id bigint generated always as identity primary key,
  tenant_id uuid not null
);
create table public.policy_shape_probe_any (like public.policy_shape_probe_in including all);
create table public.policy_shape_probe_bare (like public.policy_shape_probe_in including all);
create index policy_shape_probe_in_tenant_idx on public.policy_shape_probe_in (tenant_id);
create index policy_shape_probe_any_tenant_idx on public.policy_shape_probe_any (tenant_id);

insert into public.policy_shape_probe_in (tenant_id)
select ('00000000-0000-4000-8000-' || lpad((g % 200)::text, 12, '0'))::uuid
from generate_series(1, 20000) g;
insert into public.policy_shape_probe_any (tenant_id)
select tenant_id from public.policy_shape_probe_in;
analyze public.policy_shape_probe_in;
insert into public.policy_shape_probe_bare (tenant_id)
select tenant_id from public.policy_shape_probe_in;
analyze public.policy_shape_probe_any;
analyze public.policy_shape_probe_bare;

alter table public.policy_shape_probe_in enable row level security;
alter table public.policy_shape_probe_any enable row level security;
alter table public.policy_shape_probe_bare enable row level security;
create policy policy_shape_probe_in_read on public.policy_shape_probe_in
  for select to authenticated
  using (tenant_id in (select public.policy_shape_probe_tenants()));
create policy policy_shape_probe_any_read on public.policy_shape_probe_any
  for select to authenticated
  using (tenant_id = any(array(select public.policy_shape_probe_tenants())));
create policy policy_shape_probe_bare_read on public.policy_shape_probe_bare
  for select to authenticated
  using (tenant_id = any(array(select public.policy_shape_probe_tenants())));
grant select on public.policy_shape_probe_in, public.policy_shape_probe_any,
  public.policy_shape_probe_bare to authenticated;

create function pg_temp.plan_of(query text) returns text
language plpgsql as $$
declare
  rec record;
  out text := '';
begin
  for rec in execute 'explain (format text) ' || query loop
    out := out || rec."QUERY PLAN" || E'\n';
  end loop;
  return out;
end;
$$;
grant execute on function pg_temp.plan_of(text) to authenticated;

set local role authenticated;

select matches(
  pg_temp.plan_of('select count(*) from public.policy_shape_probe_any'),
  'policy_shape_probe_any_tenant_idx',
  'the array form narrows the scan with the tenant index'
);
select matches(
  pg_temp.plan_of('select count(*) from public.policy_shape_probe_any'),
  'InitPlan',
  'the array form runs the helper once per statement'
);
select doesnt_match(
  pg_temp.plan_of('select count(*) from public.policy_shape_probe_in'),
  'policy_shape_probe_in_tenant_idx',
  'the in (select) form cannot use the tenant index'
);
select matches(
  pg_temp.plan_of('select count(*) from public.policy_shape_probe_bare'),
  'Seq Scan on policy_shape_probe_bare',
  'without an index the array form reads every row'
);
select matches(
  pg_temp.plan_of('select count(*) from public.policy_shape_probe_bare'),
  'tenant_id = ANY .*InitPlan',
  'and compares each row with the array element by element'
);
select is(
  (select count(*) from public.policy_shape_probe_any),
  (select count(*) from public.policy_shape_probe_in),
  'both forms return the same rows'
);

select * from finish();
rollback;
