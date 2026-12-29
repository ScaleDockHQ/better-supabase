import type { BlockSqlContext } from "../context.ts";
import type { EmbeddingColumn } from "../embedding-column.ts";

import { raise, userGrant } from "../shared.ts";
import {
  efSearchSql,
  EXACT_SET_SIZE,
  nearestHitsSql,
} from "../vector-index.ts";
import {
  collectionPriority,
  collectionSearched,
  DEFAULT_AUDIENCE,
  priorityDirection,
} from "./knowledge-collections.ts";
import { relaxedQuerySql } from "./knowledge-text-search.ts";
import { asText } from "./over-app.ts";

/** The most chunks on each side of a hit that `neighbours` returns. */
const MAX_NEIGHBOURS = 5;

export interface KnowledgeSearchInput {
  readonly ctx: BlockSqlContext;
  readonly embedding: EmbeddingColumn;
  /** The quoted document columns; one the table lacks is empty. */
  readonly d: Readonly<Record<string, string>>;
  /** The quoted chunk columns; one the table lacks is empty. */
  readonly c: Readonly<Record<string, string>>;
  readonly doc: (
    column: "chunkCount" | "collection" | "metadata" | "source",
  ) => boolean;
  readonly chunk: (
    column: "context" | "language" | "metadata" | "model",
  ) => boolean;
  /** Whether a chunk has a uuid of its own (`options.chunkIds`). */
  readonly uuidChunks: boolean;
  readonly subjectColumns: boolean;
  readonly languages: readonly string[];
  /** The tsvector of the chunk `row`. */
  readonly tsv: (row: string) => string;
}

/**
 * `knowledge_search`: hybrid search over the chunks the caller can read, for
 * the audiences the caller names.
 */
export function knowledgeSearchSql(input: KnowledgeSearchInput): string {
  const { ctx, embedding, d, c, doc, chunk, uuidChunks, languages, tsv } =
    input;

  const id = ctx.idType;
  const fn = ctx.fn("knowledge_search");
  const documents = ctx.table("documents");
  const chunks = ctx.table("chunks");
  const collected = doc("collection");
  const ef = efSearchSql("knowledge_search.ef_search");
  const direction = priorityDirection(ctx);

  // knowledge_search filters documents twice: once for the text half and the
  // titles, and once inside the vector half. Reading the filtered documents from
  // a CTE there hides their statistics, and the planner then sorts every chunk
  // instead of using the vector index.
  const searched = `(x.${d["tenant"]} = knowledge_search.tenant or x.${d["tenant"]} is null)${
    collected
      ? `
      and ${collectionSearched(ctx, `x.${d["collection"]}`, "knowledge_search.audiences")}
      and (knowledge_search.collections is null or x.${d["collection"]} = any(knowledge_search.collections))`
      : `
      and '${DEFAULT_AUDIENCE}' = any(knowledge_search.audiences)
      and knowledge_search.collections is null`
  }
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = ${asText(ctx, "documents", `x.${d["scope"]}`)}${
          input.subjectColumns
            ? `
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x.${d["scopeId"]})
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x.${d["subjectType"]}) and (s.value ->> 'id' is null or s.value ->> 'id' = x.${d["subjectId"]})))`
            : `
          and (s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x.${d["scopeId"]})`
        }
      ))
      and (knowledge_search.filter is null${doc("metadata") ? ` or x.${d["metadata"]} @> knowledge_search.filter` : ""})`;

  const modelDocuments =
    "select docs.id from docs where docs.model = knowledge_search.model";

  const sameModel = chunk("model")
    ? ` and t.${c["model"]} = knowledge_search.model`
    : "";

  const language = chunk("language")
    ? asText(ctx, "chunks", `t.${c["language"]}`)
    : `'${languages[0] ?? "simple"}'`;

  const chunkId = (row: string): string =>
    uuidChunks
      ? `${row}.${c["id"]}::text`
      : `${row}.${c["document"]}::text || '#' || ${row}.${c["index"]}::text`;

  const signature = `${id}, ${embedding.type}, text, jsonb, integer, jsonb, uuid[], boolean, text, integer`;

  return `-- Hybrid search over the chunks the caller can read: the vector and the
-- full-text rankings fused with reciprocal rank fusion (k = 60), or their
-- scores with text_weight. Up to
-- ${String(EXACT_SET_SIZE)} searched chunks are all compared. More go through the index, whose
-- iterative scan gives up after hnsw.max_scan_tuples rows of every tenant, so
-- they are compared as well when it finds too few. scopes is a
-- list of {"scope", "id"} objects ({"scope": "subject", "type", "id"} for a
-- record), or {"items": list}; null searches every scope. collections limits it to those collections. System documents count
-- in every tenant, disabled collections in none, and a collection with a
-- ${direction === "asc" ? "lower" : "higher"} priority ranks its chunks first, or ranks them by score alone when
-- priority_order is false.
-- audiences names who the answer is for. Only collections with one of those
-- audiences are read, and a document outside any collection counts as
-- '${DEFAULT_AUDIENCE}'. The filter holds for every caller, the service role
-- included, and a search that names no audience fails with
-- KNOWLEDGE_AUDIENCE_REQUIRED.
-- The text half matches a chunk that holds any term of the query, in the
-- chunk's own language, and ranks by cover density. With a query embedding a
-- text hit needs at least half of the terms. Stop words of every configured
-- language are dropped from the query first.
-- Returns a JSON array of {document_id, idx, chunk_id, organization_id,
-- collection_id, content, context, language, metadata, title, source, score,
-- similarity}; chunk_id is ${uuidChunks ? "the chunk's uuid" : "the document id and idx joined by '#'"}, and organization_id is null for a
-- system document. similarity is the cosine similarity to the query
-- embedding, or null when the chunk has no vector of the query's model; a hit
-- whose similarity is known and below min_similarity is dropped. neighbours
-- adds to each hit the chunks up to that many places before and after it in
-- its document, as {idx, chunk_id, content}, at most ${String(MAX_NEIGHBOURS)} each way.
-- text_weight fuses scores instead of ranks when the search has a query
-- embedding: score is the similarity plus text_weight (0 to 1) times the share
-- of the query's terms the chunk holds. Rank fusion lets the best text hit
-- pass a closer vector hit; score fusion keeps the vector order unless the
-- text difference outweighs the similarity difference.
-- The custom plan setting lets the planner fold the null
-- collections parameter, so the collection filter can use its index. A
-- query embedding needs the model that made it: only chunks of documents
-- embedded by that model are compared, since vectors of two models live in
-- different spaces. ef_search sets hnsw.ef_search for this call: a higher value
-- finds more of the true neighbours and takes longer.
drop function if exists ${fn}(${id}, ${embedding.type}, text, jsonb, integer, jsonb);
drop function if exists ${fn}(${id}, ${embedding.type}, text, jsonb, integer, jsonb, uuid[]);
drop function if exists ${fn}(${id}, ${embedding.type}, text, jsonb, integer, jsonb, uuid[], boolean);
drop function if exists ${fn}(${id}, ${embedding.type}, text, jsonb, integer, jsonb, uuid[], boolean, text);
drop function if exists ${fn}(${signature});
create or replace function ${fn}(
  tenant ${id},
  query_embedding ${embedding.type} default null,
  query_text text default null,
  scopes jsonb default null,
  k integer default 8,
  filter jsonb default null,
  collections uuid[] default null,
  priority_order boolean default true,
  model text default null,
  ef_search integer default null,
  audiences text[] default null,
  min_similarity double precision default null,
  neighbours integer default 0,
  text_weight double precision default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
set plan_cache_mode = force_custom_plan
as $$
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_candidates integer := least(greatest(knowledge_search.k, 1) * 4, 400);
  v_scopes jsonb := case when jsonb_typeof(knowledge_search.scopes) = 'object' then knowledge_search.scopes -> 'items' else knowledge_search.scopes end;
  v_neighbours integer := least(greatest(coalesce(knowledge_search.neighbours, 0), 0), ${String(MAX_NEIGHBOURS)});
  v_text_weight double precision := case when knowledge_search.query_embedding is not null and knowledge_search.text_weight is not null then least(greatest(knowledge_search.text_weight, 0), 1) end;
  v_rows jsonb;
  ${ef.declare}
begin
  if coalesce(cardinality(knowledge_search.audiences), 0) = 0 then
    ${raise("a knowledge search names the audiences it answers for", "22023", "KNOWLEDGE_AUDIENCE_REQUIRED")}
  end if;
  if knowledge_search.query_embedding is not null and knowledge_search.model is null then
    ${raise("a query embedding needs the model that made it", "22023", "KNOWLEDGE_MODEL_REQUIRED")}
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  ${ef.set}
  with docs as materialized (
    select x.${d["id"]} as id, x.${d["tenant"]} as doc_tenant, x.${d["title"]} as title, ${doc("source") ? `x.${d["source"]}` : "null::text"} as source, ${collected ? `x.${d["collection"]}` : "null::uuid"} as collection_id, x.${d["model"]} as model, ${doc("chunkCount") ? `x.${d["chunkCount"]} as chunks, ` : ""}${collected ? collectionPriority(ctx, `x.${d["collection"]}`) : "0"} as priority from ${documents} x
    where ${searched}
  ),
  ${nearestHitsSql(embedding.target, {
    columns: [
      [`t.${c["document"]}`, "document_id"],
      [`t.${c["index"]}`, "idx"],
    ],
    from: `${chunks} t`,
    column: `t.${c["embedding"]}`,
    query: "knowledge_search.query_embedding",
    where: `knowledge_search.query_embedding is not null and t.${c["embedding"]} is not null${sameModel}
      and t.${c["document"]} in (select x.${d["id"]} from ${documents} x where ${searched} and x.${d["model"]} = knowledge_search.model)`,
    limit: "v_candidates",
    ...(doc("chunkCount")
      ? {
          setSize:
            "(select coalesce(sum(docs.chunks), 0) from docs where docs.model = knowledge_search.model)",
        }
      : {}),
    exactWhere: `knowledge_search.query_embedding is not null and t.${c["embedding"]} is not null${sameModel}
      and t.${c["document"]} = any(array(${modelDocuments}))`,
  })},
  vector_ranked as (
    select h.document_id, h.idx, h.distance, row_number() over (order by h.distance, h.document_id, h.idx) as rank from vector_hits h
  ),
  ${relaxedQuerySql(languages, "knowledge_search.query_text")},
  text_hits as materialized (
    select t.${c["document"]} as document_id, t.${c["index"]} as idx, ts_rank_cd(${tsv("t")}, q.query, 1) as text_score,
      held.terms::double precision / cardinality(q.term_queries) as coverage
    from ${chunks} t join queries q on q.language = ${language}
    cross join lateral (
      select count(*) as terms from unnest(q.term_queries) term(query) where ${tsv("t")} @@ term.query
    ) held
    where ${tsv("t")} @@ q.query
      and t.${c["document"]} in (select docs.id from docs)
      and (knowledge_search.query_embedding is null or held.terms * 2 >= cardinality(q.term_queries))
    order by text_score desc, document_id, idx
    limit v_candidates
  ),
  text_ranked as (
    select x.document_id, x.idx, x.coverage, row_number() over (order by x.text_score desc, x.document_id, x.idx) as rank from text_hits x
  ),
  fused as (
    select coalesce(v.document_id, x.document_id) as document_id, coalesce(v.idx, x.idx) as idx, v.distance, coalesce(x.coverage, 0) as coverage,
      coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as rank_score
    from vector_ranked v full join text_ranked x on x.document_id = v.document_id and x.idx = v.idx
  ),
  scored as (
    select f.document_id, f.idx, f.rank_score, f.coverage, ${chunkId("t")} as chunk_id, t.${c["content"]} as content, ${chunk("context") ? `t.${c["context"]}` : "null::text"} as context, ${language} as language,
      ${chunk("metadata") ? `t.${c["metadata"]}` : "'{}'::jsonb"} as metadata, docs.title, docs.source, docs.collection_id, docs.doc_tenant,
      case when knowledge_search.priority_order then docs.priority else 0 end as rank_priority,
      case when knowledge_search.query_embedding is not null and t.${c["embedding"]} is not null${sameModel} and docs.model = knowledge_search.model
        then (1 - coalesce(f.distance, t.${c["embedding"]} ${embedding.distance} knowledge_search.query_embedding))::double precision end as similarity
    from fused f
    join ${chunks} t on t.${c["document"]} = f.document_id and t.${c["index"]} = f.idx
    join docs on docs.id = f.document_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('document_id', r.document_id, 'idx', r.idx, 'chunk_id', r.chunk_id, 'organization_id', r.doc_tenant, 'collection_id', r.collection_id, 'content', r.content, 'context', r.context, 'language', r.language, 'metadata', r.metadata, 'title', r.title, 'source', r.source, 'score', r.score, 'similarity', r.similarity)
    || case when v_neighbours > 0 then jsonb_build_object('neighbours', (
      select coalesce(jsonb_agg(jsonb_build_object('idx', n.${c["index"]}, 'chunk_id', ${chunkId("n")}, 'content', n.${c["content"]}) order by n.${c["index"]}), '[]')
      from ${chunks} n
      where n.${c["document"]} = r.document_id and n.${c["index"]} between r.idx - v_neighbours and r.idx + v_neighbours and n.${c["index"]} <> r.idx
    )) else '{}'::jsonb end
    order by r.rank_priority ${direction}, r.score desc, r.document_id, r.idx), '[]')
  into v_rows
  from (
    select s.*, (case when v_text_weight is null then s.rank_score else coalesce(s.similarity, 0) + v_text_weight * s.coverage end)::double precision as score
    from scored s
    where s.similarity is null or s.similarity >= coalesce(knowledge_search.min_similarity, -1)
    order by s.rank_priority ${direction}, score desc, s.document_id, s.idx
    limit least(greatest(knowledge_search.k, 1), 100)
  ) r;
  ${ef.restore}
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
  return v_rows;
end;
$$;
${userGrant(`${fn}(${signature}, text[], double precision, integer, double precision)`)}`;
}
