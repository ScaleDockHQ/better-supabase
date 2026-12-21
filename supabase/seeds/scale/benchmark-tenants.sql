insert into public.organizations (id, name, slug)
select ('ba5e0000-0000-4000-9000-' || lpad(to_hex(g), 12, '0'))::uuid,
       'Customer benchmark ' || g, 'bsb-customer-benchmark-' || g
from generate_series({{from}}, {{to}}) g
on conflict (id) do nothing;

insert into public.memberships (organization_id, user_id, role)
select o.id, '00000000-0000-4000-8000-0000000000a1', r.id
from generate_series({{from}}, {{to}}) g
join public.organizations o on o.slug = 'bsb-customer-benchmark-' || g
  and o.id = ('ba5e0000-0000-4000-9000-' || lpad(to_hex(g), 12, '0'))::uuid
join better_supabase.roles r on r.key = 'owner'
on conflict (organization_id, user_id) do nothing;
