create table public.projects (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  name text not null,
  owner_id uuid references auth.users (id),
  secret_token text
);

alter table public.projects enable row level security;

create policy projects_select on public.projects for select to authenticated
  using (organization_id = any (array (select better_supabase.member_organization_ids ())));

create policy projects_write on public.projects for all to authenticated
  using (organization_id in (select better_supabase.tenant_ids_with ('projects.write')))
  with check (organization_id in (select better_supabase.tenant_ids_with ('projects.write')));

grant select, insert, update, delete on public.projects to authenticated;

create index projects_organization_idx on public.projects (organization_id);
