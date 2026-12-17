begin;
select plan(9);

select is(
  (select jsonb_agg(better_supabase.search_normalize(v) order by n)
   from unnest(array[null, '', 'Plain Text', 'ÉLAN', 'e' || U&'\0301' || 'lan', 'Straße', 'Œuvre ø ł', 'ПРИВЕТ', 'ﬁ']) with ordinality as x(v, n)),
  '["", "", "plain text", "elan", "elan", "strasse", "oeuvre o l", "привет", "fi"]'::jsonb,
  'search_normalize folds case, accents, ligatures and combining marks'
);

select is(
  (select count(*)::int
   from (values ('Hôtel de la Mer'), ('e' || U&'\0301' || 'cole'), ('Ⅻ Ⅼ'), ('“quoted” – dash'), ('ASCII only'), ('Ünïcödé Æsir')) x(v)
   where better_supabase.search_normalize(v) is distinct from lower(extensions.unaccent('extensions.unaccent'::regdictionary, normalize(v, nfc)))),
  0,
  'search_normalize returns what unaccent over NFC returns'
);

create function pg_temp.plan_of(p_sql text)
returns text
language plpgsql
as $$
declare
  v_line text;
  v_plan text := '';
begin
  for v_line in execute 'explain (verbose, costs off) ' || p_sql loop
    v_plan := v_plan || v_line || E'\n';
  end loop;
  return v_plan;
end;
$$;

select ok(
  (select p.proconfig @> array['search_path=""'] and p.provolatile = 'i'
   from pg_proc p where p.oid = 'better_supabase.search_normalize(text)'::regprocedure),
  'search_normalize is immutable with a fixed search_path'
);

create temp table ranking_folded (v text);
insert into ranking_folded select 'Folded row ' || n from generate_series(1, 200) n;
create index ranking_folded_idx on ranking_folded using gin (better_supabase.search_normalize(v) extensions.gin_trgm_ops);
analyze ranking_folded;
set local enable_seqscan = off;
select matches(
  pg_temp.plan_of($$select * from ranking_folded where better_supabase.search_normalize(v) like '%row 17%'$$),
  'ranking_folded_idx',
  'an index on search_normalize serves a query on the same expression'
);
reset enable_seqscan;

insert into public.customers (id, organization_id, name)
values
  ('00000000-0000-4000-8000-00000000f101', '00000000-0000-4000-8000-000000000001', 'The Zorbleq Group'),
  ('00000000-0000-4000-8000-00000000f102', '00000000-0000-4000-8000-000000000001', 'Zorblaq'),
  ('00000000-0000-4000-8000-00000000f103', '00000000-0000-4000-8000-000000000001', 'Zorbleq Industries'),
  ('00000000-0000-4000-8000-00000000f104', '00000000-0000-4000-8000-000000000001', 'Zorbleq');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  (select jsonb_agg(h ->> 'title' order by n)
   from jsonb_array_elements(better_supabase.search('zorbleq', array['customer'])) with ordinality as x(h, n)),
  '["Zorbleq", "Zorbleq Industries", "The Zorbleq Group", "Zorblaq"]'::jsonb,
  'search ranks the exact title, then the prefix, then the word, then the trigram match'
);

select is(
  (select jsonb_agg(h ->> 'title' order by n)
   from jsonb_array_elements(better_supabase.search('ZÓRBLEQ', array['customer'])) with ordinality as x(h, n)),
  '["Zorbleq", "Zorbleq Industries", "The Zorbleq Group", "Zorblaq"]'::jsonb,
  'the tiers compare the normalized title and query'
);

select ok(
  (select bool_and((h ->> 'score')::numeric > 0)
   from jsonb_array_elements(better_supabase.search('zorbleq', array['customer'])) h),
  'search returns positive scores'
);

select is(
  (select jsonb_agg(i ->> 'title' order by n)
   from jsonb_array_elements(better_supabase.search_page('zorbleq', array['customer'], null, null, null, 10) -> 'items') with ordinality as x(i, n)),
  '["Zorbleq", "Zorbleq Industries", "The Zorbleq Group", "Zorblaq"]'::jsonb,
  'search_page ranks like search'
);

select is(
  (select jsonb_agg((i ->> 'score')::numeric order by n) = jsonb_agg((i ->> 'score')::numeric order by (i ->> 'score')::numeric desc)
   from jsonb_array_elements(better_supabase.search_page('zorbleq', array['customer'], null, null, null, 10) -> 'items') with ordinality as x(i, n)),
  true,
  'search_page returns the items in score order, so its cursor pages them'
);

select * from finish();
rollback;
