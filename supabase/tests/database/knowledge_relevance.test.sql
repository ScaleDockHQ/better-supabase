-- How knowledge_search matches and ranks: any term of the question in the
-- language of the chunk, half of the terms next to a query vector, the vector
-- similarity with a floor, the neighbours of a hit and the context of a chunk.
-- The fixture configures the languages simple, english and dutch.
-- Run with `supabase test db`.
begin;
select plan(21);

-- Vectors with a 1 at the given positions: (1) and (2) are at a right angle,
-- (1) and (1, 2) have a cosine similarity of 0.7071.
create function pg_temp.vec(variadic ones integer[])
returns extensions.vector language sql as $$
  select (select array_agg(case when d = any(ones) then 1 else 0 end order by d)
    from generate_series(1, 1536) d)::real[]::extensions.vector
$$;

insert into better_supabase.knowledge_documents (id, tenant_id, scope, title, status, embedding_model) values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-000000000001', 'organization', 'Leave', 'ready', 'm1'),
  ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-000000000001', 'organization', 'Boeken', 'ready', null),
  ('00000000-0000-4000-8000-0000000000d3', '00000000-0000-4000-8000-000000000001', 'organization', 'Handbook', 'ready', null);

insert into better_supabase.knowledge_chunks (document_id, idx, content, embedding, embedding_model) values
  ('00000000-0000-4000-8000-0000000000d1', 0, 'holiday allowance is twenty five days', pg_temp.vec(1), 'm1'),
  ('00000000-0000-4000-8000-0000000000d1', 1, 'parental leave runs for sixteen weeks', pg_temp.vec(1, 2), 'm1'),
  ('00000000-0000-4000-8000-0000000000d1', 2, 'the office closes at six', pg_temp.vec(2), 'm1'),
  ('00000000-0000-4000-8000-0000000000d1', 3, 'parking is behind the building', pg_temp.vec(3), 'm1');
insert into better_supabase.knowledge_chunks (document_id, idx, content, language) values
  ('00000000-0000-4000-8000-0000000000d2', 0, 'de boeken worden maandag geleverd', 'dutch'),
  ('00000000-0000-4000-8000-0000000000d2', 1, 'de boeken worden dinsdag geleverd', 'simple');
insert into better_supabase.knowledge_chunks (document_id, idx, content, context) values
  ('00000000-0000-4000-8000-0000000000d3', 0, 'Twenty days a year, five more after ten years.', 'Handbook > Sabbatical');

-- The "document#idx" ids of the hits, in the order of the search.
create function pg_temp.ids(hits jsonb) returns text language sql as $$
  select coalesce(string_agg(right(hit.value ->> 'document_id', 2) || '#' || (hit.value ->> 'idx'), ',' order by hit.ordinality), '')
  from jsonb_array_elements(hits) with ordinality hit
$$;

-- Languages.
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', null, 'boek', audiences => '{internal}')),
  'd2#0',
  'a chunk is matched in its own language: the Dutch chunk holds the stem, the simple one does not'
);
select is(
  better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', null, 'boek', audiences => '{internal}') -> 0 ->> 'language',
  'dutch',
  'a hit carries its language'
);
select throws_ok(
  $$insert into better_supabase.knowledge_chunks (document_id, idx, content, language)
    values ('00000000-0000-4000-8000-0000000000d2', 2, 'ein Buch', 'german')$$,
  '23514', null,
  'a chunk takes only a configured language'
);
select throws_ok(
  $$select better_supabase.write_knowledge_chunks('00000000-0000-4000-8000-0000000000d2',
    '[{"content":"ein Buch","language":"german"}]', 'ready')$$,
  '22023', null,
  'write_knowledge_chunks refuses a language the block does not know'
);

-- Any term, without a query vector.
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', null, 'how long is parental leave for a unicorn', audiences => '{internal}')),
  'd1#1',
  'text search matches a chunk that holds some of the terms'
);
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', null, 'unicorn zebra', audiences => '{internal}')),
  '',
  'a question with no term in any chunk has no hit'
);
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', null, $$it's "quoted" \ and: (odd) | & ! <-> input'$$, audiences => '{internal}')),
  '',
  'punctuation and operators in a question are words, not a query'
);

-- The context of a chunk.
select is(
  better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', null, 'sabbatical', audiences => '{internal}') -> 0 ->> 'context',
  'Handbook > Sabbatical',
  'the context is searched with the content and returned next to it'
);
select is(
  better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', null, 'sabbatical', audiences => '{internal}') -> 0 ->> 'content',
  'Twenty days a year, five more after ten years.',
  'the content of a hit stays the text of the chunk'
);

-- The similarity and its floor.
select is(
  (select jsonb_agg(round((hit ->> 'similarity')::numeric, 2))
   from jsonb_array_elements(better_supabase.knowledge_search(
     '00000000-0000-4000-8000-000000000001', pg_temp.vec(1), null, null, 3, model => 'm1', audiences => '{internal}')) hit),
  '[1.00, 0.71, 0.00]'::jsonb,
  'a hit carries the cosine similarity of its vector'
);
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', pg_temp.vec(1), null, model => 'm1', audiences => '{internal}',
    min_similarity => 0.5)),
  'd1#0,d1#1',
  'min_similarity drops the hits under the floor'
);
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', pg_temp.vec(4), null, model => 'm1', audiences => '{internal}',
    min_similarity => 0.5)),
  '',
  'a question far from every chunk has no hit'
);
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', pg_temp.vec(1), 'office parking', k => 2, model => 'm1',
    audiences => '{internal}', min_similarity => 0.5)),
  'd1#0,d1#1',
  'the floor applies before k, so a dropped text match does not take a place'
);

-- Next to a query vector a text match needs half of the terms.
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', pg_temp.vec(4), 'sabbatical unicorn zebra', model => 'm1',
    audiences => '{internal}', min_similarity => 0.5)),
  '',
  'one term of three is not a text match next to a vector'
);
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', pg_temp.vec(4), 'sabbatical handbook zebra', model => 'm1',
    audiences => '{internal}', min_similarity => 0.5)),
  'd3#0',
  'two terms of three are, and a chunk without a vector has no similarity to drop it by'
);
select is(
  better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', pg_temp.vec(4), 'sabbatical handbook zebra', model => 'm1',
    audiences => '{internal}', min_similarity => 0.5) -> 0 -> 'similarity',
  'null'::jsonb,
  'the similarity of a chunk without a vector is null'
);

-- Rank fusion against the text weight.
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', pg_temp.vec(1), 'parental leave', k => 2, model => 'm1',
    audiences => '{internal}')),
  'd1#1,d1#0',
  'rank fusion puts the chunk in both lists first'
);
select is(
  pg_temp.ids(better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', pg_temp.vec(1), 'parental leave', k => 2, model => 'm1',
    audiences => '{internal}', text_weight => 0.1)),
  'd1#0,d1#1',
  'a text weight keeps the closer vector first unless the text outweighs the distance'
);
select is(
  round((better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', pg_temp.vec(1), 'parental leave', k => 2, model => 'm1',
    audiences => '{internal}', text_weight => 0.1) -> 1 ->> 'score')::numeric, 3),
  0.807,
  'the score is the similarity plus the weight times the share of terms held'
);

-- Neighbours.
select is(
  better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', null, 'parental', audiences => '{internal}', neighbours => 1) -> 0 -> 'neighbours',
  '[{"idx":0,"content":"holiday allowance is twenty five days","chunk_id":"00000000-0000-4000-8000-0000000000d1#0"},{"idx":2,"content":"the office closes at six","chunk_id":"00000000-0000-4000-8000-0000000000d1#2"}]'::jsonb,
  'neighbours adds the chunks before and after a hit, of the same document'
);
select ok(
  not (better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', null, 'parental', audiences => '{internal}') -> 0) ? 'neighbours',
  'a search without neighbours returns none'
);

select * from finish();
rollback;
