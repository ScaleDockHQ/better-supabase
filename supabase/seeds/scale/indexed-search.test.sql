-- Run on a dedicated stack after --search indexed. Nothing persists.
begin;
set local role authenticated;
select set_config('request.jwt.claims',
  '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000a1","tenant_id":"00000000-0000-4000-8000-000000000001"}', true);

do $$
declare
  org constant uuid := '00000000-0000-4000-8000-000000000001';
  other constant uuid := '00000000-0000-4000-8000-000000000002';
  needle constant text := 'MiXeD%_\*1234';
  first_id uuid := gen_random_uuid();
  second_id uuid := gen_random_uuid();
  actual uuid[];
  expected uuid[];
begin
  if not row_security_active('public.customers') or not row_security_active('customer_search.name_keys')
    or has_function_privilege('anon', 'public.search_customer_names(uuid,text,integer)', 'execute') then
    raise exception 'Unexpected search privileges';
  end if;
  insert into public.customers(id,organization_id,name) values
    (first_id, org, needle),
    (second_id, org, 'mixedAA\*1234');
  for prefix in 0..6 loop
    update public.customers set name = repeat('é', prefix) || needle || ' tail'
      where id = first_id;
    select array_agg(id) into actual from public.search_customer_names(org, lower(needle));
    if actual is distinct from array[first_id] then
      raise exception 'Incorrect literal substring at offset %', prefix;
    end if;
  end loop;
  update public.customers set name = 'duplicate name' where id in (first_id, second_id);
  select array_agg(id order by name,id) into expected from public.customers
    where organization_id = org and name ilike '%duplicate name%';
  select array_agg(id) into actual from public.search_customer_names(org, 'duplicate name');
  if cardinality(actual) is distinct from 2 or actual is distinct from expected
    or (select id from public.search_customer_names(org, 'duplicate', 1)) is distinct from expected[1]
    or exists (select from public.search_customer_names(org, needle))
    or exists (select from public.search_customer_names(other, ''))
    or exists (select from customer_search.name_keys where organization_id <> org) then
    raise exception 'Incorrect ordering, count, short term, rename or tenant isolation';
  end if;
  begin
    insert into customer_search.name_keys values (first_id, org, 'invalid');
    raise exception 'Unexpected direct key write';
  exception when insufficient_privilege then null;
  end;
  delete from customer_search.name_keys where customer_id = first_id;
  if found then
    raise exception 'Unexpected direct key deletion';
  end if;
  delete from public.customers where id = second_id;
  if (select count(*) from public.search_customer_names(org, 'duplicate name')) <> 1 then
    raise exception 'Deleted customer still visible';
  end if;
end $$;

reset role;
insert into better_supabase.permission_overrides (tenant_id, role_id, permission_id, granted)
  select m.organization_id, m.role, p.id, false
  from public.memberships m cross join better_supabase.permissions p
  where m.organization_id = '00000000-0000-4000-8000-000000000001'
    and m.user_id = '00000000-0000-4000-8000-0000000000a1' and p.key = 'customers.read'
  on conflict (tenant_id, role_id, permission_id) do update set granted = false;
set local role authenticated;
do $$
declare org constant uuid := '00000000-0000-4000-8000-000000000001';
begin
  if better_supabase.can('tenant', org, 'customers.read')
    or exists (select from public.search_customer_names(org, 'duplicate name'))
    or exists (select from public.search_customer_names(org, ''))
    or exists (select from customer_search.name_keys) then
    raise exception 'Denied caller can still search';
  end if;
end $$;
rollback;
