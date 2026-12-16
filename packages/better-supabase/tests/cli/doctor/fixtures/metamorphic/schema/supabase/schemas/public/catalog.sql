-- Two tables that share nothing, so their statements commute.
create table public.tags (
  id bigint generated always as identity primary key,
  organization_id uuid not null,
  label text not null
);

create table public.colors (
  id bigint generated always as identity primary key,
  hex text not null check (hex ~ '^#[0-9a-f]{6}$')
);

alter table public.tags enable row level security;

create policy tags_read on public.tags for select to authenticated
  using (organization_id in (select better_supabase.member_organization_ids ()));

grant select on public.colors to anon, authenticated;

create index tags_label_idx on public.tags (label);

create function public.color_count ()
  returns bigint
  language sql
  security definer
  as $$ select count(*) from public.colors $$;

revoke execute on function public.color_count () from public;

create type public.shade as enum ('light', 'dark');

comment on table public.colors is 'Colors anyone may read.';
