create table public.projects (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  name text not null,
  owner_id uuid references auth.users (id),
  secret_token text
);

alter table public.projects enable row level security;

create table public.notes (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  project_id uuid references public.projects (id),
  body text,
  updated_at timestamptz not null default now()
);

alter table public.notes enable row level security;

grant all on public.notes to anon, authenticated;
