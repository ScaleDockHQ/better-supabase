-- audit(redact_when, skip_when): the redact columns are masked only on rows the
-- redact_when function answers true for, and a row skip_when answers true for
-- writes no entry.
begin;
select plan(4);

create table public.pgtap_audit_people (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  source text not null
);

create function public.pgtap_audit_external(old_row jsonb, new_row jsonb)
returns boolean language sql immutable
as $$ select coalesce(new_row, old_row) ->> 'source' is distinct from 'internal' $$;

create function public.pgtap_audit_draft(old_row jsonb, new_row jsonb)
returns boolean language sql immutable
as $$ select coalesce(new_row, old_row) ->> 'source' = 'draft' $$;

select lives_ok(
  $$select better_supabase.audit(
    'public.pgtap_audit_people',
    redact => '{name}',
    redact_when => 'public.pgtap_audit_external(jsonb, jsonb)',
    skip_when => 'public.pgtap_audit_draft(jsonb, jsonb)'
  )$$,
  'audit takes redact_when and skip_when'
);

insert into public.pgtap_audit_people (name, source)
values ('Ada', 'internal'), ('Bob', 'partner'), ('Cy', 'draft');

select is(
  (select new_record ->> 'name' from better_supabase.audit_events
    where table_name = 'public.pgtap_audit_people' and new_record ->> 'source' = 'internal'),
  'Ada',
  'an internal row keeps its name'
);
select is(
  (select new_record ->> 'name' from better_supabase.audit_events
    where table_name = 'public.pgtap_audit_people' and new_record ->> 'source' = 'partner'),
  '[redacted]',
  'an external row has its name masked'
);
select is(
  (select count(*)::int from better_supabase.audit_events
    where table_name = 'public.pgtap_audit_people' and new_record ->> 'source' = 'draft'),
  0,
  'a row skip_when answers true for writes no entry'
);

select * from finish();
rollback;
