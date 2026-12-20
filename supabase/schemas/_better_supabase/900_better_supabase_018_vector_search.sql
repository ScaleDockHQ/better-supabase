-- better-supabase module: vector-search
-- @bsb-block vector-search@3 managed
-- @bsb-hash sha256:f75a805598356dc0e51a2bce6aea55e6e5d58c54dacda67c261017dbf6d3aebd
-- search_<table>(query, k) for each table in vectorSearch: the k nearest rows the caller can read, with pgvector iterative index scans so RLS filters still return k rows. search_<table>_scores returns each row's rank, and its score only to the service role.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists vector with schema extensions;

-- Functions for the tables in `vectorSearch` (better-supabase.config.ts); `upgrade` rewrites them.
-- They are security invoker, so RLS (a tenant policy, say) filters the rows. A
-- caller who can read up to 10,000 of them gets an exact search. More go through
-- the index: hnsw.iterative_scan keeps scanning until k visible rows are found
-- (pgvector 0.8+), and when it gives up early every visible row is compared.

-- config.vectorSearch
-- notes.embedding (cosine)

create or replace function "public"."search_notes" (
  query     extensions.vector,
  k         integer           default 10,
  ef_search integer           default null
)
  returns setof "public"."notes"
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  perform set_config('hnsw.iterative_scan', 'strict_order', true);
  if ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(ef_search, 1), 1000)::text, true);
  end if;
  return query select t.* from (
  with index_hits as materialized (
    select t."id" as id, t."embedding" operator(extensions.<=>) query as distance
    from "public"."notes" t
    where t."embedding" is not null
      and (select count(*) from (select 1 from "public"."notes" t where t."embedding" is not null limit 10001) s) > 10000
    order by t."embedding" operator(extensions.<=>) query
    limit least(greatest(k, 1), 1000)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least(greatest(k, 1), 1000)
    union all
    select * from (
      select t."id" as id, t."embedding" operator(extensions.<=>) query as distance
      from "public"."notes" t
      where t."embedding" is not null
      order by (t."embedding" operator(extensions.<=>) query) + 0
      limit least(greatest(k, 1), 1000)
    ) e where (select count(*) from index_hits) < least(greatest(k, 1), 1000)
  ),
  vector_ranked as (
    select h.id, h.distance, row_number() over (order by h.distance) as rank from vector_hits h
  ),
  fused as (
    select v.id, 1 - v.distance as score from vector_ranked v
  )
  select f.id, f.score::double precision as score, row_number() over (order by f.score::double precision desc) as ord from fused f
  order by ord
  limit least(greatest(k, 1), 1000)
  ) r
  join "public"."notes" t on t."id" = r.id
  order by r.ord;
  if ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
end;
$$;

revoke execute
  on function "public"."search_notes"(extensions.vector, integer, integer)
  from public, anon;

grant execute
  on function "public"."search_notes"(extensions.vector, integer, integer)
  to authenticated, service_role;

-- The ids and ranks of the same search, best first, for db.$search({ score: true }).
-- The service role gets the score; a signed-in caller gets 1 / rank in its
-- place, so similarity scores can't be used to probe the stored vectors.
create or replace function "public"."search_notes_scores" (
  query     extensions.vector,
  k         integer           default 10,
  ef_search integer           default null
)
  RETURNS TABLE (
    id    jsonb,
    score double precision,
    rank  bigint
  )
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  perform set_config('hnsw.iterative_scan', 'strict_order', true);
  if ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(ef_search, 1), 1000)::text, true);
  end if;
  return query select to_jsonb(r.id), case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then r.score else 1.0::double precision / r.ord end, r.ord from (
  with index_hits as materialized (
    select t."id" as id, t."embedding" operator(extensions.<=>) query as distance
    from "public"."notes" t
    where t."embedding" is not null
      and (select count(*) from (select 1 from "public"."notes" t where t."embedding" is not null limit 10001) s) > 10000
    order by t."embedding" operator(extensions.<=>) query
    limit least(greatest(k, 1), 1000)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least(greatest(k, 1), 1000)
    union all
    select * from (
      select t."id" as id, t."embedding" operator(extensions.<=>) query as distance
      from "public"."notes" t
      where t."embedding" is not null
      order by (t."embedding" operator(extensions.<=>) query) + 0
      limit least(greatest(k, 1), 1000)
    ) e where (select count(*) from index_hits) < least(greatest(k, 1), 1000)
  ),
  vector_ranked as (
    select h.id, h.distance, row_number() over (order by h.distance) as rank from vector_hits h
  ),
  fused as (
    select v.id, 1 - v.distance as score from vector_ranked v
  )
  select f.id, f.score::double precision as score, row_number() over (order by f.score::double precision desc) as ord from fused f
  order by ord
  limit least(greatest(k, 1), 1000)
  ) r
  order by r.ord;
  if ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
end;
$$;

revoke execute
  on function "public"."search_notes_scores"(extensions.vector, integer, integer)
  from public, anon;

grant execute
  on function "public"."search_notes_scores"(extensions.vector, integer, integer)
  to authenticated, service_role;
