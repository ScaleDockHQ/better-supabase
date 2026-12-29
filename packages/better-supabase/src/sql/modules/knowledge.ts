import type { BlockSqlContext, BlockSqlNames } from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { embeddingColumn } from "../embedding-column.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  raise,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  revokeTable,
} from "../shared.ts";
import { subjectReadable, subjectsOption } from "../subjects.ts";
import { vectorIndexSql } from "../vector-index.ts";
import { registryReadable } from "./attachments-app.ts";
import {
  COLLECTION_GRANTS,
  COLLECTIONS,
  collectionReadable,
  knowledgeCollectionsSql,
} from "./knowledge-collections.ts";
import { autoEmbedSql } from "./knowledge-embed.ts";
import {
  invalidationConfig,
  knowledgeChunkModelUpgradeSql,
  knowledgeDocumentModelUpgradeSql,
  knowledgeModelRpcSql,
} from "./knowledge-models.ts";
import { knowledgeDocumentPage } from "./knowledge-pages.ts";
import { QUALITY_TABLES, qualitySql } from "./knowledge-quality.ts";
import { knowledgeRecallSql } from "./knowledge-recall.ts";
import { knowledgeSearchSql } from "./knowledge-search.ts";
import { chunkTextSql, textSearchLanguages } from "./knowledge-text-search.ts";
import { knowledgeSearchUpgradeSql } from "./knowledge-upgrades.ts";
import { asText } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

const DOCUMENTS = {
  id: "id",
  tenant: "tenant_id",
  owner: "owner_id",
  scope: "scope",
  scopeId: "scope_id",
  file: "file_id",
  title: "title",
  source: "source",
  metadata: "metadata",
  status: "status",
  error: "error",
  chunkCount: "chunk_count",
  model: "embedding_model",
  collection: "collection_id",
  subjectType: "subject_type",
  subjectId: "subject_id",
  createdAt: "created_at",
  updatedAt: "updated_at",
  driveNode: "drive_node_id",
} as const;

const CHUNKS = {
  id: "id",
  document: "document_id",
  index: "idx",
  content: "content",
  context: "context",
  language: "language",
  tokens: "token_count",
  embedding: "embedding",
  model: "embedding_model",
  hash: "embedding_hash",
  metadata: "metadata",
  tsv: "tsv",
} as const;

const NAMES: BlockSqlNames = {
  entities: {
    knowledge_document: {
      table: "documents",
      singular: "knowledge_document",
      primary: true,
    },
  },
  options: [
    "dimensions",
    "index",
    "rescore",
    "type",
    "textSearch",
    "languages",
    "embedQueue",
    "ingestQueue",
    "autoEmbed",
    "priorityDirection",
    "chunkIds",
    "driveNodes",
    "invalidateStatus",
    "invalidateMetadataFlag",
  ],
  tables: {
    documents: {
      name: "knowledge_documents",
      columns: DOCUMENTS,
      optional: [
        "file",
        "source",
        "metadata",
        "error",
        "chunkCount",
        "collection",
        "subjectType",
        "subjectId",
        "createdAt",
        "driveNode",
      ],
      typed: ["scope", "status"],
      app: {},
      lifecycle: { user: "owner", tenant: "tenant" },
    },
    ...QUALITY_TABLES,
    collections: {
      name: "knowledge_collections",
      columns: COLLECTIONS,
      app: {},
      lifecycle: { tenant: "tenant" },
      typed: ["visibility", "audience"],
    },
    collectionGrants: {
      name: "knowledge_collection_grants",
      columns: COLLECTION_GRANTS,
      app: {},
      lifecycle: { user: "user", tenant: "tenant" },
    },
    chunks: {
      name: "knowledge_chunks",
      columns: CHUNKS,
      optional: [
        "id",
        "context",
        "language",
        "tokens",
        "model",
        "hash",
        "metadata",
        "tsv",
      ],
      typed: ["language"],
      app: {},
    },
  },
};

const QUEUE = /^[a-z_][a-z0-9_]{0,46}$/;

type Columns<T> = { readonly [K in keyof T]: string };

/**
 * The quoted columns of `table`. A column the app's table lacks is empty, so
 * every use of an optional column checks `ctx.has` first.
 */
function presentColumns<T extends Readonly<Record<string, string>>>(
  ctx: BlockSqlContext,
  table: string,
  spec: T,
): Columns<T> {
  // SAFETY: the keys are spec's own keys, each mapped to its quoted name.
  return Object.fromEntries(
    Object.keys(spec).map((key) => [
      key,
      ctx.has(table, key) ? ctx.col(table, key) : "",
    ]),
  ) as Columns<T>;
}

/**
 * `options.chunkIds: "uuid"`: each chunk has a uuid in the `id` column, which
 * search returns as `chunk_id`. The block adds the column to its own chunks
 * table; an adopted one maps `columns.chunks.id`. Default `"key"`: the chunk id
 * is the document id and idx joined by `#`.
 */
function chunkIds(ctx: BlockSqlContext): boolean {
  const raw = ctx.option("chunkIds") ?? "key";

  if (raw !== "key" && raw !== "uuid") {
    throw new TypeError(
      'blocks.knowledge.options.chunkIds must be "key" or "uuid"',
    );
  }

  if (raw === "uuid" && !ctx.has("chunks", "id")) {
    throw new TypeError(
      'blocks.knowledge.options.chunkIds: "uuid" needs the id column of the chunks table',
    );
  }

  return raw === "uuid";
}

/**
 * `options.driveNodes`: a document can name the drive node it was made from, in
 * the `driveNode` column. Off by default.
 */
function driveNodes(ctx: BlockSqlContext): boolean {
  if (!ctx.flag("driveNodes", false)) {
    return false;
  }

  if (!ctx.has("documents", "driveNode")) {
    throw new TypeError(
      "blocks.knowledge.options.driveNodes needs the driveNode column of the documents table",
    );
  }

  return true;
}

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const d = presentColumns(ctx, "documents", DOCUMENTS);
  const c = presentColumns(ctx, "chunks", CHUNKS);

  const drive = driveNodes(ctx);

  // The drive node column counts only with options.driveNodes, so a config
  // without it renders as before.
  const doc = (column: keyof typeof DOCUMENTS): boolean =>
    (column !== "driveNode" || drive) && ctx.has("documents", column);

  const chunk = (column: keyof typeof CHUNKS): boolean =>
    ctx.has("chunks", column);

  const invalidation = invalidationConfig(ctx, doc("metadata"));

  const collected = doc("collection");

  const subjects = ctx.installed("subjects") ? ctx.of("subjects") : undefined;

  const subjectColumns = doc("subjectType") && doc("subjectId");

  const recordTypes = subjects
    ? subjectsOption(ctx, [], { registryOnly: true })
    : [];

  const subjectScoped = recordTypes.length > 0 && subjectColumns;

  const isSubject = (row: string): string =>
    `${asText(ctx, "documents", `${row}${d.scope}`)} = 'subject'`;

  const line = (present: boolean, definition: string): string =>
    present ? `\n  ${definition},` : "";

  const status = (value: string): string =>
    ctx.cast("documents", "status", value);

  const createdAt = (row: string): string =>
    `${row}.${doc("createdAt") ? d.createdAt : d.updatedAt}`;

  const documents = ctx.table("documents");
  const chunks = ctx.table("chunks");
  const permissions = moduleOperations("knowledge");
  const read = ctx.permission("read", permissions.read);
  const write = ctx.permission("write", permissions.write);
  const manage = ctx.permission("manage", permissions.manage);
  const embedding = embeddingColumn(ctx, layout);
  const languages = textSearchLanguages(ctx);
  const languageList = languages.map((name) => sqlString(name)).join(", ");
  const queue = ctx.text("embedQueue", "knowledge_embed");

  if (!QUEUE.test(queue)) {
    throw new TypeError(
      "blocks.knowledge.options.embedQueue must be a lowercase queue name of at most 47 characters",
    );
  }

  const { embedText, tsvExpression } = chunkTextSql(ctx);

  const tsv = (row: string): string =>
    chunk("tsv") ? `${row}.${c.tsv}` : tsvExpression(row);

  const ingestQueue = ctx.text("ingestQueue", "knowledge_ingest");

  if (!QUEUE.test(ingestQueue)) {
    throw new TypeError(
      "blocks.knowledge.options.ingestQueue must be a lowercase queue name of at most 47 characters",
    );
  }

  const chat = ctx.installed("ai-chat") ? ctx.of("ai-chat") : undefined;

  const chatReadable = chat
    ? (column: string): string =>
        `(${column} is not null and ${chat.fn("ai_chat_can_read")}(${column}))`
    : (): string => "false";

  const files = ctx.installed("ai-files") ? ctx.of("ai-files") : undefined;

  const fileReference = files
    ? ` references ${files.table("files")} (${files.col("files", "id")}) on delete cascade`
    : "";

  const fileCheck = files
    ? `
  if file_id is not null and not exists (
    select 1 from ${files.table("files")} x
    where x.${files.col("files", "id")} = create_knowledge_document.file_id
      and x.${files.col("files", "tenant")} = create_knowledge_document.tenant
      and x.${files.col("files", "status")} = 'ready'
      and (${SERVICE_CALLER} or x.${files.col("files", "owner")} = auth.uid() or ${ctx.scope.can("create_knowledge_document.tenant", manage)})
  ) then
    ${raise("file % not found", "P0002", "AI_FILE_NOT_FOUND", "file_id")}
  end if;`
    : "";

  const driveModule =
    drive && ctx.installed("drive") ? ctx.of("drive") : undefined;

  // The node must be one of the tenant's; the caller's drive access is the
  // app's to check, as it is for a source.
  const driveCheck = driveModule
    ? `
  if create_knowledge_document.drive_node_id is not null and not exists (
    select 1 from ${driveModule.table("nodes")} x
    where x.${driveModule.col("nodes", "id")} = create_knowledge_document.drive_node_id
      and x.${driveModule.col("nodes", "tenant")} = create_knowledge_document.tenant
  ) then
    ${raise("drive node % not found", "P0002", "KNOWLEDGE_DRIVE_NODE_NOT_FOUND", "create_knowledge_document.drive_node_id")}
  end if;`
    : "";

  const enqueue = (document: string): string =>
    ctx.installed("queue")
      ? `
  ${ctx.enqueue(queue, `jsonb_build_object('document_id', ${document})`, `'knowledge:' || ${document}::text`)}`
      : "";

  const documentJson = (row: string): string => {
    const missing: Readonly<Record<string, string>> = {
      metadata: "'{}'::jsonb",
      chunkCount: `(select count(*)::integer from ${chunks} p where p.${c.document} = ${row}.${d.id})`,
      createdAt: `${row}.${d.updatedAt}`,
    };

    const pairs = Object.entries(DOCUMENTS)
      .filter(([key]) => key !== "driveNode" || drive)
      .map(
        ([key, name]) =>
          `'${name}', ${ctx.has("documents", key) ? `${row}.${ctx.col("documents", key)}` : (missing[key] ?? "null")}`,
      );

    return `jsonb_build_object(${pairs.join(", ")})`;
  };

  const documentInsert = [
    [d.tenant, "create_knowledge_document.tenant"],
    [d.owner, "v_owner"],
    [
      d.scope,
      ctx.cast("documents", "scope", "create_knowledge_document.scope"),
    ],
    [d.scopeId, "v_scope_id"],
    ...(doc("file") ? [[d.file, "create_knowledge_document.file_id"]] : []),
    [d.title, "create_knowledge_document.title"],
    ...(collected
      ? [[d.collection, "create_knowledge_document.collection_id"]]
      : []),
    ...(doc("source") ? [[d.source, "create_knowledge_document.source"]] : []),
    ...(drive
      ? [[d.driveNode, "create_knowledge_document.drive_node_id"]]
      : []),
    ...(doc("metadata")
      ? [[d.metadata, "coalesce(create_knowledge_document.metadata, '{}')"]]
      : []),
    ...(subjectColumns
      ? [
          [d.subjectType, "create_knowledge_document.subject_type"],
          [d.subjectId, "create_knowledge_document.subject_id"],
        ]
      : []),
  ];

  const chunkInsert = [
    [c.document, `v_row.${d.id}`],
    [c.index, "(e.ord - 1)::integer"],
    [c.content, "e.value ->> 'content'"],
    ...(chunk("context")
      ? [[c.context, "nullif(e.value ->> 'context', '')"]]
      : []),
    ...(chunk("language")
      ? [
          [
            c.language,
            ctx.cast(
              "chunks",
              "language",
              `coalesce(e.value ->> 'language', ${sqlString(languages[0] ?? "simple")})`,
            ),
          ],
        ]
      : []),
    ...(chunk("tokens") ? [[c.tokens, "(e.value ->> 'tokens')::integer"]] : []),
    ...(chunk("metadata")
      ? [[c.metadata, "coalesce(e.value -> 'metadata', '{}')"]]
      : []),
  ];

  // Without the hash column a chunk keeps its embedding while its text stays
  // the same, which the old row still holds during the conflict update.
  const unchanged = chunk("hash")
    ? `t.${c.hash} = md5(${embedText("excluded")})`
    : `t.${c.content} = excluded.${c.content}${chunk("context") ? ` and t.${c.context} is not distinct from excluded.${c.context}` : ""}`;

  const keepChunk = chunk("model")
    ? `v_keep and ${unchanged} and (write_knowledge_chunks.model is null or t.${c.model} = write_knowledge_chunks.model)`
    : `v_keep and ${unchanged}`;

  const chunkUpdate = [
    `${c.content} = excluded.${c.content}`,
    ...(chunk("context") ? [`${c.context} = excluded.${c.context}`] : []),
    ...(chunk("language") ? [`${c.language} = excluded.${c.language}`] : []),
    ...(chunk("tokens") ? [`${c.tokens} = excluded.${c.tokens}`] : []),
    ...(chunk("metadata") ? [`${c.metadata} = excluded.${c.metadata}`] : []),
    `${c.embedding} = case when ${keepChunk} then t.${c.embedding} end`,
    ...(chunk("model")
      ? [`${c.model} = case when ${keepChunk} then t.${c.model} end`]
      : []),
    ...(chunk("hash")
      ? [`${c.hash} = case when ${keepChunk} then t.${c.hash} end`]
      : []),
  ];

  const writeUpdate = [
    `${d.status} = ${status(`case when exists (select 1 from ${chunks} p where p.${c.document} = x.${d.id} and p.${c.embedding} is null) then 'pending' else 'ready' end`)}`,
    ...(doc("error") ? [`${d.error} = null`] : []),
    ...(doc("chunkCount") ? [`${d.chunkCount} = v_count`] : []),
    ...(doc("model")
      ? [`${d.model} = coalesce(write_knowledge_chunks.model, x.${d.model})`]
      : []),
    `${d.updatedAt} = now()`,
  ];

  const unique = (table: string, what: string, columns: string): string =>
    ctx.owns(table)
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName(table).name}_${what}_key`)} on ${ctx.table(table)} (${columns});`;

  // Organization and agent knowledge is shared with readers of the
  // organization, chat knowledge with readers of the chat, user and project
  // knowledge stays with its owner. Admins see everything in their tenant.
  // A system document (no tenant) is shared with everyone. A document in a
  // collection also needs the collection to be readable. Subject knowledge is
  // read only by those who can read its record, owners and admins included.
  const inCollection = collected
    ? ` and (${d.collection} is null or ${collectionReadable(ctx, d.collection)})`
    : "";

  const scoped = `${d.owner} = (select auth.uid()) or (${d.scope} in ('organization', 'agent') and ${ctx.scope.check(d.tenant, read)}) or ${ctx.scope.check(d.tenant, manage)} or (${d.scope} = 'chat' and ${chatReadable(d.scopeId)})`;

  // The policy inlines the check over the row's columns (ADR 0644), qualified
  // with the table so a subject's own columns can't capture them; the function
  // stays for the write paths and for a type a later module's table holds.
  const subjectPolicy = subjectScoped
    ? registryReadable(ctx, layout, "knowledge", undefined).using({
        type: `${documents}.${d.subjectType}`,
        id: `${documents}.${d.subjectId}`,
        tenant: `${documents}.${d.tenant}`,
      })
    : "false";

  const readable = `(${d.tenant} is null or ${
    subjectColumns
      ? `case when ${isSubject("")} then ${subjectPolicy} else (${scoped}) end`
      : scoped
  })${inCollection}`;

  const { name: documentsName } = ctx.tableName("documents");

  const constraint = (suffix: string): string =>
    sqlIdent(`${documentsName}_${suffix}`);

  // The record knowledge is about, with the checks that keep scope 'subject'
  // and the record columns together. An adopted table keeps its own checks.
  const subjectDdl = ctx.owns("documents")
    ? `
alter table ${documents} add column if not exists ${d.subjectType} text check (length(${d.subjectType}) between 1 and 100);
alter table ${documents} add column if not exists ${d.subjectId} text check (length(${d.subjectId}) between 1 and 200);
alter table ${documents} drop constraint if exists ${constraint(`${ctx.colName("documents", "scope")}_check`)};
alter table ${documents} add constraint ${constraint(`${ctx.colName("documents", "scope")}_check`)} check (${d.scope} in ('organization', 'agent', 'project', 'chat', 'user', 'subject'));
alter table ${documents} drop constraint if exists ${constraint("check")};
alter table ${documents} add constraint ${constraint("check")} check ((${d.scope} in ('organization', 'subject')) = (${d.scopeId} is null));
alter table ${documents} drop constraint if exists ${ctx.naming.rename("knowledge_documents_subject_check")};
alter table ${documents} add constraint ${ctx.naming.rename("knowledge_documents_subject_check")} check ((${d.scope} = 'subject') = (${d.subjectType} is not null and ${d.subjectId} is not null));
create index if not exists ${ctx.naming.rename("knowledge_documents_subject_idx")} on ${documents} (${d.subjectType}, ${d.subjectId}) where ${d.subjectType} is not null;`
    : "";

  // Runs as the caller, so can_subject sees the record through its policies.
  // plpgsql binds the subjects function at call time, so the policy can name
  // this function before the subjects module is installed.
  const subjectReadableFn =
    subjects && subjectScoped
      ? `
-- True when the caller can read the record subject knowledge is about.
create or replace function ${fn("knowledge_subject_readable")}(subject_type text, subject_id text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  return coalesce(${subjects.fn("can_subject")}(knowledge_subject_readable.subject_type, knowledge_subject_readable.subject_id, 'read'), false);
end;
$$;
${userGrant(`${fn("knowledge_subject_readable")}(text, text)`)}
`
      : "";

  const ownDocument = (row: string): string =>
    `(${SERVICE_CALLER} or coalesce(${row}.${d.owner} = auth.uid(), false) or ${ctx.scope.can(`${row}.${d.tenant}`, manage)})`;

  const notFound = raise(
    "document % not found",
    "P0002",
    "KNOWLEDGE_NOT_FOUND",
    "document_id",
  );

  return `${schemaPreamble(ctx)}
${knowledgeCollectionsSql(ctx)}
-- Documents for retrieval: uploaded files, pasted text and synced rows, split
-- into chunks with an embedding and a tsvector each. The app chunks and
-- embeds; the database stores, scopes and searches.
create table if not exists ${documents} (
  ${d.id} uuid primary key default gen_random_uuid(),
  ${d.tenant} ${id},
  ${d.owner} uuid references auth.users (id) on delete cascade,
  ${d.scope} text not null default 'user' check (${d.scope} in ('organization', 'agent', 'project', 'chat', 'user')),
  ${d.scopeId} uuid,${line(doc("file"), `${d.file} uuid${fileReference}`)}
  ${d.title} text not null check (length(${d.title}) between 1 and 500),${line(doc("source"), `${d.source} text`)}${line(doc("metadata"), `${d.metadata} jsonb not null default '{}' check (jsonb_typeof(${d.metadata}) = 'object')`)}
  ${d.status} text not null default 'pending' check (${d.status} in ('pending', 'ready', 'failed')),${line(doc("error"), `${d.error} text`)}${line(doc("chunkCount"), `${d.chunkCount} integer not null default 0`)}${line(doc("model"), `${d.model} text`)}${line(doc("createdAt"), `${d.createdAt} timestamptz not null default now()`)}
  ${d.updatedAt} timestamptz not null default now(),
  check ((${d.scope} = 'organization') = (${d.scopeId} is null)),
  constraint ${ctx.naming.rename("knowledge_documents_system_check")} check (${d.tenant} is not null or (${d.scope} = 'organization' and ${d.owner} is null))
);${
    ctx.owns("documents")
      ? `
alter table ${documents} add column if not exists ${d.collection} uuid references ${ctx.table("collections")} (${ctx.col("collections", "id")}) on delete set null;`
      : ""
  }${subjectDdl}
create index if not exists ${ctx.naming.rename("knowledge_documents_tenant_idx")} on ${documents} (${d.tenant}, ${d.scope}, ${d.scopeId});${
    drive
      ? `${ctx.owns("documents") ? `\nalter table ${documents} add column if not exists ${d.driveNode} uuid;` : ""}
create index if not exists ${ctx.naming.rename("knowledge_documents_drive_node_idx")} on ${documents} (${d.driveNode}) where ${d.driveNode} is not null;`
      : ""
  }
create index if not exists ${ctx.naming.rename("knowledge_documents_owner_idx")} on ${documents} (${d.owner}) where ${d.owner} is not null;
${collected ? `create index if not exists ${ctx.naming.rename("knowledge_documents_collection_idx")} on ${documents} (${d.collection}) where ${d.collection} is not null;\n` : ""}${doc("file") ? `create index if not exists ${ctx.naming.rename("knowledge_documents_file_idx")} on ${documents} (${d.file}) where ${d.file} is not null;\n` : ""}create index if not exists ${ctx.naming.rename("knowledge_documents_pending_idx")} on ${documents} (${d.updatedAt}) where ${d.status} = 'pending';
alter table ${documents} enable row level security;
${revokeTable(documents)}
grant select on ${documents} to authenticated;
grant all on ${documents} to service_role;${subjectReadableFn}
${renderPolicy(makePolicy({ table: documents, name: ctx.naming.rename("knowledge_documents_read"), command: "select", roles: ["authenticated"], using: readable }), { target: documents })}

-- A chunk is visible when its document is, so search inherits the scopes.
-- context is a prefix that places the chunk in its document (a title, a
-- heading path, a sentence a model wrote): the embedding and the full-text
-- index cover it with the content, and a hit returns it apart. language is the
-- text search configuration of the chunk, one of options.languages.
create table if not exists ${chunks} (
  ${c.document} uuid not null references ${documents} (${d.id}) on delete cascade,
  ${c.index} integer not null check (${c.index} >= 0),
  ${c.content} text not null check (length(${c.content}) > 0),${line(chunk("context"), `${c.context} text check (length(${c.context}) <= 4000)`)}${line(chunk("language"), `${c.language} text not null default ${sqlString(languages[0] ?? "simple")} check (${c.language} in (${languageList}))`)}${line(chunk("tokens"), `${c.tokens} integer`)}
  ${c.embedding} ${embedding.column},${line(chunk("model"), `${c.model} text`)}${line(chunk("hash"), `${c.hash} text`)}${line(chunk("metadata"), `${c.metadata} jsonb not null default '{}'`)}${line(chunk("tsv"), `${c.tsv} tsvector generated always as (${tsvExpression("")}) stored`)}
  primary key (${c.document}, ${c.index})
);${unique("chunks", "index", `${c.document}, ${c.index}`)}
${
  chunkIds(ctx) && ctx.owns("chunks")
    ? `alter table ${chunks} add column if not exists ${c.id} uuid not null default gen_random_uuid();
create unique index if not exists knowledge_chunks_id_key on ${chunks} (${c.id});
`
    : ""
}${vectorIndexSql(embedding.target, {
    table: chunks,
    dropFrom: ctx.rerunnable
      ? sqlIdent(ctx.tableName("chunks").schema)
      : undefined,
    column: c.embedding,
    opclass: embedding.opclass,
    fullName: "knowledge_chunks_embedding_idx",
    binaryName: "knowledge_chunks_embedding_bit_idx",
  })}
${chunk("tsv") ? `create index if not exists knowledge_chunks_tsv_idx on ${chunks} using gin (${c.tsv});\n` : ""}create index if not exists knowledge_chunks_pending_idx on ${chunks} (${c.document}, ${c.index}) where ${c.embedding} is null;
alter table ${chunks} enable row level security;
${revokeTable(chunks)}
grant select on ${chunks} to authenticated;
grant all on ${chunks} to service_role;
${renderPolicy(makePolicy({ table: chunks, name: "knowledge_chunks_read", command: "select", roles: ["authenticated"], using: `exists (select 1 from ${documents} doc where doc.${d.id} = ${c.document})` }), { target: chunks })}

-- Creates a document for the caller (or for owner, as the service role).
-- Organization and agent knowledge needs the manage permission. Only the
-- service role creates a system document (tenant null, organization scope).
-- A document joins a collection of its tenant, or a system collection.
-- Subject knowledge names a record (subject_type, subject_id) of the tenant
-- that the caller can read, and is read only by those who can read it.
drop function if exists ${fn("create_knowledge_document")}(${id}, text, text, uuid, uuid, text, jsonb, uuid);
drop function if exists ${fn("create_knowledge_document")}(${id}, text, text, uuid, uuid, text, jsonb, uuid, uuid);${drive ? `\ndrop function if exists ${fn("create_knowledge_document")}(${id}, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text);` : ""}
create or replace function ${fn("create_knowledge_document")}(
  tenant ${id},
  title text,
  scope text default 'user',
  scope_id uuid default null,
  file_id uuid default null,
  source text default null,
  metadata jsonb default '{}',
  owner uuid default null,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null${drive ? ",\n  drive_node_id uuid default null" : ""}
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid := case when ${SERVICE_CALLER} then create_knowledge_document.owner else auth.uid() end;
  v_scope_id uuid := create_knowledge_document.scope_id;
  v_row ${documents}%rowtype;
begin
  if not ${SERVICE_CALLER} and (auth.uid() is null or create_knowledge_document.tenant is null or not ${ctx.scope.can("create_knowledge_document.tenant", write)}) then
    ${raise("you may not add knowledge here", "42501", "KNOWLEDGE_FORBIDDEN")}
  end if;
  if create_knowledge_document.tenant is null then
    v_owner := null;
  end if;
  if create_knowledge_document.collection_id is not null and not exists (
    select 1 from ${ctx.table("collections")} kc
    where kc.${ctx.col("collections", "id")} = create_knowledge_document.collection_id
      and (kc.${ctx.col("collections", "tenant")} is null or kc.${ctx.col("collections", "tenant")} = create_knowledge_document.tenant)
      and ${collectionReadable(ctx, `kc.${ctx.col("collections", "id")}`)}
  )${collected ? "" : " or create_knowledge_document.collection_id is not null"} then
    ${raise("collection % not found", "P0002", "KNOWLEDGE_COLLECTION_NOT_FOUND", "create_knowledge_document.collection_id")}
  end if;
  if create_knowledge_document.scope in ('organization', 'agent') and not (${SERVICE_CALLER} or ${ctx.scope.can("create_knowledge_document.tenant", manage)}) then
    ${raise("only admins add % knowledge", "42501", "KNOWLEDGE_FORBIDDEN", "create_knowledge_document.scope")}
  end if;
  if create_knowledge_document.scope = 'user' then
    v_scope_id := coalesce(v_scope_id, v_owner);
    if v_scope_id is null or v_scope_id is distinct from v_owner then
      ${raise("user knowledge belongs to its owner", "22023", "KNOWLEDGE_SCOPE")}
    end if;
  end if;
  if create_knowledge_document.scope is null
    or create_knowledge_document.scope not in ('organization', 'agent', 'project', 'chat', 'user'${subjectScoped ? ", 'subject'" : ""})
    or (create_knowledge_document.scope in ('organization', 'subject')) <> (v_scope_id is null) then
    ${raise("% knowledge needs %", "22023", "KNOWLEDGE_SCOPE", "create_knowledge_document.scope", "case when create_knowledge_document.scope in ('organization', 'subject') then 'no scope_id' else 'a scope_id' end")}
  end if;
  if (create_knowledge_document.scope = 'subject') <> (create_knowledge_document.subject_type is not null and create_knowledge_document.subject_id is not null)
    or (create_knowledge_document.scope <> 'subject' and (create_knowledge_document.subject_type is not null or create_knowledge_document.subject_id is not null)) then
    ${raise("subject knowledge needs subject_type and subject_id, and other scopes neither", "22023", "KNOWLEDGE_DOCUMENT_INVALID")}
  end if;${
    subjectScoped
      ? `
  if create_knowledge_document.scope = 'subject' and not (${SERVICE_CALLER} or ${subjectReadable(
    ctx,
    recordTypes,
    {
      type: "create_knowledge_document.subject_type",
      id: "create_knowledge_document.subject_id",
      tenant: "create_knowledge_document.tenant",
    },
  )}) then
    ${raise("record %:% not found", "P0002", "KNOWLEDGE_DOCUMENT_SUBJECT_NOT_FOUND", "create_knowledge_document.subject_type", "create_knowledge_document.subject_id")}
  end if;`
      : ""
  }
  if create_knowledge_document.scope = 'chat' and not (${SERVICE_CALLER} or ${chatReadable("v_scope_id")}) then
    ${raise("chat % not found", "P0002", "AI_CHAT_NOT_FOUND", "v_scope_id")}
  end if;${fileCheck}${driveCheck}
  insert into ${documents} (${documentInsert.map(([column]) => column).join(", ")})
  values (${documentInsert.map(([, value]) => value).join(", ")})
  returning * into v_row;
  return ${documentJson("v_row")};
end;
$$;
${userGrant(`${fn("create_knowledge_document")}(${id}, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text${drive ? ", uuid" : ""})`)}

-- Replaces a document's chunks. A chunk whose text is unchanged keeps its
-- embedding unless the model changed; the rest wait for the embed job.
-- chunks is a list of {content, context, language, tokens, metadata}, or
-- {"items": list}. A chunk whose context changed is embedded again, since its
-- vector covers the context.
create or replace function ${fn("write_knowledge_chunks")}(document_id uuid, chunks jsonb, model text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${documents}%rowtype;
  v_count integer;
  v_keep boolean;
  v_items jsonb := case when jsonb_typeof(write_knowledge_chunks.chunks) = 'object' then write_knowledge_chunks.chunks -> 'items' else write_knowledge_chunks.chunks end;
begin
  select * into v_row from ${documents} x where x.${d.id} = write_knowledge_chunks.document_id for update;
  if not found or not ${ownDocument("v_row")} then
    ${notFound}
  end if;
  if coalesce(jsonb_typeof(v_items), '') <> 'array' or jsonb_array_length(v_items) > 10000 then
    ${raise("chunks must be an array of at most 10000 chunks", "22023", "KNOWLEDGE_CHUNKS")}
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_items) e
    where e.value ->> 'language' is not null and e.value ->> 'language' not in (${languageList})
  )${chunk("language") ? "" : " and false"} then
    ${raise("a chunk names a language outside options.languages", "22023", "KNOWLEDGE_LANGUAGE")}
  end if;
  v_count := jsonb_array_length(v_items);
  v_keep := ${doc("model") ? `write_knowledge_chunks.model is not distinct from v_row.${d.model} or ` : ""}write_knowledge_chunks.model is null;
  insert into ${chunks} as t (${chunkInsert.map(([column]) => column).join(", ")})
  select ${chunkInsert.map(([, value]) => value).join(", ")}
  from jsonb_array_elements(v_items) with ordinality e(value, ord)
  on conflict (${c.document}, ${c.index}) do update set
    ${chunkUpdate.join(",\n    ")};
  delete from ${chunks} x where x.${c.document} = v_row.${d.id} and x.${c.index} >= v_count;
  update ${documents} x set
    ${writeUpdate.join(",\n    ")}
  where x.${d.id} = v_row.${d.id}
  returning * into v_row;
  if v_row.${d.status} = 'pending' then${enqueue(`v_row.${d.id}`) || "\n    null;"}
  end if;
  return ${documentJson("v_row")};
end;
$$;
${userGrant(`${fn("write_knowledge_chunks")}(uuid, jsonb, text)`)}

create or replace function ${fn("get_knowledge_document")}(document_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${documentJson("x")} from ${documents} x where x.${d.id} = get_knowledge_document.document_id
$$;
${userGrant(`${fn("get_knowledge_document")}(uuid)`)}

-- The documents the caller can read in a tenant, newest first. With a
-- collection, its documents, system ones included. With a record, the
-- subject knowledge about it.
drop function if exists ${fn("list_knowledge_documents")}(${id}, text, uuid, integer);
drop function if exists ${fn("list_knowledge_documents")}(${id}, text, uuid, integer, uuid);
create or replace function ${fn("list_knowledge_documents")}(
  tenant ${id},
  scope text default null,
  scope_id uuid default null,
  max_rows integer default 100,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${documentJson("x")} order by ${createdAt("x")} desc), '[]')
  from (
    select * from ${documents} y
    where ${
      collected
        ? `(y.${d.tenant} = list_knowledge_documents.tenant or (y.${d.tenant} is null and list_knowledge_documents.collection_id is not null))
      and (list_knowledge_documents.collection_id is null or y.${d.collection} = list_knowledge_documents.collection_id)`
        : `y.${d.tenant} = list_knowledge_documents.tenant
      and list_knowledge_documents.collection_id is null`
    }
      and (list_knowledge_documents.scope is null or ${asText(ctx, "documents", `y.${d.scope}`)} = list_knowledge_documents.scope)
      and (list_knowledge_documents.scope_id is null or y.${d.scopeId} = list_knowledge_documents.scope_id)${
        subjectColumns
          ? `
      and (list_knowledge_documents.subject_type is null or y.${d.subjectType} = list_knowledge_documents.subject_type)
      and (list_knowledge_documents.subject_id is null or y.${d.subjectId} = list_knowledge_documents.subject_id)`
          : `
      and list_knowledge_documents.subject_type is null and list_knowledge_documents.subject_id is null`
      }
    order by ${createdAt("y")} desc
    limit least(greatest(list_knowledge_documents.max_rows, 1), 1000)
  ) x
$$;
${userGrant(`${fn("list_knowledge_documents")}(${id}, text, uuid, integer, uuid, text, text)`)}

${knowledgeDocumentPage(ctx, { id, d, collected, subjectColumns, createdAt, documentJson })}

create or replace function ${fn("delete_knowledge_document")}(document_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${documents}%rowtype;
begin
  select * into v_row from ${documents} x where x.${d.id} = delete_knowledge_document.document_id;
  if not found or not ${ownDocument("v_row")} then
    return false;
  end if;
  delete from ${documents} x where x.${d.id} = v_row.${d.id};
  return true;
end;
$$;
${userGrant(`${fn("delete_knowledge_document")}(uuid)`)}

${knowledgeSearchSql({
  ctx,
  embedding,
  d,
  c,
  doc,
  chunk,
  uuidChunks: chunkIds(ctx),
  subjectColumns,
  languages,
  tsv,
})}

${knowledgeRecallSql(ctx, embedding)}

-- The chunks of a document still waiting for an embedding, for the worker,
-- with the md5 of each content it passes back to set_knowledge_embeddings.
-- content is what the worker embeds: the chunk's context, a blank line and
-- its content, or the content alone.
create or replace function ${fn("pending_knowledge_chunks")}(document_id uuid, batch integer default 64)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('idx', x.${c.index}, 'content', ${embedText("x")}, 'hash', md5(${embedText("x")})) order by x.${c.index}), '[]')
  from (
    select * from ${chunks} y
    where y.${c.document} = pending_knowledge_chunks.document_id and y.${c.embedding} is null
    order by y.${c.index}
    limit least(greatest(pending_knowledge_chunks.batch, 1), 2048)
  ) x
$$;
${serviceGrant(`${fn("pending_knowledge_chunks")}(uuid, integer)`)}

-- Stores embeddings ([{"idx", "hash", "embedding"}], or {"items": list}) and marks the
-- document ready once no chunk is missing one. Returns how many chunks still wait.
-- hash is the md5 of the content that was embedded: a chunk rewritten since
-- then keeps waiting instead of taking a vector of its old text. Every
-- embedding is pinned to a model: the call names it unless the document
-- already has one, and a document keeps one model, so another model is
-- refused while chunks still hold vectors of the first (reembed clears them).
create or replace function ${fn("set_knowledge_embeddings")}(document_id uuid, embeddings jsonb, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_remaining integer;
  v_model text;
  v_effective_model text;
  v_items jsonb := case when jsonb_typeof(set_knowledge_embeddings.embeddings) = 'object' then set_knowledge_embeddings.embeddings -> 'items' else set_knowledge_embeddings.embeddings end;
begin
  select x.${d.model} into v_model from ${documents} x where x.${d.id} = set_knowledge_embeddings.document_id for update;
  v_effective_model := coalesce(set_knowledge_embeddings.model, v_model);
  if v_effective_model is null then
    ${raise("embeddings need the model that made them", "22023", "KNOWLEDGE_MODEL_REQUIRED")}
  end if;
  if set_knowledge_embeddings.model is not null and v_model is not null
    and set_knowledge_embeddings.model is distinct from v_model then
    ${raise("document % is embedded by %, not %", "22023", "KNOWLEDGE_MODEL_MISMATCH", "set_knowledge_embeddings.document_id", "v_model", "set_knowledge_embeddings.model")}
  end if;${
    chunk("model")
      ? `
  if exists (select 1 from ${chunks} t where t.${c.document} = set_knowledge_embeddings.document_id and t.${c.embedding} is not null and t.${c.model} is distinct from v_effective_model) then
    ${raise("document % is embedded by %, not %", "22023", "KNOWLEDGE_MODEL_MISMATCH", "set_knowledge_embeddings.document_id", "coalesce(v_model, 'another model')", "v_effective_model")}
  end if;`
      : ""
  }
  update ${chunks} t set
    ${c.embedding} = (e.value ->> 'embedding')::${embedding.column}${chunk("model") ? `,\n    ${c.model} = v_effective_model` : ""}${chunk("hash") ? `,\n    ${c.hash} = e.value ->> 'hash'` : ""}
  from jsonb_array_elements(coalesce(v_items, '[]')) e
  where t.${c.document} = set_knowledge_embeddings.document_id and t.${c.index} = (e.value ->> 'idx')::integer
    and md5(${embedText("t")}) = e.value ->> 'hash';
  select count(*)::integer into v_remaining from ${chunks} t
  where t.${c.document} = set_knowledge_embeddings.document_id and t.${c.embedding} is null;
  update ${documents} x set
    ${d.status} = ${status(`case when v_remaining = 0 then 'ready' else ${asText(ctx, "documents", `x.${d.status}`)} end`)},
    ${d.model} = v_effective_model,
    ${d.updatedAt} = now()
  where x.${d.id} = set_knowledge_embeddings.document_id;
  return v_remaining;
end;
$$;
${serviceGrant(`${fn("set_knowledge_embeddings")}(uuid, jsonb, text)`)}

create or replace function ${fn("fail_knowledge_document")}(document_id uuid, error text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  update ${documents} x set ${d.status} = 'failed',${doc("error") ? ` ${d.error} = left(fail_knowledge_document.error, 2000),` : ""} ${d.updatedAt} = now()
  where x.${d.id} = fail_knowledge_document.document_id
  returning true
$$;
${serviceGrant(`${fn("fail_knowledge_document")}(uuid, text)`)}

-- Documents waiting for embeddings, oldest first, for a drain without jobs.
create or replace function ${fn("pending_knowledge_documents")}(batch integer default 10)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.${d.id} order by x.${d.updatedAt}), '[]')
  from (
    select * from ${documents} y where y.${d.status} = 'pending'
    order by y.${d.updatedAt}
    limit least(greatest(pending_knowledge_documents.batch, 1), 1000)
  ) x
$$;
${serviceGrant(`${fn("pending_knowledge_documents")}(integer)`)}

${
  files && ctx.installed("queue") && doc("file")
    ? `-- Creates a pending document for a ready ai-files file and enqueues its
-- ingestion on options.ingestQueue: the job reads the file, extracts its
-- text and writes the chunks, which enqueues their embedding.
create or replace function ${fn("queue_knowledge_file")}(
  tenant ${id},
  file_id uuid,
  title text default null,
  scope text default 'user',
  scope_id uuid default null,
  source text default null,
  metadata jsonb default '{}',
  owner uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text;
  v_document jsonb;
begin
  ${loadRecordUnguarded(
    `select x.${files.col("files", "filename")} into v_name from ${files.table("files")} x
  where x.${files.col("files", "id")} = queue_knowledge_file.file_id and x.${files.col("files", "tenant")} = queue_knowledge_file.tenant;`,
    raise(
      "file % not found",
      "P0002",
      "AI_FILE_NOT_FOUND",
      "queue_knowledge_file.file_id",
    ),
    "organization argument",
  )}
  v_document := ${fn("create_knowledge_document")}(queue_knowledge_file.tenant, coalesce(queue_knowledge_file.title, v_name), queue_knowledge_file.scope, queue_knowledge_file.scope_id, queue_knowledge_file.file_id, coalesce(queue_knowledge_file.source, v_name), queue_knowledge_file.metadata, queue_knowledge_file.owner);
  ${ctx.enqueue(ingestQueue, `jsonb_build_object('document_id', v_document ->> 'id')`, `'knowledge-ingest:' || (v_document ->> 'id')`)}
  return v_document;
end;
$$;
${userGrant(`${fn("queue_knowledge_file")}(${id}, uuid, text, text, uuid, text, jsonb, uuid)`)}

`
    : ""
}${knowledgeModelRpcSql({
    ctx,
    documents,
    chunks,
    d,
    c,
    hasDocChunkCount: doc("chunkCount"),
    hasChunkModel: chunk("model"),
    hasChunkHash: chunk("hash"),
    status,
    enqueue,
    invalidation,
  })}${autoEmbedSql(ctx)}${qualitySql(ctx)}`;
}

export const KNOWLEDGE: BlockSqlDefinition = {
  name: "knowledge",
  scopes: ["tenant"],
  title: "Knowledge",
  description:
    "Documents and chunks for retrieval with an embedding and a tsvector each, scoped to an organization, agent, project, chat, user or record (subject) and grouped into collections with a visibility, a priority and grants, plus system documents shared with every tenant; hybrid search with reciprocal rank fusion, chunks that keep their embedding when unchanged, and an embed job per document when jobs is installed. With ai-files and jobs, queue_knowledge_file ingests a file through a job.",
  requires: ["memberships", "permissions", "vector-search"],
  integrates: ["ai-chat", "ai-files", "drive", "queue", "subjects", "teams"],
  target: "schema",
  version: 11,
  names: NAMES,
  upgrades: [
    {
      from: 10,
      description:
        "knowledge_search names the audiences it answers for: knowledge_collections gains audience (a lowercase slug, default internal), only collections with a named audience are read, a document outside any collection counts as internal, and a search without audiences fails with KNOWLEDGE_AUDIENCE_REQUIRED. The text half matches any term of the query in each chunk's language (knowledge_chunks.language, one of options.languages) and, with a query embedding, needs at least half of the terms. knowledge_chunks gains context, a prefix the embedding and the full-text index cover; the tsv column is rebuilt for both. Hits carry similarity, context, language, collection_id and source; min_similarity drops hits below it and neighbours adds the chunks around a hit. create_knowledge_collection takes an audience (the upgrade drops the five-argument function) and knowledge_search three more arguments (the upgrade drops the ten-argument function). Chunks keep their embeddings.",
      sql: knowledgeSearchUpgradeSql,
    },
    {
      from: 9,
      description:
        "knowledge_chunks gains an optional embedding_model column, backfilled from knowledge_documents.embedding_model for stored vectors; vectors without a known model are cleared and their documents marked pending. search, recall probes and set_knowledge_embeddings enforce the chunk model and reject late writes after a model switch. Adds count_knowledge_embedded_by_model and invalidate_knowledge_embeddings.",
      sql: knowledgeChunkModelUpgradeSql,
    },
    {
      from: 8,
      description:
        "options.index (full, the default, or binary) picks the index of knowledge_chunks.embedding: binary indexes one bit per dimension and re-scores options.rescore candidates per row on the stored vector. knowledge_search takes ef_search as a tenth argument (the upgrade drops the nine-argument function), and probe_knowledge_recall measures the index against an exact search. The default index stays the same. knowledge_search compares every chunk when the documents it searches hold up to 10,000 of them, and reads larger sets through the index. When the index finds fewer candidates than it was asked for, it compares every chunk as well, so a few documents in a large shared table are no longer missed.",
      sql: () => "",
    },
    {
      from: 7,
      description:
        "Embeddings are pinned to their model. knowledge_search takes a model argument and compares a query embedding only with chunks of documents that model embedded; a query embedding without a model fails with KNOWLEDGE_MODEL_REQUIRED. set_knowledge_embeddings refuses embeddings without a model and a second model on a document that still holds vectors of the first (KNOWLEDGE_MODEL_MISMATCH). knowledge_documents.embedding_model is no longer optional. Documents whose chunks have embeddings but no model are set back to pending with their embeddings cleared, so the next drain or embed job embeds them again with a model.",
      sql: knowledgeDocumentModelUpgradeSql,
    },
  ],
  build,
};
