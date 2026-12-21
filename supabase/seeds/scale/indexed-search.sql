-- Optional fixture for a dedicated scale stack. Install once after seeding.
begin;
lock table public.customers in share row exclusive mode;
create schema customer_search;
revoke all on schema customer_search from public, anon;
grant usage on schema customer_search to authenticated;

-- Every substring of length >= 13 contains a whole seven-character key
-- starting at a multiple of seven. Shorter terms use the original scan.
create function customer_search.keys(value text) returns setof text
language sql immutable strict security invoker set search_path = ''
as $$
  select distinct substr(lower(value), i, 7) collate "C"
  from generate_series(7, length(lower(value)) - 6, 7) as i
$$;

create table customer_search.name_keys (
  customer_id uuid not null,
  organization_id uuid not null,
  fragment text collate "C" not null
);
alter table customer_search.name_keys enable row level security;
revoke all on customer_search.name_keys from public, anon, authenticated;
grant select, insert, delete on customer_search.name_keys to authenticated;

create policy visible_customer on customer_search.name_keys for select to authenticated
  using (
    organization_id = (select better_supabase.current_tenant_id())
    and (select better_supabase.can('tenant', better_supabase.current_tenant_id(), 'customers.read'))
    and exists (
      select from public.customers c where c.id = customer_id and c.organization_id = name_keys.organization_id
    )
  );

-- A caller cannot add a false key or remove one the current name needs.
create policy valid_key on customer_search.name_keys for insert to authenticated
  with check (
    pg_trigger_depth() > 0 and exists (
      select from public.customers c where c.id = customer_id and c.organization_id = name_keys.organization_id
      and fragment in (select customer_search.keys(c.name))
    )
  );
create policy stale_key on customer_search.name_keys for delete to authenticated
  using (
    pg_trigger_depth() > 0 and exists (
      select from public.customers c where c.id = customer_id and c.organization_id = name_keys.organization_id
      and fragment not in (select customer_search.keys(c.name))
    )
  );

insert into customer_search.name_keys (customer_id, organization_id, fragment)
select c.id, c.organization_id, k
from public.customers c cross join lateral customer_search.keys(c.name) k;
-- Validate the backfill as a set instead of queuing a trigger per key.
alter table customer_search.name_keys
  add primary key (customer_id, fragment),
  add foreign key (customer_id, organization_id)
    references public.customers(id, organization_id) on delete cascade on update cascade;
create index name_keys_lookup on customer_search.name_keys (organization_id, fragment, customer_id);

create function customer_search.refresh_keys() returns trigger
language plpgsql security invoker set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' then
    delete from customer_search.name_keys
      where customer_id = new.id and fragment not in (select customer_search.keys(new.name));
    -- RLS can hide rows from DELETE. Never leave a previous name searchable.
    if not found and exists (
      select customer_search.keys(old.name) except select customer_search.keys(new.name)
    ) then
      raise exception 'Cannot refresh customer search keys' using errcode = '42501';
    end if;
  end if;
  insert into customer_search.name_keys (customer_id, organization_id, fragment)
    select new.id, new.organization_id, k from customer_search.keys(new.name) k
    on conflict do nothing;
  return new;
end
$$;
revoke execute on function customer_search.refresh_keys() from public, anon;
create trigger refresh_customer_keys_insert after insert on public.customers
  for each row execute function customer_search.refresh_keys();
create trigger refresh_customer_keys_update after update of name on public.customers
  for each row when (new.name is distinct from old.name)
  execute function customer_search.refresh_keys();

create function public.search_customer_names(tenant uuid, term text, page_size integer default 25)
returns table(id uuid, "organizationId" uuid, name text, status text)
language sql stable security invoker set search_path = ''
as $$
  with candidates as materialized (
    select distinct k.customer_id
    from customer_search.name_keys k
    where length(lower(term)) >= 13 and k.organization_id = tenant
      and k.fragment = any(array(select substr(lower(term), i, 7) from generate_series(1, 7) i))
  ), matches as (
    select c.id, c.organization_id, c.name, c.status
    from candidates k join public.customers c on c.id = k.customer_id
    where c.organization_id = tenant
    union all
    select c.id, c.organization_id, c.name, c.status
    from public.customers c
    where length(lower(term)) < 13 and c.organization_id = tenant
  )
  select m.id, m.organization_id, m.name, m.status
  from matches m
  where tenant = (select better_supabase.current_tenant_id())
    and (select better_supabase.can('tenant', tenant, 'customers.read'))
    and m.name ilike '%' || replace(replace(replace(term, '\', '\\'), '%', '\%'), '_', '\_') || '%'
  order by m.name, m.id
  limit page_size
$$;
revoke execute on function public.search_customer_names(uuid, text, integer) from public, anon;
grant execute on function public.search_customer_names(uuid, text, integer) to authenticated;
analyze customer_search.name_keys;
notify pgrst, 'reload schema';
commit;
