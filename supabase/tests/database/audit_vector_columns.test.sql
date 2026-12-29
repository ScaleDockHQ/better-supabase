-- Audit rows leave search vectors out. A table with an embedding of each
-- pgvector type and a generated tsvector is audited by row and by statement,
-- with no ignore list: the entries hold the other columns and no vector, for
-- a column added after the table was registered as well.
-- Run with `supabase test db`.
begin;
set local client_min_messages = warning;
select plan(11);

create function pg_temp.probe(name text) returns void language plpgsql as $$
begin
  execute format($sql$create table public.%I (
    id uuid primary key default gen_random_uuid(),
    organization_id uuid not null,
    body text not null,
    embedding extensions.vector(3),
    half extensions.halfvec(3),
    sparse extensions.sparsevec(3),
    tsv tsvector generated always as (to_tsvector('simple'::regconfig, body)) stored
  )$sql$, name);
end;
$$;

create function pg_temp.exercise(name text) returns void language plpgsql as $$
begin
  execute format($sql$insert into public.%I (organization_id, body, embedding, half, sparse)
    values ('00000000-0000-4000-8000-000000000001', 'first draft', '[1,0,0]', '[1,0,0]', '{1:1}/3')$sql$, name);
  execute format($sql$update public.%I set body = 'second draft', embedding = '[0,1,0]'$sql$, name);
  execute format($sql$update public.%I set embedding = '[0,0,1]', half = '[0,0,1]'$sql$, name);
  execute format($sql$alter table public.%I add column later extensions.vector(3)$sql$, name);
  execute format($sql$update public.%I set later = '[1,1,1]'$sql$, name);
  execute format($sql$delete from public.%I$sql$, name);
  set constraints all immediate;
end;
$$;

-- The entries of one probe table for one operation.
create function pg_temp.entries(name text, operation text)
returns setof better_supabase.audit_events language sql as $$
  select * from better_supabase.audit_events e
  where e.table_name = 'public.' || entries.name and e.op = entries.operation
$$;

select pg_temp.probe('audit_vector_rows');
select pg_temp.probe('audit_vector_statements');
select pg_temp.probe('audit_vector_ignored');

select is(
  better_supabase.audit_vector_columns('public.audit_vector_rows'),
  '{embedding,half,sparse,tsv}'::text[],
  'the vector columns of a table are its tsvector, vector, halfvec and sparsevec columns'
);
select is(
  better_supabase.audit_vector_columns('better_supabase.knowledge_chunks'),
  '{embedding,tsv}'::text[],
  'knowledge chunks have an embedding and a tsvector'
);
select ok(
  not has_function_privilege('authenticated', 'better_supabase.audit_vector_columns(regclass)', 'execute'),
  'signed-in users do not call the helper'
);

-- A row trigger.
select better_supabase.audit('public.audit_vector_rows');
select pg_temp.exercise('audit_vector_rows');

select is(
  (select array_agg(key order by key)
   from pg_temp.entries('audit_vector_rows', 'insert') e, jsonb_object_keys(e.new_record) key),
  '{body,id,organization_id}'::text[],
  'an insert entry holds every column but the vectors'
);
select is(
  (select jsonb_agg(e.changed) from pg_temp.entries('audit_vector_rows', 'update') e),
  '[["body"]]'::jsonb,
  'an update lists the changed columns without the vectors, and an update of vectors alone leaves no entry'
);
select is(
  (select count(*)::int from pg_temp.entries('audit_vector_rows', 'update') e
   where e.old_record ?| array['embedding', 'half', 'sparse', 'tsv', 'later']
      or e.new_record ?| array['embedding', 'half', 'sparse', 'tsv', 'later']),
  0,
  'an update entry holds no vector on either side'
);
select is(
  (select array_agg(key order by key)
   from pg_temp.entries('audit_vector_rows', 'delete') e, jsonb_object_keys(e.old_record) key),
  '{body,id,organization_id}'::text[],
  'a delete entry leaves out a vector column added after the table was registered'
);

-- A statement trigger.
select better_supabase.audit('public.audit_vector_statements', statement => true);
select pg_temp.exercise('audit_vector_statements');

select is(
  (select array_agg(key order by key)
   from pg_temp.entries('audit_vector_statements', 'insert') e, jsonb_object_keys(e.new_record) key),
  '{body,id,organization_id}'::text[],
  'a statement trigger leaves the vectors out of an insert entry'
);
select is(
  (select jsonb_agg(e.changed) from pg_temp.entries('audit_vector_statements', 'update') e),
  '[["body"]]'::jsonb,
  'a statement trigger leaves the vectors out of the changed columns'
);
select is(
  (select array_agg(key order by key)
   from pg_temp.entries('audit_vector_statements', 'delete') e, jsonb_object_keys(e.old_record) key),
  '{body,id,organization_id}'::text[],
  'a statement trigger leaves the vectors out of a delete entry'
);

-- An ignore list keeps working next to the vectors.
select better_supabase.audit('public.audit_vector_ignored', ignore => '{body}');
insert into public.audit_vector_ignored (organization_id, body, embedding)
values ('00000000-0000-4000-8000-000000000001', 'third draft', '[1,0,0]');
set constraints all immediate;

select is(
  (select array_agg(key order by key)
   from pg_temp.entries('audit_vector_ignored', 'insert') e, jsonb_object_keys(e.new_record) key),
  '{id,organization_id}'::text[],
  'the ignore list of a table and its vectors are both left out'
);

select * from finish();
rollback;
