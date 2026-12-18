import type { BlockSqlContext } from "../context.ts";
import type { EmbeddingColumn } from "../embedding-column.ts";

import { raise, serviceGrant } from "../shared.ts";
import {
  efSearchSql,
  EXACT_SET_SIZE,
  nearestHitsSql,
  nearestSql,
} from "../vector-index.ts";

/** A SQL query as a PL/pgSQL string, for `execute`. */
const asText = (sql: string): string => `$query$${sql}$query$`;

/**
 * `probe_knowledge_recall`: how many of the true nearest chunks the vector part
 * of `knowledge_search` finds. Queries run through `execute`, because a cached
 * plan would keep using the index after it is turned off.
 */
export function knowledgeRecallSql(
  ctx: BlockSqlContext,
  embedding: EmbeddingColumn,
): string {
  const fn = ctx.fn("probe_knowledge_recall");
  const id = ctx.idType;
  const documents = ctx.table("documents");
  const chunks = ctx.table("chunks");
  const document = `t.${ctx.col("chunks", "document")}`;
  const index = `t.${ctx.col("chunks", "index")}`;
  const vector = `t.${ctx.col("chunks", "embedding")}`;

  const chunkModel = ctx.has("chunks", "model")
    ? `t.${ctx.col("chunks", "model")}`
    : undefined;

  const documentId = `x.${ctx.col("documents", "id")}`;
  const tenant = `x.${ctx.col("documents", "tenant")}`;
  const model = `x.${ctx.col("documents", "model")}`;
  const ef = efSearchSql("probe_knowledge_recall.ef_search");

  const searched = `select ${documentId} from ${documents} x where (${tenant} = $4 or ${tenant} is null) and ${model} = $5`;

  const search = {
    columns: [],
    from: `${chunks} t`,
    column: vector,
    query: "$1",
    where: `${vector} is not null${chunkModel ? ` and ${chunkModel} = $5` : ""} and (${document}, ${index}) <> ($2, $3)
      and ${document} in (${searched})`,
  };

  const setSize = ctx.has("documents", "chunkCount")
    ? `(select coalesce(sum(x.${ctx.col("documents", "chunkCount")}), 0) from ${documents} x where (${tenant} = $4 or ${tenant} is null) and ${model} = $5)`
    : `(select count(*) from (select 1 from ${chunks} t where ${document} = any(array(${searched})) limit ${String(EXACT_SET_SIZE + 1)}) c)`;

  const nearest = `select n.distance from vector_hits n order by n.distance limit $6`;

  const found = `with ${nearestHitsSql(embedding.target, { ...search, limit: "least($6 * 4, 400)", setSize })}
  ${nearest}`;

  const exact = `with vector_hits as (
    ${nearestSql({ ...embedding.target, index: "full" }, { ...search, limit: "$6" })}
  )
  ${nearest}`;

  return `-- How much of the true result the approximate index finds: takes a random
-- sample of stored chunks as queries, runs the vector part of
-- knowledge_search for each, and compares it with an exact search. recall_bps is the
-- average share of the k nearest chunks it found, worst_bps the lowest. A chunk
-- as near as the k-th counts, so duplicates don't lower it. index_used is false
-- for a tenant of up to ${String(EXACT_SET_SIZE)} chunks, which is searched exactly, and when
-- Postgres chose an exact plan by itself.
-- The exact half reads every chunk of the tenant, so run it off peak.
create or replace function ${fn}(tenant ${id} default null, sample integer default 50, k integer default 8, ef_search integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k integer := least(greatest(coalesce(probe_knowledge_recall.k, 8), 1), 100);
  v_row record;
  v_found double precision[];
  v_exact double precision[];
  v_share numeric;
  v_sampled integer := 0;
  v_total numeric := 0;
  v_worst numeric := 1;
  v_started timestamptz;
  v_index_ms numeric := 0;
  v_exact_ms numeric := 0;
  v_plan json;
  v_index_used boolean;
  v_scan text := current_setting('hnsw.iterative_scan', true);
  v_indexscan text := current_setting('enable_indexscan');
  ${ef.declare}
begin
  if probe_knowledge_recall.sample not between 1 and 1000 then
    ${raise("sample must be from 1 to 1000", "22023", "KNOWLEDGE_INVALID")}
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  ${ef.set}
  for v_row in
    select ${document} as document_id, ${index} as idx, ${vector} as embedding, ${model} as model
    from ${chunks} t join ${documents} x on ${documentId} = ${document}
    where ${vector} is not null and ${model} is not null${chunkModel ? ` and ${chunkModel} = ${model}` : ""}
      and (${tenant} = probe_knowledge_recall.tenant or ${tenant} is null)
    order by random()
    limit coalesce(probe_knowledge_recall.sample, 50)
  loop
    if v_plan is null then
      execute 'explain (format json) ' || ${asText(found)}
        into v_plan using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      execute 'select ' || ${asText(`${setSize} > ${String(EXACT_SET_SIZE)}`)}
        into v_index_used using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      v_index_used := v_index_used and position('${embedding.indexName}' in v_plan::text) > 0;
    end if;
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || ${asText(found)} || ') r'
      into v_found using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_index_ms := v_index_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', 'off', true);
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || ${asText(exact)} || ') r'
      into v_exact using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_exact_ms := v_exact_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', v_indexscan, true);
    continue when v_exact is null;
    select count(*)::numeric / cardinality(v_exact) into v_share
    from unnest(v_found) f(distance)
    where f.distance <= (select max(e.distance) from unnest(v_exact) e(distance));
    v_sampled := v_sampled + 1;
    v_total := v_total + v_share;
    v_worst := least(v_worst, v_share);
  end loop;
  ${ef.restore}
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return jsonb_build_object(
    'sampled', v_sampled,
    'k', v_k,
    'recall_bps', case when v_sampled > 0 then floor(v_total * 10000 / v_sampled)::integer end,
    'worst_bps', case when v_sampled > 0 then floor(v_worst * 10000)::integer end,
    'index_used', coalesce(v_index_used, false),
    'index_ms', case when v_sampled > 0 then round(v_index_ms / v_sampled, 2) end,
    'exact_ms', case when v_sampled > 0 then round(v_exact_ms / v_sampled, 2) end
  );
end;
$$;
${serviceGrant(`${fn}(${id}, integer, integer, integer)`)}`;
}
