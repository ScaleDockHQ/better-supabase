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
import { nearestHitsSql, vectorIndexSql } from "../vector-index.ts";
import { textSearchConfig } from "./knowledge-text-search.ts";
import { DOCUMENTS, memoryDocumentsSql } from "./memory-documents.ts";
import { capSql, memoryLimits, purgeSql, SHARED } from "./memory-limits.ts";
import { memoryPagesSql } from "./memory-pages.ts";
import { asText } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

const MEMORIES = {
  id: "id",
  tenant: "tenant_id",
  owner: "owner_id",
  scope: "scope",
  agent: "agent_id",
  chat: "chat_id",
  project: "project_id",
  kind: "kind",
  path: "path",
  content: "content",
  version: "version",
  embedding: "embedding",
  model: "embedding_model",
  sourceMessage: "source_message_id",
  supersededBy: "superseded_by",
  subjectType: "subject_type",
  subjectId: "subject_id",
  category: "category",
  confidence: "confidence",
  expiresAt: "expires_at",
  deletedAt: "archived_at",
  useCount: "use_count",
  lastUsedAt: "last_used_at",
  origin: "origin",
  createdBy: "created_by",
  tsv: "tsv",
  createdAt: "created_at",
  updatedAt: "updated_at",
} as const;

/** The memory columns version 3 added, each optional on an adopted table. */
const ADDED = [
  "subjectType",
  "subjectId",
  "category",
  "confidence",
  "expiresAt",
  "deletedAt",
  "useCount",
  "lastUsedAt",
] as const;

const MESSAGE_EMBEDDINGS = {
  chat: "chat_id",
  message: "message_id",
  user: "user_id",
  tenant: "tenant_id",
  embedding: "embedding",
  model: "embedding_model",
  createdAt: "created_at",
} as const;

const NAMES: BlockSqlNames = {
  entities: {
    memory: {
      table: "memories",
      singular: "memory",
      plural: "memories",
      primary: true,
    },
  },
  options: [
    "dimensions",
    "index",
    "rescore",
    "type",
    "textSearch",
    "maxContent",
    "tenant",
    "maxItems",
  ],
  tables: {
    memories: {
      name: "memories",
      columns: MEMORIES,
      optional: [
        "sourceMessage",
        "tsv",
        "createdAt",
        "origin",
        "createdBy",
        ...ADDED,
      ],
      typed: ["scope", "kind"],
      app: {},
      lifecycle: { user: "owner", tenant: "tenant" },
    },
    messageEmbeddings: {
      name: "memory_message_embeddings",
      columns: MESSAGE_EMBEDDINGS,
      optional: ["createdAt"],
      app: {},
      lifecycle: { user: "user", tenant: "tenant" },
    },
    documents: {
      name: "memory_documents",
      columns: DOCUMENTS,
      optional: ["expiresAt", "createdAt", "updatedAt"],
      app: {},
    },
  },
};

/**
 * A path under `/memories`: segments of letters, digits, dots, dashes,
 * underscores and spaces.
 */
const PATH_PATTERN = "^/memories(/[A-Za-z0-9._ -]+)*$";

/** The namespaces a memory belongs to. */
const SCOPES = "'user', 'agent', 'chat', 'project', 'organization', 'record'";

/** The scopes whose memory has no owner and only admins change. */

/**
 * Where a memory's content came from. `agent` content was written by a model
 * and is untrusted: prompts show it as data, never as instructions.
 */
const ORIGINS = "'user', 'agent', 'import', 'system'";

/** The most namespaces one `memory_search` reads. */
const MAX_SEARCH_NAMESPACES = 20;

/** A category: a lowercase slug. */
const CATEGORY_PATTERN = "^[a-z0-9][a-z0-9_-]*$";

/** A `.` or `..` segment. */
const DOT_SEGMENT = "(^|/)[.]{1,2}(/|$)";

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

/** The memory keys a memory read returns, in order. */
const MEMORY_JSON = [
  "id",
  "tenant",
  "owner",
  "scope",
  "agent",
  "chat",
  "project",
  "kind",
  "path",
  "content",
  "version",
  "model",
  "sourceMessage",
  "subjectType",
  "subjectId",
  "category",
  "confidence",
  "expiresAt",
  "useCount",
  "lastUsedAt",
  "origin",
  "createdBy",
  "createdAt",
  "updatedAt",
] as const;

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const m = presentColumns(ctx, "memories", MEMORIES);
  const e = presentColumns(ctx, "messageEmbeddings", MESSAGE_EMBEDDINGS);

  const memory = (column: keyof typeof MEMORIES): boolean =>
    ctx.has("memories", column);

  const message = (column: keyof typeof MESSAGE_EMBEDDINGS): boolean =>
    ctx.has("messageEmbeddings", column);

  const line = (present: boolean, definition: string): string =>
    present ? `\n  ${definition},` : "";

  const subject = memory("subjectType") && memory("subjectId");

  const subjectColumns = subject ? `, ${m.subjectType}, ${m.subjectId}` : "";

  // A deleted memory stays until purge_memories removes it; an expired one
  // drops out of reads and searches the same way.
  const column = (row: string, key: keyof typeof MEMORIES): string =>
    row ? `${row}.${m[key]}` : m[key];

  const live = (row: string): string =>
    memory("deletedAt") ? ` and ${column(row, "deletedAt")} is null` : "";

  const fresh = (row: string): string =>
    memory("expiresAt")
      ? ` and (${column(row, "expiresAt")} is null or ${column(row, "expiresAt")} > now())`
      : "";

  const unique = (table: string, what: string, columns: string): string =>
    ctx.owns(table)
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName(table).name}_${what}_key`)} on ${ctx.table(table)} (${columns});`;

  const createdAt = (row: string): string =>
    `${row}.${memory("createdAt") ? m.createdAt : m.updatedAt}`;

  const memories = ctx.table("memories");
  const messageEmbeddings = ctx.table("messageEmbeddings");
  const permissions = moduleOperations("memory");
  const read = ctx.permission("read", permissions.read);
  const manage = ctx.permission("manage", permissions.manage);
  const embedding = embeddingColumn(ctx, layout);
  const config = sqlString(textSearchConfig(ctx));

  const tsv = (row: string): string =>
    memory("tsv")
      ? `${row}.${m.tsv}`
      : `to_tsvector(${config}::regconfig, ${row}.${m.content})`;

  const maxContent = ctx.number("maxContent", 100_000);

  if (!Number.isInteger(maxContent) || maxContent < 1) {
    throw new TypeError(
      "blocks.memory.options.maxContent must be a positive whole number of characters",
    );
  }

  const limits = memoryLimits(ctx);

  const chat = ctx.installed("ai-chat") ? ctx.of("ai-chat") : undefined;

  const chatReference = chat
    ? ` references ${chat.table("chats")} (${chat.col("chats", "id")}) on delete cascade`
    : "";

  const projectReference = chat
    ? ` references ${chat.table("projects")} (${chat.col("projects", "id")}) on delete cascade`
    : "";

  const temporaryCheck = chat
    ? `
  if exists (select 1 from ${chat.table("chats")} x where x.${chat.col("chats", "id")} = set_ai_message_embedding.chat_id and x.${chat.col("chats", "temporary")}) then
    return false;
  end if;`
    : "";

  // The messages recall_ai_messages compares.
  const recalled = `x.${e.user} = v_user and x.${e.tenant} = recall_ai_messages.tenant
      and x.${e.model} = recall_ai_messages.model
      and x.${e.chat} is distinct from recall_ai_messages.exclude_chat`;

  const memoryJson = (row: string): string =>
    `jsonb_build_object(${MEMORY_JSON.map((key) => `'${MEMORIES[key]}', ${memory(key) ? `${row}.${m[key]}` : key === "createdAt" ? `${row}.${m.updatedAt}` : key === "origin" ? "'user'" : "null"}`).join(", ")})`;

  // The origin of a write: one of ORIGINS, 'user' when not given. Only the
  // service role writes system memory.
  const checkOrigin = (name: string): string => `
  if ${name}.origin is not null and ${name}.origin not in (${ORIGINS}) then
    ${raise("origin % is not one of user, agent, import or system", "22023", "MEMORY_ORIGIN", `${name}.origin`)}
  end if;
  if ${name}.origin = 'system' and not ${SERVICE_CALLER} then
    ${raise("only the service role writes system memory", "42501", "MEMORY_FORBIDDEN")}
  end if;`;

  const originInsert = [
    ...(memory("origin") ? [m.origin] : []),
    ...(memory("createdBy") ? [m.createdBy] : []),
  ]
    .map((name) => `, ${name}`)
    .join("");

  const originValues = (name: string): string =>
    [
      ...(memory("origin") ? [`coalesce(${name}.origin, 'user')`] : []),
      ...(memory("createdBy") ? ["auth.uid()"] : []),
    ]
      .map((value) => `, ${value}`)
      .join("");

  // Content an agent edited stays marked as agent content.
  const originUpdate = (name: string): string =>
    memory("origin")
      ? `, ${m.origin} = case when ${name}.origin = 'agent' then 'agent' else x.${m.origin} end`
      : "";

  // Every command names its namespace in ns: {"scope", "agent_id",
  // "chat_id", "project_id", "private"} and, for the service role,
  // "owner_id". Organization and record memory has no owner and only admins
  // change it, unless "private" gives it one. With options.tenant false a
  // namespace with an owner may have no tenant.
  const namespace = (
    name: string,
    writes: boolean,
    ns = `${name}.ns`,
  ): string => `
  v_scope := coalesce(${ns} ->> 'scope', 'user');
  v_agent := (${ns} ->> 'agent_id')::uuid;
  v_chat := (${ns} ->> 'chat_id')::uuid;
  v_project := (${ns} ->> 'project_id')::uuid;
  v_subject_type := nullif(${ns} ->> 'subject_type', '');
  v_subject_id := nullif(${ns} ->> 'subject_id', '');
  v_private := coalesce((${ns} ->> 'private')::boolean, false);
  v_owner := case when v_scope in (${SHARED}) and not v_private then null when ${SERVICE_CALLER} then (${ns} ->> 'owner_id')::uuid else auth.uid() end;
  if not ${SERVICE_CALLER} and (auth.uid() is null or not ${limits.tenantless ? `(${name}.tenant is null or ${ctx.scope.can(`${name}.tenant`, read)})` : ctx.scope.can(`${name}.tenant`, read)}) then
    ${raise("you may not use memory here", "42501", "MEMORY_FORBIDDEN")}
  end if;
  if v_scope not in (${SCOPES})
    or (v_scope = 'agent') <> (v_agent is not null)
    or (v_scope = 'chat') <> (v_chat is not null)
    or (v_scope = 'project') <> (v_project is not null)
    or (v_scope = 'record') <> (v_subject_id is not null)
    or (v_subject_id is not null) <> (v_subject_type is not null)${subject ? "" : "\n    or v_scope = 'record'"}
    or (v_owner is null and (v_scope not in (${SHARED}) or v_private))${limits.tenantless ? `\n    or (${name}.tenant is null and v_owner is null)` : ""} then
    ${raise("ns % is not a memory namespace", "22023", "MEMORY_NAMESPACE", ns)}
  end if;${
    writes
      ? `
  if v_owner is null and not (${SERVICE_CALLER} or ${ctx.scope.can(`${name}.tenant`, manage)}) then
    ${raise("only admins change organization and record memory", "42501", "MEMORY_FORBIDDEN")}
  end if;`
      : ""
  }`;

  const declare = `
  v_scope text;
  v_agent uuid;
  v_chat uuid;
  v_project uuid;
  v_subject_type text;
  v_subject_id text;
  v_private boolean;
  v_owner uuid;`;

  const inNamespace = (row: string, tenant: string): string =>
    `${row}.${m.tenant} ${limits.tenantless ? "is not distinct from" : "="} ${tenant} and ${row}.${m.owner} is not distinct from v_owner and ${asText(ctx, "memories", `${row}.${m.scope}`)} = v_scope and ${row}.${m.agent} is not distinct from v_agent and ${row}.${m.chat} is not distinct from v_chat and ${row}.${m.project} is not distinct from v_project${subject ? ` and ${row}.${m.subjectType} is not distinct from v_subject_type and ${row}.${m.subjectId} is not distinct from v_subject_id` : ""} and ${row}.${m.supersededBy} is null${live(row)}`;

  const checkPath = (path: string): string => `
  if ${path} is null or length(${path}) > 500 or ${path} !~ ${sqlString(PATH_PATTERN)} or ${path} ~ ${sqlString(DOT_SEGMENT)} then
    ${raise("% is not a path under /memories", "22023", "MEMORY_PATH", path)}
  end if;`;

  const checkContent = (content: string): string => `
  if length(${content}) > ${String(maxContent)} then
    ${raise("memory content is limited to % characters", "22023", "MEMORY_TOO_LARGE", String(maxContent))}
  end if;`;

  const subjectInsert = subject ? `, ${m.subjectType}, ${m.subjectId}` : "";

  const subjectValues = subject ? ", v_subject_type, v_subject_id" : "";

  const saved = (
    [
      ["model", "memory_save.model"],
      ["sourceMessage", "memory_save.source_message_id"],
      ["category", "memory_save.category"],
      ["confidence", "memory_save.confidence"],
      ["expiresAt", "memory_save.expires_at"],
    ] as const
  ).filter(([key]) => memory(key));

  const savedColumns = saved.map(([key]) => `, ${m[key]}`).join("");

  const savedValues = saved.map(([, value]) => `, ${value}`).join("");

  const forgetCheck = (row: string): string =>
    `${SERVICE_CALLER} or coalesce(${row}.${m.owner} = auth.uid(), false) or (${row}.${m.owner} is null and ${ctx.scope.can(`${row}.${m.tenant}`, manage)})`;

  const fileNotFound = (path: string): string =>
    raise("% not found", "P0002", "MEMORY_NOT_FOUND", path);

  const signature = (name: string, args: string): string =>
    `${fn(name)}(${args})`;

  const restoreAndPurge = (): string => `
-- Restores a deleted memory, with the same rights as memory_forget. Fails
-- when a live file already has its path.
create or replace function ${fn("memory_restore")}(memory_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${memories}%rowtype;
begin
  select * into v_row from ${memories} x where x.${m.id} = memory_restore.memory_id and x.${m.deletedAt} is not null;
  if not found or not (${forgetCheck("v_row")}) then
    return false;
  end if;
  update ${memories} x set ${m.deletedAt} = null, ${m.updatedAt} = now() where x.${m.id} = v_row.${m.id};
  return true;
exception when unique_violation then
  ${raise("% already exists", "23505", "MEMORY_EXISTS", `v_row.${m.path}`)}
end;
$$;
${userGrant(signature("memory_restore", "uuid"))}

${purgeSql(ctx, m)}`;

  return `${schemaPreamble(ctx)}
-- Memory for AI assistants. Core memory is a small set of files under
-- /memories that the model reads and edits with view, create, str_replace,
-- insert, delete and rename; archival memory is a list of facts found by
-- similarity. Each belongs to a user, an agent, a chat, a project, the
-- organization or a record.
create table if not exists ${memories} (
  ${m.id} uuid primary key default gen_random_uuid(),
  ${m.tenant} ${id}${limits.tenantless ? "" : " not null"},
  ${m.owner} uuid references auth.users (id) on delete cascade,
  ${m.scope} text not null default 'user' check (${m.scope} in (${SCOPES})),
  ${m.agent} uuid,
  ${m.chat} uuid${chatReference},
  ${m.project} uuid${projectReference},
  ${m.kind} text not null check (${m.kind} in ('core', 'archival')),
  ${m.path} text check (${m.path} ~ ${sqlString(PATH_PATTERN)} and ${m.path} !~ ${sqlString(DOT_SEGMENT)}),
  ${m.content} text not null check (length(${m.content}) <= ${String(maxContent)}),
  ${m.version} integer not null default 1,
  ${m.embedding} ${embedding.column},
  ${m.model} text,${line(memory("sourceMessage"), `${m.sourceMessage} text`)}
  ${m.supersededBy} uuid references ${memories} (${m.id}) on delete set null,${line(memory("subjectType"), `${m.subjectType} text`)}${line(memory("subjectId"), `${m.subjectId} text`)}${line(memory("category"), `${m.category} text check (${m.category} ~ ${sqlString(CATEGORY_PATTERN)})`)}${line(memory("confidence"), `${m.confidence} real check (${m.confidence} between 0 and 1)`)}${line(memory("expiresAt"), `${m.expiresAt} timestamptz`)}${line(memory("deletedAt"), `${m.deletedAt} timestamptz`)}${line(memory("useCount"), `${m.useCount} integer not null default 0`)}${line(memory("lastUsedAt"), `${m.lastUsedAt} timestamptz`)}${line(memory("origin"), `${m.origin} text not null default 'user' check (${m.origin} in (${ORIGINS}))`)}${line(memory("createdBy"), `${m.createdBy} uuid references auth.users (id) on delete set null`)}${line(memory("tsv"), `${m.tsv} tsvector generated always as (to_tsvector(${config}::regconfig, ${m.content})) stored`)}${line(memory("createdAt"), `${m.createdAt} timestamptz not null default now()`)}
  ${m.updatedAt} timestamptz not null default now(),
  check ((${m.kind} = 'core') = (${m.path} is not null)),
  constraint ${ctx.naming.rename("memories_embedding_model_check")} check (${m.embedding} is null or ${m.model} is not null),
  constraint ${ctx.naming.rename("memories_owner_check")} check (${m.scope} in (${SHARED}) or ${m.owner} is not null)${subject ? `,\n  constraint ${ctx.naming.rename("memories_subject_check")} check ((${m.scope} = 'record') = (${m.subjectId} is not null) and (${m.subjectId} is null) = (${m.subjectType} is null))` : ""}
);${limits.tenantless && ctx.owns("memories") ? `\nalter table ${memories} alter column ${m.tenant} drop not null;` : ""}
create unique index if not exists ${ctx.naming.rename("memories_path_idx")} on ${memories} (${m.tenant}, ${m.owner}, ${m.scope}, ${m.agent}, ${m.chat}, ${m.project}${subjectColumns}, ${m.path}) nulls not distinct
  where ${m.path} is not null and ${m.supersededBy} is null${live("")};
create index if not exists ${ctx.naming.rename("memories_owner_idx")} on ${memories} (${m.owner}, ${m.tenant}) where ${m.owner} is not null;
create index if not exists ${ctx.naming.rename("memories_tenant_idx")} on ${memories} (${m.tenant}, ${m.scope});
create index if not exists ${ctx.naming.rename("memories_chat_idx")} on ${memories} (${m.chat}) where ${m.chat} is not null;
create index if not exists ${ctx.naming.rename("memories_project_idx")} on ${memories} (${m.project}) where ${m.project} is not null;
${subject ? `create index if not exists ${ctx.naming.rename("memories_subject_idx")} on ${memories} (${m.subjectType}, ${m.subjectId}) where ${m.subjectId} is not null;\n` : ""}${memory("deletedAt") ? `create index if not exists ${ctx.naming.rename("memories_deleted_idx")} on ${memories} (${m.deletedAt}) where ${m.deletedAt} is not null;\n` : ""}${memory("expiresAt") ? `create index if not exists ${ctx.naming.rename("memories_expires_idx")} on ${memories} (${m.expiresAt}) where ${m.expiresAt} is not null;\n` : ""}create index if not exists ${ctx.naming.rename("memories_superseded_idx")} on ${memories} (${m.supersededBy}) where ${m.supersededBy} is not null;
${memory("createdBy") ? `create index if not exists ${ctx.naming.rename("memories_created_by_idx")} on ${memories} (${m.createdBy}) where ${m.createdBy} is not null;\n` : ""}${vectorIndexSql(
    embedding.target,
    {
      table: memories,
      dropFrom: ctx.rerunnable
        ? sqlIdent(ctx.tableName("memories").schema)
        : undefined,
      column: m.embedding,
      opclass: embedding.opclass,
      fullName: ctx.naming.rename("memories_embedding_idx"),
      binaryName: ctx.naming.rename("memories_embedding_bit_idx"),
    },
  )}
${memory("tsv") ? `create index if not exists ${ctx.naming.rename("memories_tsv_idx")} on ${memories} using gin (${m.tsv});\n` : ""}create index if not exists ${ctx.naming.rename("memories_pending_embedding_idx")} on ${memories} (${m.updatedAt})
  where ${m.embedding} is null and ${m.supersededBy} is null${live("")};
alter table ${memories} enable row level security;
${revokeTable(memories)}
grant select on ${memories} to authenticated;
grant all on ${memories} to service_role;
${renderPolicy(makePolicy({ table: memories, name: ctx.naming.rename("memories_read"), command: "select", roles: ["authenticated"], using: `((${m.owner} = (select auth.uid()) and ${limits.tenantless ? `(${m.tenant} is null or ${ctx.scope.check(m.tenant, read)})` : ctx.scope.check(m.tenant, read)}) or (${m.owner} is null and ${ctx.scope.check(m.tenant, read)}))${live("")}` }), { target: memories })}

-- One embedding per message, so an assistant can recall earlier chats.
-- Temporary chats get none.
create table if not exists ${messageEmbeddings} (
  ${e.chat} uuid not null${chatReference},
  ${e.message} text not null,
  ${e.user} uuid not null references auth.users (id) on delete cascade,
  ${e.tenant} ${id} not null,
  ${e.embedding} ${embedding.column} not null,
  ${e.model} text not null,${line(message("createdAt"), `${e.createdAt} timestamptz not null default now()`)}
  primary key (${e.chat}, ${e.message})
);${unique("messageEmbeddings", "message", `${e.chat}, ${e.message}`)}
create index if not exists ${sqlIdent(`${ctx.tableName("messageEmbeddings").name}_user_idx`)} on ${messageEmbeddings} (${e.user}, ${e.tenant});
${vectorIndexSql(embedding.target, {
  table: messageEmbeddings,
  dropFrom: ctx.rerunnable
    ? sqlIdent(ctx.tableName("messageEmbeddings").schema)
    : undefined,
  column: e.embedding,
  opclass: embedding.opclass,
  fullName: sqlIdent(
    `${ctx.tableName("messageEmbeddings").name}_embedding_idx`,
  ),
  binaryName: sqlIdent(
    `${ctx.tableName("messageEmbeddings").name}_embedding_bit_idx`,
  ),
})}
alter table ${messageEmbeddings} enable row level security;
${revokeTable(messageEmbeddings)}
grant select on ${messageEmbeddings} to authenticated;
grant all on ${messageEmbeddings} to service_role;
${renderPolicy(makePolicy({ table: messageEmbeddings, name: sqlIdent(`${ctx.tableName("messageEmbeddings").name}_read`), command: "select", roles: ["authenticated"], using: `${e.user} = (select auth.uid())` }), { target: messageEmbeddings })}

-- A core memory file, or the files under a directory, or null.
create or replace function ${fn("memory_view")}(tenant ${id}, path text default '/memories', ns jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare${declare}
  v_row ${memories}%rowtype;
  v_entries jsonb;
begin${namespace("memory_view", false)}${checkPath("memory_view.path")}
  select * into v_row from ${memories} x
  where ${inNamespace("x", "memory_view.tenant")} and x.${m.path} = memory_view.path;
  if found then
    return jsonb_build_object('type', 'file', 'path', v_row.${m.path}, 'content', v_row.${m.content}, 'version', v_row.${m.version}, 'updated_at', v_row.${m.updatedAt});
  end if;
  select jsonb_agg(jsonb_build_object('path', x.${m.path}, 'size', length(x.${m.content}), 'updated_at', x.${m.updatedAt}) order by x.${m.path})
  into v_entries
  from ${memories} x
  where ${inNamespace("x", "memory_view.tenant")} and x.${m.path} like replace(replace(memory_view.path, '_', '\\_'), '%', '\\%') || '/%';
  if v_entries is null and memory_view.path <> '/memories' then
    return null;
  end if;
  return jsonb_build_object('type', 'directory', 'path', memory_view.path, 'entries', coalesce(v_entries, '[]'));
end;
$$;
${userGrant(signature("memory_view", `${id}, text, jsonb`))}

-- Creates or overwrites a core memory file. expected_version 0 means the
-- file must not exist yet; another number must match its version. origin
-- says who wrote the content (user, agent, import or system).
drop function if exists ${signature("memory_create", `${id}, text, text, jsonb, integer`)};
create or replace function ${fn("memory_create")}(tenant ${id}, path text, content text, ns jsonb default '{}', expected_version integer default null, origin text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare${declare}
  v_row ${memories}%rowtype;
begin${namespace("memory_create", true)}${checkPath("memory_create.path")}${checkContent("memory_create.content")}${checkOrigin("memory_create")}
  select * into v_row from ${memories} x
  where ${inNamespace("x", "memory_create.tenant")} and x.${m.path} = memory_create.path
  for update;
  if found then
    if memory_create.expected_version is not null and memory_create.expected_version <> v_row.${m.version} then
      ${raise("% changed since version %", "40001", "MEMORY_CONFLICT", "memory_create.path", "memory_create.expected_version")}
    end if;
    update ${memories} x set ${m.content} = memory_create.content, ${m.version} = x.${m.version} + 1, ${m.embedding} = null${originUpdate("memory_create")}, ${m.updatedAt} = now()
    where x.${m.id} = v_row.${m.id}
    returning * into v_row;
  else
    if coalesce(memory_create.expected_version, 0) <> 0 then
      ${fileNotFound("memory_create.path")}
    end if;
    insert into ${memories} (${m.tenant}, ${m.owner}, ${m.scope}, ${m.agent}, ${m.chat}, ${m.project}${subjectInsert}, ${m.kind}, ${m.path}, ${m.content}${originInsert})
    values (memory_create.tenant, v_owner, ${ctx.cast("memories", "scope", "v_scope")}, v_agent, v_chat, v_project${subjectValues}, 'core', memory_create.path, memory_create.content${originValues("memory_create")})
    returning * into v_row;
  end if;
  return ${memoryJson("v_row")};
end;
$$;
${userGrant(signature("memory_create", `${id}, text, text, jsonb, integer, text`))}

-- Replaces old_text with new_text in a core memory file; old_text has to
-- appear exactly once.
drop function if exists ${signature("memory_str_replace", `${id}, text, text, text, jsonb`)};
create or replace function ${fn("memory_str_replace")}(tenant ${id}, path text, old_text text, new_text text, ns jsonb default '{}', origin text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare${declare}
  v_row ${memories}%rowtype;
  v_matches integer;
begin${namespace("memory_str_replace", true)}${checkPath("memory_str_replace.path")}${checkOrigin("memory_str_replace")}
  ${loadRecordUnguarded(
    `select * into v_row from ${memories} x
  where ${inNamespace("x", "memory_str_replace.tenant")} and x.${m.path} = memory_str_replace.path
  for update;`,
    fileNotFound("memory_str_replace.path"),
    "guard in function",
  )}
  if coalesce(length(memory_str_replace.old_text), 0) = 0 then
    ${raise("old_text is empty", "22023", "MEMORY_NO_MATCH")}
  end if;
  v_matches := (length(v_row.${m.content}) - length(replace(v_row.${m.content}, memory_str_replace.old_text, ''))) / length(memory_str_replace.old_text);
  if v_matches = 0 then
    ${raise("old_text does not appear in %", "22023", "MEMORY_NO_MATCH", "memory_str_replace.path")}
  elsif v_matches > 1 then
    ${raise("old_text appears % times in %", "22023", "MEMORY_AMBIGUOUS", "v_matches", "memory_str_replace.path")}
  end if;${checkContent(`replace(v_row.${m.content}, memory_str_replace.old_text, coalesce(memory_str_replace.new_text, ''))`)}
  update ${memories} x set
    ${m.content} = replace(x.${m.content}, memory_str_replace.old_text, coalesce(memory_str_replace.new_text, '')),
    ${m.version} = x.${m.version} + 1, ${m.embedding} = null${originUpdate("memory_str_replace")}, ${m.updatedAt} = now()
  where x.${m.id} = v_row.${m.id}
  returning * into v_row;
  return ${memoryJson("v_row")};
end;
$$;
${userGrant(signature("memory_str_replace", `${id}, text, text, text, jsonb, text`))}

-- Inserts text after line insert_line (0 inserts at the top).
drop function if exists ${signature("memory_insert", `${id}, text, integer, text, jsonb`)};
create or replace function ${fn("memory_insert")}(tenant ${id}, path text, insert_line integer, insert_text text, ns jsonb default '{}', origin text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare${declare}
  v_row ${memories}%rowtype;
  v_lines text[];
  v_content text;
begin${namespace("memory_insert", true)}${checkPath("memory_insert.path")}${checkOrigin("memory_insert")}
  ${loadRecordUnguarded(
    `select * into v_row from ${memories} x
  where ${inNamespace("x", "memory_insert.tenant")} and x.${m.path} = memory_insert.path
  for update;`,
    fileNotFound("memory_insert.path"),
    "guard in function",
  )}
  v_lines := case when v_row.${m.content} = '' then '{}'::text[] else string_to_array(v_row.${m.content}, E'\\n') end;
  if memory_insert.insert_line < 0 or memory_insert.insert_line > coalesce(array_length(v_lines, 1), 0) then
    ${raise("line % is outside the file", "22023", "MEMORY_LINE", "memory_insert.insert_line")}
  end if;
  v_content := array_to_string(v_lines[1:memory_insert.insert_line] || string_to_array(coalesce(memory_insert.insert_text, ''), E'\\n') || v_lines[memory_insert.insert_line + 1:], E'\\n');${checkContent("v_content")}
  update ${memories} x set ${m.content} = v_content, ${m.version} = x.${m.version} + 1, ${m.embedding} = null${originUpdate("memory_insert")}, ${m.updatedAt} = now()
  where x.${m.id} = v_row.${m.id}
  returning * into v_row;
  return ${memoryJson("v_row")};
end;
$$;
${userGrant(signature("memory_insert", `${id}, text, integer, text, jsonb, text`))}

-- Deletes a file, or a directory and everything under it, and returns the
-- count. A deleted file stays restorable until purge_memories removes it.
create or replace function ${fn("memory_delete")}(tenant ${id}, path text, ns jsonb default '{}')
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare${declare}
  v_count integer;
begin${namespace("memory_delete", true)}${checkPath("memory_delete.path")}
  ${memory("deletedAt") ? `update ${memories} x set ${m.deletedAt} = now(), ${m.updatedAt} = now()` : `delete from ${memories} x`}
  where ${inNamespace("x", "memory_delete.tenant")}
    and (x.${m.path} = memory_delete.path or x.${m.path} like replace(replace(memory_delete.path, '_', '\\_'), '%', '\\%') || '/%');
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${userGrant(signature("memory_delete", `${id}, text, jsonb`))}

-- Moves a file or a directory. Fails when the target already exists.
create or replace function ${fn("memory_rename")}(tenant ${id}, old_path text, new_path text, ns jsonb default '{}')
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare${declare}
  v_count integer;
  v_prefix text := replace(replace(memory_rename.old_path, '_', '\\_'), '%', '\\%') || '/%';
begin${namespace("memory_rename", true)}${checkPath("memory_rename.old_path")}${checkPath("memory_rename.new_path")}
  if memory_rename.new_path = memory_rename.old_path or memory_rename.new_path like v_prefix then
    ${raise("cannot move % into itself", "22023", "MEMORY_PATH", "memory_rename.old_path")}
  end if;
  if exists (
    select 1 from ${memories} x
    where ${inNamespace("x", "memory_rename.tenant")}
      and (x.${m.path} = memory_rename.new_path or x.${m.path} like replace(replace(memory_rename.new_path, '_', '\\_'), '%', '\\%') || '/%')
  ) then
    ${raise("% already exists", "23505", "MEMORY_EXISTS", "memory_rename.new_path")}
  end if;
  update ${memories} x set
    ${m.path} = memory_rename.new_path || substr(x.${m.path}, length(memory_rename.old_path) + 1),
    ${m.version} = x.${m.version} + 1, ${m.updatedAt} = now()
  where ${inNamespace("x", "memory_rename.tenant")}
    and (x.${m.path} = memory_rename.old_path or x.${m.path} like v_prefix);
  get diagnostics v_count = row_count;
  if v_count = 0 then
    ${fileNotFound("memory_rename.old_path")}
  end if;
  return v_count;
end;
$$;
${userGrant(signature("memory_rename", `${id}, text, text, jsonb`))}

-- The memories of a namespace, core files by path or archival facts newest first.
create or replace function ${fn("memory_list")}(tenant ${id}, ns jsonb default '{}', kind text default 'core', max_rows integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare${declare}
  v_rows jsonb;
begin${namespace("memory_list", false)}
  select coalesce(jsonb_agg(${memoryJson("x")} order by x.${m.path}, ${createdAt("x")} desc), '[]') into v_rows
  from (
    select * from ${memories} y
    where ${inNamespace("y", "memory_list.tenant")}${fresh("y")} and ${asText(ctx, "memories", `y.${m.kind}`)} = memory_list.kind
    order by y.${m.path}, ${createdAt("y")} desc
    limit least(greatest(memory_list.max_rows, 1), 1000)
  ) x;
  return v_rows;
end;
$$;
${userGrant(signature("memory_list", `${id}, jsonb, text, integer`))}

${memoryPagesSql(ctx, { m, has: (column) => ctx.has("memories", column), memories, live, fresh, createdAt, memoryJson, namespace: (name) => namespace(name, false), declare, inNamespace })}

-- Saves an archival fact, with its embedding when the caller has one, a
-- category, a confidence from 0 to 1 that weighs it in searches, and the time
-- it expires. An embedding needs the model that made it; origin says who
-- wrote the fact.
drop function if exists ${signature("memory_save", `${id}, text, jsonb, ${embedding.type}, text, text`)};
drop function if exists ${signature("memory_save", `${id}, text, jsonb, ${embedding.type}, text, text, text, real, timestamptz`)};
create or replace function ${fn("memory_save")}(
  tenant ${id},
  content text,
  ns jsonb default '{}',
  embedding ${embedding.type} default null,
  model text default null,
  source_message_id text default null,
  category text default null,
  confidence real default null,
  expires_at timestamptz default null,
  origin text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare${declare}
  v_row ${memories}%rowtype;
begin${namespace("memory_save", true)}
  if coalesce(length(memory_save.content), 0) = 0 then
    ${raise("memory content is empty", "22023", "MEMORY_EMPTY")}
  end if;${checkContent("memory_save.content")}
  if memory_save.confidence is not null and not memory_save.confidence between 0 and 1 then
    ${raise("confidence % is not between 0 and 1", "22023", "MEMORY_CONFIDENCE", "memory_save.confidence")}
  end if;
  if memory_save.category is not null and memory_save.category !~ ${sqlString(CATEGORY_PATTERN)} then
    ${raise("category % is not a lowercase slug", "22023", "MEMORY_CATEGORY", "memory_save.category")}
  end if;
  if memory_save.embedding is not null and memory_save.model is null then
    ${raise("an embedding needs the model that made it", "22023", "MEMORY_MODEL_REQUIRED")}
  end if;${checkOrigin("memory_save")}
  insert into ${memories} (${m.tenant}, ${m.owner}, ${m.scope}, ${m.agent}, ${m.chat}, ${m.project}${subjectInsert}, ${m.kind}, ${m.content}, ${m.embedding}${savedColumns}${originInsert})
  values (memory_save.tenant, v_owner, ${ctx.cast("memories", "scope", "v_scope")}, v_agent, v_chat, v_project${subjectValues}, 'archival', memory_save.content, memory_save.embedding${savedValues}${originValues("memory_save")})
  returning * into v_row;${capSql(ctx, limits, m, createdAt("y"))}
  return ${memoryJson("v_row")};
end;
$$;
${userGrant(signature("memory_save", `${id}, text, jsonb, ${embedding.type}, text, text, text, real, timestamptz, text`))}

-- Archival facts of a namespace ranked by reciprocal rank fusion of vector
-- and full-text search, weighed by confidence, each with its rank. ns is one
-- namespace or a list of up to ${String(MAX_SEARCH_NAMESPACES)}, searched as one set: every namespace
-- passes the same checks as alone, all lie in the one tenant, and their
-- private facts belong to one user (the caller, or for the service role the
-- one owner_id they name), so a search never crosses tenants or users. A query
-- embedding needs the model that made it and is compared only with facts
-- that model embedded. origins keeps facts from those origins. The service
-- role also gets each fact's cosine similarity; a signed-in caller gets the
-- rank only, so similarity scores can't be used to probe the vectors.
-- Counts each fact it returns as a use. Volatile because it sets
-- hnsw.iterative_scan, which it puts back before returning so the rest of
-- the caller's transaction keeps its own setting.
drop function if exists ${signature("memory_search", `${id}, ${embedding.type}, text, jsonb, integer`)};
create or replace function ${fn("memory_search")}(
  tenant ${id},
  query_embedding ${embedding.type} default null,
  query_text text default null,
  ns jsonb default '{}',
  k integer default 8,
  model text default null,
  origins text[] default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare${declare}
  v_rows jsonb;
  v_candidates integer := least(greatest(memory_search.k, 1) * 4, 400);
  v_scan text := current_setting('hnsw.iterative_scan', true);
  v_list jsonb := case when jsonb_typeof(memory_search.ns) = 'array' then memory_search.ns else jsonb_build_array(coalesce(memory_search.ns, '{}'::jsonb)) end;
  v_ns jsonb;
  v_user uuid;
  v_ids uuid[] := '{}';
begin
  if jsonb_array_length(v_list) not between 1 and ${String(MAX_SEARCH_NAMESPACES)} then
    ${raise(`a memory search names 1 to ${String(MAX_SEARCH_NAMESPACES)} namespaces, not %`, "22023", "MEMORY_NAMESPACE", "jsonb_array_length(v_list)")}
  end if;
  if memory_search.query_embedding is not null and memory_search.model is null then
    ${raise("a query embedding needs the model that made it", "22023", "MEMORY_MODEL_REQUIRED")}
  end if;
  for v_ns in select e.value from jsonb_array_elements(v_list) e loop${namespace("memory_search", false, "v_ns")}
    if v_owner is not null and v_user is not null and v_owner <> v_user then
      ${raise("ns % names another user than the namespaces before it", "22023", "MEMORY_NAMESPACE", "v_ns")}
    end if;
    v_user := coalesce(v_user, v_owner);
    v_ids := v_ids || array(
      select x.${m.id} from ${memories} x
      where ${inNamespace("x", "memory_search.tenant")}${fresh("x")} and x.${m.kind} = 'archival'
        and (memory_search.origins is null or ${memory("origin") ? `x.${m.origin}` : "'user'"} = any(memory_search.origins))
    );
  end loop;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  with scoped as materialized (
    select distinct u.id from unnest(v_ids) u(id)
  ),
  ${nearestHitsSql(embedding.target, {
    columns: [[`t.${m.id}`, "id"]],
    from: `${memories} t`,
    column: `t.${m.embedding}`,
    query: "memory_search.query_embedding",
    where: `memory_search.query_embedding is not null and t.${m.embedding} is not null and t.${m.model} = memory_search.model and t.${m.id} in (select scoped.id from scoped)`,
    limit: "v_candidates",
    setSize: "(select count(*) from scoped)",
  })},
  vector_ranked as (
    select h.id, h.distance, row_number() over (order by h.distance) as rank from vector_hits h
  ),
  text_ranked as (
    select t.${m.id} as id, row_number() over (order by ts_rank_cd(${tsv("t")}, q) desc) as rank
    from ${memories} t, websearch_to_tsquery(${config}::regconfig, memory_search.query_text) q
    where memory_search.query_text is not null and ${tsv("t")} @@ q and t.${m.id} in (select scoped.id from scoped)
    limit v_candidates
  ),
  fused as materialized (
    select r.id, r.distance, r.score${memory("confidence") ? ` * coalesce(t.${m.confidence}, 1)` : ""} as score
    from (
      select coalesce(v.id, x.id) as id, v.distance,
        coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as score
      from vector_ranked v full join text_ranked x on x.id = v.id
    ) r join ${memories} t on t.${m.id} = r.id
    order by score desc
    limit least(greatest(memory_search.k, 1), 100)
  )${
    memory("useCount") || memory("lastUsedAt")
      ? `,
  used as (
    update ${memories} t set ${[memory("useCount") ? `${m.useCount} = t.${m.useCount} + 1` : "", memory("lastUsedAt") ? `${m.lastUsedAt} = now()` : ""].filter(Boolean).join(", ")}
    from fused f where t.${m.id} = f.id
  )`
      : ""
  }
  select coalesce(jsonb_agg(${memoryJson("t")} || jsonb_build_object('score', f.score, 'rank', f.rank) || case when ${SERVICE_CALLER} then jsonb_build_object('similarity', 1 - f.distance) else '{}'::jsonb end order by f.rank), '[]')
  into v_rows
  from (select g.*, row_number() over (order by g.score desc) as rank from fused g) f join ${memories} t on t.${m.id} = f.id;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return v_rows;
end;
$$;
${userGrant(signature("memory_search", `${id}, ${embedding.type}, text, jsonb, integer, text, text[]`))}

-- Forgets a memory: its owner, an admin for organization or record memory,
-- or the service role. superseded_by points a replaced fact at its
-- successor; otherwise the memory is deleted and stays restorable until
-- purge_memories removes it.
create or replace function ${fn("memory_forget")}(memory_id uuid, superseded_by uuid default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${memories}%rowtype;
begin
  select * into v_row from ${memories} x where x.${m.id} = memory_forget.memory_id;
  if not found or not (${forgetCheck("v_row")}) then
    return false;
  end if;
  if memory_forget.superseded_by is null then
    ${memory("deletedAt") ? `update ${memories} x set ${m.deletedAt} = coalesce(x.${m.deletedAt}, now()), ${m.updatedAt} = now()` : `delete from ${memories} x`} where x.${m.id} = v_row.${m.id};
  else
    update ${memories} x set ${m.supersededBy} = memory_forget.superseded_by, ${m.updatedAt} = now() where x.${m.id} = v_row.${m.id};
  end if;
  return true;
end;
$$;
${userGrant(signature("memory_forget", "uuid, uuid"))}
${memory("deletedAt") ? restoreAndPurge() : ""}
-- content_hash is the md5 of the content that was embedded: a memory edited
-- since then keeps waiting instead of taking a vector of its old text.
drop function if exists ${signature("set_memory_embedding", `uuid, ${embedding.type}, text`)};
create or replace function ${fn("set_memory_embedding")}(memory_id uuid, embedding ${embedding.type}, model text default null, content_hash text default null)
returns boolean
language sql
security definer
set search_path = ''
as $$
  update ${memories} x set ${m.embedding} = set_memory_embedding.embedding, ${m.model} = set_memory_embedding.model
  where x.${m.id} = set_memory_embedding.memory_id
    and (set_memory_embedding.content_hash is null or md5(x.${m.content}) = set_memory_embedding.content_hash)
  returning true
$$;
${serviceGrant(signature("set_memory_embedding", `uuid, ${embedding.type}, text, text`))}

-- Stores embeddings for many memories ({"items": [{"id", "hash", "embedding"}]})
-- and returns how many it stored; one whose content no longer matches its
-- hash keeps waiting.
create or replace function ${fn("set_memory_embeddings")}(items jsonb, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_items jsonb := case when jsonb_typeof(set_memory_embeddings.items) = 'object' then set_memory_embeddings.items -> 'items' else set_memory_embeddings.items end;
  v_count integer;
begin
  if set_memory_embeddings.model is null then
    ${raise("embeddings need the model that made them", "22023", "MEMORY_MODEL_REQUIRED")}
  end if;
  update ${memories} x set
    ${m.embedding} = (e.value ->> 'embedding')::${embedding.column},
    ${m.model} = set_memory_embeddings.model
  from jsonb_array_elements(case when jsonb_typeof(v_items) = 'array' then v_items else '[]' end) e
  where x.${m.id} = (e.value ->> 'id')::uuid and md5(x.${m.content}) = e.value ->> 'hash';
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${serviceGrant(signature("set_memory_embeddings", "jsonb, text"))}

-- Memories edited since they were embedded, for the embed worker, with the
-- md5 of each content it passes back to set_memory_embeddings.
create or replace function ${fn("pending_memory_embeddings")}(batch integer default 64)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x.${m.id}, 'content', x.${m.content}, 'hash', md5(x.${m.content}))), '[]')
  from (
    select * from ${memories} y where y.${m.embedding} is null and y.${m.supersededBy} is null${live("y")}${fresh("y")}
    order by y.${m.updatedAt}
    limit least(greatest(pending_memory_embeddings.batch, 1), 2048)
  ) x
$$;
${serviceGrant(signature("pending_memory_embeddings", "integer"))}

-- Stores a message's embedding with the model that made it. Returns false
-- for temporary chats.
create or replace function ${fn("set_ai_message_embedding")}(
  chat_id uuid,
  message_id text,
  user_id uuid,
  tenant ${id},
  embedding ${embedding.type},
  model text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin${temporaryCheck}
  if set_ai_message_embedding.model is null then
    ${raise("an embedding needs the model that made it", "22023", "MEMORY_MODEL_REQUIRED")}
  end if;
  insert into ${messageEmbeddings} (${e.chat}, ${e.message}, ${e.user}, ${e.tenant}, ${e.embedding}, ${e.model})
  values (set_ai_message_embedding.chat_id, set_ai_message_embedding.message_id, set_ai_message_embedding.user_id, set_ai_message_embedding.tenant, set_ai_message_embedding.embedding, set_ai_message_embedding.model)
  on conflict (${e.chat}, ${e.message}) do update set ${e.embedding} = excluded.${e.embedding}, ${e.model} = excluded.${e.model};
  return true;
end;
$$;
${serviceGrant(signature("set_ai_message_embedding", `uuid, text, uuid, ${id}, ${embedding.type}, text`))}

-- The caller's earlier messages closest to a query, other than in
-- exclude_chat, among those embedded by the query's model. Each has its rank;
-- only the service role also gets the cosine similarity. Volatile and
-- restores hnsw.iterative_scan, as memory_search.
drop function if exists ${signature("recall_ai_messages", `${id}, ${embedding.type}, integer, uuid, uuid`)};
create or replace function ${fn("recall_ai_messages")}(
  tenant ${id},
  query_embedding ${embedding.type},
  model text,
  k integer default 5,
  exclude_chat uuid default null,
  owner uuid default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_user uuid := case when ${SERVICE_CALLER} then recall_ai_messages.owner else auth.uid() end;
  v_rows jsonb;
  v_scan text := current_setting('hnsw.iterative_scan', true);
begin
  if recall_ai_messages.model is null then
    ${raise("a query embedding needs the model that made it", "22023", "MEMORY_MODEL_REQUIRED")}
  end if;
  if v_user is null then
    return '[]';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  with ${nearestHitsSql(embedding.target, {
    columns: [
      [`x.${e.chat}`, "chat_id"],
      [`x.${e.message}`, "message_id"],
    ],
    from: `${messageEmbeddings} x`,
    column: `x.${e.embedding}`,
    query: "recall_ai_messages.query_embedding",
    where: recalled,
    limit: "least(greatest(recall_ai_messages.k, 1), 50)",
  })}
  select coalesce(jsonb_agg(jsonb_build_object('chat_id', r.chat_id, 'message_id', r.message_id, 'rank', r.rank) || case when ${SERVICE_CALLER} then jsonb_build_object('similarity', 1 - r.distance) else '{}'::jsonb end order by r.rank), '[]')
  into v_rows
  from (
    select h.*, row_number() over (order by h.distance) as rank from vector_hits h
  ) r;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return v_rows;
end;
$$;
${userGrant(signature("recall_ai_messages", `${id}, ${embedding.type}, text, integer, uuid, uuid`))}

${memoryDocumentsSql(ctx, maxContent)}`;
}

export const MEMORY: BlockSqlDefinition = {
  name: "memory",
  scopes: ["tenant"],
  title: "Memory",
  description:
    "Memory for AI assistants: core memory as files under /memories edited with view, create, str_replace, insert, delete and rename with version checks; archival facts with hybrid similarity search; message embeddings to recall earlier chats, skipped for temporary chats; and versioned documents under an opaque scope key for agent runtimes such as eve.",
  requires: ["memberships", "permissions", "vector-search"],
  integrates: ["ai-chat"],
  target: "schema",
  version: 8,
  names: NAMES,
  upgrades: [
    {
      from: 7,
      description:
        "memory_search takes one namespace or a list of up to 20 in ns and searches them as one set. Every namespace passes the same checks as alone, all lie in the tenant of the call, and their private facts belong to one user, so a search never crosses tenants or users. A call with one namespace returns what it did.",
      sql: () => "",
    },
    {
      from: 6,
      description:
        "memory_search and recall_ai_messages no longer miss rows of a small namespace or user in a large shared table. They compare every vector of a set of up to 10,000, and search a larger one exactly when the index finds fewer rows than it was asked for.",
      sql: () => "",
    },
    {
      from: 5,
      description:
        "Embeddings are pinned to their model, and memories record their origin. memories.embedding_model and memory_message_embeddings.embedding_model are no longer optional; a memory with an embedding needs a model (memories_embedding_model_check) and a message embedding always has one. memory_search and recall_ai_messages take the query's model and compare it only with vectors of that model, and return a rank, with the cosine similarity for the service role only. memories gains origin (user, agent, import or system, default user) and created_by; memory_search filters by origins, and memory_create, memory_str_replace, memory_insert and memory_save take an origin. Memories with an embedding but no model lose the embedding, so embedPending embeds them again; message embeddings without a model are deleted, since no recall could match them.",
      sql: (ctx) => {
        const memories = ctx.table("memories");
        const embedding = ctx.col("memories", "embedding");
        const model = ctx.col("memories", "model");
        const messages = ctx.table("messageEmbeddings");
        const messageModel = ctx.col("messageEmbeddings", "model");

        return `update ${memories} x set ${embedding} = null where x.${embedding} is not null and x.${model} is null;
delete from ${messages} x where x.${messageModel} is null;`;
      },
    },
  ],
  build,
};
