-- knowledge_search returns chunk_id and organization_id and takes
-- priority_order and ef_search, and probe_knowledge_recall measures the index. Run with `supabase test db`.
begin;
select plan(10);

-- The search names its audiences, so audiences, min_similarity, neighbours
-- and text_weight follow ef_search.
select has_function(
  'better_supabase', 'knowledge_search',
  array['uuid', 'extensions.vector', 'text', 'jsonb', 'integer', 'jsonb', 'uuid[]', 'boolean', 'text', 'integer',
    'text[]', 'double precision', 'integer', 'double precision'],
  'knowledge_search takes the audiences, the similarity floor, the neighbours and the text weight'
);
select hasnt_function(
  'better_supabase', 'knowledge_search',
  array['uuid', 'extensions.vector', 'text', 'jsonb', 'integer', 'jsonb', 'uuid[]', 'boolean', 'text', 'integer'],
  'the signature without audiences is gone'
);
select hasnt_function(
  'better_supabase', 'knowledge_search',
  array['uuid', 'extensions.vector', 'text', 'jsonb', 'integer', 'jsonb', 'uuid[]'],
  'the earlier signature is gone'
);

insert into better_supabase.knowledge_documents (id, tenant_id, scope, scope_id, title, status)
values ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-000000000001', 'organization',
  null, 'Refunds', 'ready');
insert into better_supabase.knowledge_chunks (document_id, idx, content)
values ('00000000-0000-4000-8000-0000000000d1', 0, 'refunds are paid in five days');

select is(
  (better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001', null, 'refunds', null, 8, null, null, false,
    audiences => '{internal}') -> 0) - 'score' - 'metadata',
  '{"idx":0,"title":"Refunds","source":null,"content":"refunds are paid in five days","context":null,"language":"simple","chunk_id":"00000000-0000-4000-8000-0000000000d1#0","similarity":null,"document_id":"00000000-0000-4000-8000-0000000000d1","collection_id":null,"organization_id":"00000000-0000-4000-8000-000000000001"}'::jsonb,
  'a hit carries the chunk id, the organization id, the language and no similarity without a query vector'
);

-- The recall probe, over 60 chunks with a vector each.
insert into better_supabase.knowledge_documents (id, tenant_id, scope, title, status, embedding_model)
values ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-000000000001', 'organization',
  'Vectors', 'ready', 'probe-v1');
insert into better_supabase.knowledge_chunks (document_id, idx, content, embedding, embedding_model)
select '00000000-0000-4000-8000-0000000000d2', i, 'chunk ' || i,
  (select array_agg(sin(i * d * 0.37) + cos((i + d) * 1.3) order by d) from generate_series(1, 1536) d)::real[]::extensions.vector,
  'probe-v1'
from generate_series(0, 59) i;

select is(
  better_supabase.probe_knowledge_recall('00000000-0000-4000-8000-000000000001', 20, 5) - 'index_ms' - 'exact_ms' - 'index_used',
  '{"k":5,"sampled":20,"recall_bps":10000,"worst_bps":10000}'::jsonb,
  'a small tenant is searched exactly, so nothing is missed'
);
select is(
  better_supabase.probe_knowledge_recall('00000000-0000-4000-8000-0000000000ff') ->> 'sampled', '0',
  'a tenant without vectors has nothing to sample'
);
select throws_ok(
  $$select better_supabase.probe_knowledge_recall(null, 0)$$,
  '22023', 'sample must be from 1 to 1000', 'the sample is bounded'
);
select is(
  (select current_setting('hnsw.ef_search') from better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001',
    (select embedding from better_supabase.knowledge_chunks where idx = 3 and embedding is not null),
    null, null, 3, null, null, true, 'probe-v1', 200, '{internal}')),
  '40', 'ef_search applies to one call'
);
select is(
  (better_supabase.knowledge_search(
    '00000000-0000-4000-8000-000000000001',
    (select embedding from better_supabase.knowledge_chunks where idx = 3 and embedding is not null),
    null, null, 3, null, null, true, 'probe-v1', 200, '{internal}') -> 0) ->> 'idx',
  '3', 'the nearest chunk of a stored vector is itself'
);
select ok(
  not has_function_privilege('authenticated',
    'better_supabase.probe_knowledge_recall(uuid, integer, integer, integer)', 'execute'),
  'only the service role probes the recall'
);

select * from finish();
rollback;
