import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { serviceGrant } from "../shared.ts";

/**
 * `options.invalidateStatus` and `options.invalidateMetadataFlag`: `"pending"`
 * (default) marks invalidated documents pending and enqueues them on the embed
 * queue. `"stale"` applies only to a mapped documents table and leaves
 * reprocessing to the app.
 */
export function invalidationConfig(
  ctx: BlockSqlContext,
  hasMetadata: boolean,
): {
  readonly status: "pending" | "stale";
  readonly metadataFlag: string | undefined;
} {
  const rawStatus = ctx.option("invalidateStatus") ?? "pending";

  if (rawStatus !== "pending" && rawStatus !== "stale") {
    throw new TypeError(
      'blocks.knowledge.options.invalidateStatus must be "pending" or "stale"',
    );
  }

  if (rawStatus === "stale" && ctx.owns("documents")) {
    throw new TypeError(
      'blocks.knowledge.options.invalidateStatus: "stale" applies only to a mapped documents table',
    );
  }

  const rawFlag = ctx.option("invalidateMetadataFlag");

  if (
    rawFlag !== undefined &&
    (typeof rawFlag !== "string" ||
      rawFlag.trim() === "" ||
      rawFlag !== rawFlag.trim())
  ) {
    throw new TypeError(
      "blocks.knowledge.options.invalidateMetadataFlag must be a non-empty string",
    );
  }

  if (rawFlag !== undefined && !hasMetadata) {
    throw new TypeError(
      "blocks.knowledge.options.invalidateMetadataFlag needs the metadata column of the documents table",
    );
  }

  return { status: rawStatus, metadataFlag: rawFlag };
}

export interface KnowledgeModelRpcInput {
  ctx: BlockSqlContext;
  documents: string;
  chunks: string;
  d: {
    id: string;
    tenant: string;
    status: string;
    model: string;
    chunkCount: string;
    metadata: string;
    updatedAt: string;
  };
  c: { document: string; embedding: string; model: string; hash: string };
  hasDocChunkCount: boolean;
  hasChunkModel: boolean;
  hasChunkHash: boolean;
  status: (literal: string) => string;
  enqueue: (idExpr: string) => string;
  invalidation: {
    status: "pending" | "stale";
    metadataFlag: string | undefined;
  };
}

export function knowledgeModelRpcSql(input: KnowledgeModelRpcInput): string {
  const {
    ctx,
    documents,
    chunks,
    d,
    c,
    hasDocChunkCount,
    hasChunkModel,
    hasChunkHash,
    status,
    enqueue,
    invalidation,
  } = input;

  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;

  const effectiveModel = hasChunkModel
    ? `coalesce(t.${c.model}, x.${d.model})`
    : `x.${d.model}`;

  const clearChunkColumns = `${c.embedding} = null${hasChunkModel ? `, ${c.model} = null` : ""}${hasChunkHash ? `, ${c.hash} = null` : ""}`;

  const metadataPatch =
    invalidation.metadataFlag === undefined
      ? ""
      : `\n      ${d.metadata} = coalesce(x.${d.metadata}, '{}'::jsonb) || jsonb_build_object(${sqlString(invalidation.metadataFlag)}, true),`;

  const enqueueLoop =
    invalidation.status === "pending" && ctx.installed("queue")
      ? `
  foreach v_id in array coalesce(v_ids, array[]::uuid[]) loop${enqueue("v_id")}
  end loop;`
      : "";

  return `-- Clears the embeddings of a tenant's documents (all tenants when null)
-- that another model embedded, so the worker embeds them again.
create or replace function ${fn("reembed_knowledge")}(tenant ${id} default null, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    update ${documents} x set ${d.status} = ${status("'pending'")}, ${d.model} = reembed_knowledge.model, ${d.updatedAt} = now()
    where (reembed_knowledge.tenant is null or x.${d.tenant} = reembed_knowledge.tenant)
      and (reembed_knowledge.model is null or x.${d.model} is distinct from reembed_knowledge.model${hasChunkModel ? ` or exists (select 1 from ${chunks} p where p.${c.document} = x.${d.id} and p.${c.embedding} is not null and p.${c.model} is distinct from reembed_knowledge.model)` : ""})
      and ${hasDocChunkCount ? `x.${d.chunkCount} > 0` : `exists (select 1 from ${chunks} p where p.${c.document} = x.${d.id})`}
    returning x.${d.id}
  loop
    update ${chunks} t set ${clearChunkColumns} where t.${c.document} = v_id;${enqueue("v_id")}
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
${serviceGrant(`${fn("reembed_knowledge")}(${id}, text)`)}

-- Counts distinct documents with at least one stored vector, grouped by
-- embedding model.
create or replace function ${fn("count_knowledge_embedded_by_model")}(tenant ${id} default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(jsonb_build_object('model', m.model, 'documents', m.documents) order by m.model nulls last),
    '[]'::jsonb
  )
  from (
    select ${effectiveModel} as model,
      count(distinct x.${d.id})::integer as documents
    from ${documents} x
    join ${chunks} t on t.${c.document} = x.${d.id}
    where t.${c.embedding} is not null
      and (count_knowledge_embedded_by_model.tenant is null or x.${d.tenant} = count_knowledge_embedded_by_model.tenant)
    group by 1
  ) m
$$;
${serviceGrant(`${fn("count_knowledge_embedded_by_model")}(${id})`)}

-- Clears stored vectors matching source_model (or not matching target_model
-- when source_model is null) in one transaction and returns { documents, chunks }.
-- Retries are no-ops because only chunks with stored vectors are updated.
create or replace function ${fn("invalidate_knowledge_embeddings")}(
  tenant ${id} default null,
  source_model text default null,
  target_model text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_ids uuid[];
  v_id uuid;
  v_documents integer := 0;
  v_chunks integer := 0;
begin
  with cleared as (
    update ${chunks} t set ${clearChunkColumns}
    from ${documents} x
    where t.${c.document} = x.${d.id}
      and t.${c.embedding} is not null
      and (invalidate_knowledge_embeddings.tenant is null or x.${d.tenant} = invalidate_knowledge_embeddings.tenant)
      and (
        (invalidate_knowledge_embeddings.source_model is not null and ${effectiveModel} = invalidate_knowledge_embeddings.source_model)
        or (invalidate_knowledge_embeddings.source_model is null and (invalidate_knowledge_embeddings.target_model is null or ${effectiveModel} is distinct from invalidate_knowledge_embeddings.target_model))
      )
    returning t.${c.document} as document_id
  ),
  affected as (
    select distinct document_id from cleared
  ),
  updated as (
    update ${documents} x set
      ${d.status} = ${status(`'${invalidation.status}'`)},
      ${d.model} = invalidate_knowledge_embeddings.target_model,${metadataPatch}
      ${d.updatedAt} = now()
    from affected a
    where x.${d.id} = a.document_id
    returning x.${d.id} as id
  )
  select array(select id from updated), (select count(*)::integer from cleared)
  into v_ids, v_chunks;
  v_documents := coalesce(cardinality(v_ids), 0);${enqueueLoop}
  return jsonb_build_object('documents', v_documents, 'chunks', v_chunks);
end;
$$;
${serviceGrant(`${fn("invalidate_knowledge_embeddings")}(${id}, text, text)`)}`;
}

export function knowledgeChunkModelUpgradeSql(ctx: BlockSqlContext): string {
  if (!ctx.has("chunks", "model")) {
    return "";
  }

  const documents = ctx.table("documents");
  const chunks = ctx.table("chunks");
  const id = ctx.col("documents", "id");
  const docModel = ctx.col("documents", "model");
  const status = ctx.col("documents", "status");
  const updatedAt = ctx.col("documents", "updatedAt");
  const document = ctx.col("chunks", "document");
  const embedding = ctx.col("chunks", "embedding");
  const chunkModel = ctx.col("chunks", "model");

  const hash = ctx.has("chunks", "hash")
    ? `, ${ctx.col("chunks", "hash")} = null`
    : "";

  return `${ctx.owns("chunks") ? `alter table ${chunks} add column if not exists ${chunkModel} text;\n` : ""}update ${chunks} t set ${chunkModel} = x.${docModel}
from ${documents} x
where t.${document} = x.${id} and t.${embedding} is not null and t.${chunkModel} is null and x.${docModel} is not null;

with unpinned as (
  update ${chunks} t set ${embedding} = null${hash}, ${chunkModel} = null
  where t.${embedding} is not null and t.${chunkModel} is null
  returning t.${document} as id
)
update ${documents} x set ${status} = 'pending', ${updatedAt} = now()
where x.${id} in (select distinct u.id from unpinned u);`;
}

export function knowledgeDocumentModelUpgradeSql(ctx: BlockSqlContext): string {
  const documents = ctx.table("documents");
  const chunks = ctx.table("chunks");
  const id = ctx.col("documents", "id");
  const model = ctx.col("documents", "model");
  const status = ctx.col("documents", "status");
  const updatedAt = ctx.col("documents", "updatedAt");
  const document = ctx.col("chunks", "document");
  const embedding = ctx.col("chunks", "embedding");

  const hash = ctx.has("chunks", "hash")
    ? `, ${ctx.col("chunks", "hash")} = null`
    : "";

  return `with unpinned as (
  update ${documents} x set ${status} = 'pending', ${updatedAt} = now()
  where x.${model} is null and exists (select 1 from ${chunks} p where p.${document} = x.${id} and p.${embedding} is not null)
  returning x.${id} as id
)
update ${chunks} t set ${embedding} = null${hash} from unpinned u where t.${document} = u.id;`;
}
