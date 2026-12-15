create table public.notes (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  project_id uuid references public.projects (id),
  body text,
  updated_at timestamptz not null default now()
);

alter table public.notes enable row level security;

create policy notes_select on public.notes for select to authenticated
  using (better_supabase.can ('tenant', organization_id, 'notes.read'));

create policy notes_insert on public.notes for insert to authenticated
  with check (true);

grant all on public.notes to anon, authenticated;

create function public.note_count (org uuid)
  returns bigint
  language sql
  security definer
  as $$ select count(*) from public.notes where organization_id = org $$;

create function public.touch_note ()
  returns trigger
  language plpgsql
  as $$
begin
  new.updated_at := now();
  return new;
end
$$;

create trigger notes_touch before update on public.notes
  for each row execute function public.touch_note ();

create view public.note_summaries as
  select organization_id, count(*) as total from public.notes group by organization_id;
