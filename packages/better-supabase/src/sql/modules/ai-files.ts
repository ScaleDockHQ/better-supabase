import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { Columns } from "./module-columns.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import {
  extraFieldsArg,
  extraFieldsJson,
  raise,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { bucketOptions } from "./ai-files-bucket.ts";
import { contract, FILE_KEYS } from "./ai-files-contract.ts";
import { aiFileDocumentSql } from "./ai-files-documents.ts";
import {
  aiDocumentSubject,
  DOCUMENTS,
  FILES,
  NAMES,
  PROVIDER_FILES,
  SUGGESTIONS,
  provenanceUpgrade,
  TRAINED_ALGORITHMIC_MEDIA,
} from "./ai-files-names.ts";
import { aiFilePageSql } from "./ai-files-pages.ts";
import { lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

/** An IPTC digital source type URI, the vocabulary C2PA actions use. */
const IPTC_SOURCE_TYPE =
  "^http://cv\\.iptc\\.org/newscodes/digitalsourcetype/[A-Za-z]+$";

/** Each column's quoted name, empty for one the app's table lacks. */
function columnsOf<T extends Readonly<Record<string, string>>>(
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

type Pair = readonly [string, string];

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const f = columnsOf(ctx, "files", FILES);
  const pf = columnsOf(ctx, "providerFiles", PROVIDER_FILES);
  const d = columnsOf(ctx, "documents", DOCUMENTS);
  const sg = columnsOf(ctx, "suggestions", SUGGESTIONS);
  const files = ctx.table("files");
  const providerFiles = ctx.table("providerFiles");
  const documents = ctx.table("documents");
  const versionsBlock = ctx.of("versions");
  const versions = versionsBlock.table("versions");
  const v = (column: string): string => versionsBlock.col("versions", column);
  const subject = sqlString(aiDocumentSubject(ctx));
  const suggestions = ctx.table("suggestions");
  const permissions = moduleOperations("ai-files");
  const upload = ctx.permission("upload", permissions.upload);
  const manage = ctx.permission("manage", permissions.manage);
  const { bucket, maxSize, mimeTypes } = bucketOptions(ctx);
  const bucketLiteral = sqlString(bucket);
  const pendingTtl = ctx.text("pendingTtl", "1 day");

  const chatReadable = ctx.installed("ai-chat")
    ? (chat: string): string =>
        `(${chat} is not null and ${ctx.of("ai-chat").fn("ai_chat_can_read")}(${chat}))`
    : (): string => "false";

  const mimeCheck =
    mimeTypes.length === 0
      ? ""
      : `
  if not (lower(media_type) like any (array[${mimeTypes.map((type) => sqlString(type.replaceAll("*", "%"))).join(", ")}])) then
    ${raise("media type % is not allowed", "22023", "AI_FILE_TYPE", "media_type")}
  end if;`;

  const policy = (name: string): string => `bsb_ai_files_${name}`;
  const extras = ctx.extraColumns("files", FILE_KEYS);

  const tablePolicy = (table: string, name: string): string =>
    ctx.owns(table) ? name : `bsb_${name}`;

  const or = (
    table: string,
    row: string,
    logical: string,
    missing: string,
  ): string =>
    ctx.has(table, logical) ? `${row}.${ctx.col(table, logical)}` : missing;

  const present = (table: string, pairs: readonly Pair[]): readonly Pair[] =>
    pairs.filter(([logical]) => ctx.has(table, logical));

  const columnList = (table: string, pairs: readonly Pair[]): string =>
    present(table, pairs)
      .map(([logical]) => ctx.col(table, logical))
      .join(", ");

  const valueList = (table: string, pairs: readonly Pair[]): string =>
    present(table, pairs)
      .map(([, value]) => value)
      .join(", ");

  const sets = (
    table: string,
    pairs: readonly Pair[],
    separator: string,
  ): string =>
    present(table, pairs)
      .map(([logical, value]) => `${ctx.col(table, logical)} = ${value}`)
      .join(separator);

  // A null logical name marks a table constraint.
  const create = (
    table: string,
    entries: readonly (readonly [string | null, string])[],
  ): string =>
    `create table if not exists ${ctx.table(table)} (
  ${entries
    .filter(([logical]) => logical === null || ctx.has(table, logical))
    .map(([, text]) => text)
    .join(",\n  ")}
);`;

  const index = (table: string, logical: string, text: string): string =>
    ctx.has(table, logical) ? `\n${text}` : "";

  const fileJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${f.id}, 'organization_id', ${row}.${f.tenant}, 'owner_id', ${row}.${f.owner}, 'chat_id', ${row}.${f.chat}, 'project_id', ${or("files", row, "project", "null")}, 'bucket', ${row}.${f.bucket}, 'path', ${row}.${f.path}, 'media_type', ${row}.${f.mediaType}, 'filename', ${row}.${f.filename}, 'byte_size', ${row}.${f.size}, 'sha256', ${or("files", row, "sha256", "null")}, 'status', ${row}.${f.status}, 'source', ${or("files", row, "source", "'upload'")}, 'ai_generated', ${or("files", row, "aiGenerated", "false")}, 'digital_source_type', ${or("files", row, "digitalSourceType", "null")}, 'c2pa_status', ${or("files", row, "c2paStatus", "null")}, 'created_at', ${row}.${f.createdAt}, 'uploaded_at', ${or("files", row, "uploadedAt", "null")}, 'expires_at', ${or("files", row, "expiresAt", "null")}${extraFieldsJson(row, extras)})`;

  const setExtras = (name: string): string =>
    writeExtraColumns(
      files,
      extras,
      `${name}.fields`,
      `x.${f.id} = v_row.${f.id}`,
      "v_row",
    );

  const ofDocument = (row: string, document: string): string =>
    `${row}.${v("subjectType")} = ${subject} and ${row}.${v("subjectId")} = ${document}::text`;

  // The owner, an ai_chat admin of the organization, or a reader of the chat
  // the file or document belongs to.
  const readable = (
    prefix: string,
    owner: string,
    tenant: string,
    chat: string,
  ): string =>
    `(${prefix}${owner} = (select auth.uid()) or ${prefix === "" ? ctx.scope.check(tenant, manage) : ctx.scope.can(`${prefix}${tenant}`, manage)} or ${chatReadable(`${prefix}${chat}`)})`;

  const ownFile = (row: string): string =>
    `(${SERVICE_CALLER} or coalesce(${row}.${f.owner} = auth.uid(), false) or ${ctx.scope.can(`${row}.${f.tenant}`, manage)})`;

  const reserveInsert: readonly Pair[] = [
    ["tenant", "reserve_ai_file.tenant"],
    ["owner", "auth.uid()"],
    ["chat", "reserve_ai_file.chat_id"],
    ["project", "reserve_ai_file.project_id"],
    ["bucket", bucketLiteral],
    ["filename", "reserve_ai_file.filename"],
    ["mediaType", "lower(reserve_ai_file.media_type)"],
    ["size", "reserve_ai_file.byte_size"],
  ];

  const confirmSets: readonly Pair[] = [
    ["status", ctx.cast("files", "status", "'ready'")],
    ["uploadedAt", "now()"],
    ["size", `coalesce(v_size, x.${f.size})`],
    ["sha256", `coalesce(lower(confirm_ai_file.sha256), x.${f.sha256})`],
  ];

  const storeInsert: readonly Pair[] = [
    ["tenant", "store_ai_file.tenant"],
    ["owner", "store_ai_file.owner"],
    ["chat", "store_ai_file.chat_id"],
    ["bucket", bucketLiteral],
    ["filename", "store_ai_file.filename"],
    ["mediaType", "lower(store_ai_file.media_type)"],
    ["size", "store_ai_file.byte_size"],
    ["status", ctx.cast("files", "status", "'ready'")],
    [
      "source",
      ctx.has("files", "source")
        ? ctx.cast(
            "files",
            "source",
            "coalesce(store_ai_file.source, 'generated')",
          )
        : "",
    ],
    ["sha256", "lower(store_ai_file.sha256)"],
    [
      "aiGenerated",
      "coalesce(store_ai_file.source, 'generated') = 'generated'",
    ],
    [
      "digitalSourceType",
      `case when coalesce(store_ai_file.source, 'generated') = 'generated' then ${sqlString(TRAINED_ALGORITHMIC_MEDIA)} end`,
    ],
    ["uploadedAt", "now()"],
  ];

  const provenanceSets: readonly Pair[] = [
    ["aiGenerated", "coalesce(set_ai_file_provenance.ai_generated, false)"],
    ["digitalSourceType", "set_ai_file_provenance.digital_source_type"],
    [
      "c2paStatus",
      `coalesce(set_ai_file_provenance.c2pa_status, x.${f.c2paStatus})`,
    ],
  ];

  const providerInsert: readonly Pair[] = [
    ["file", "set_ai_provider_file.file_id"],
    ["provider", "set_ai_provider_file.provider"],
    ["reference", "set_ai_provider_file.reference"],
    ["expiresAt", "set_ai_provider_file.expires_at"],
  ];

  const providerSets: readonly Pair[] = [
    ["reference", `excluded.${pf.reference}`],
    ["expiresAt", `excluded.${pf.expiresAt}`],
    ["createdAt", "now()"],
  ];

  const providerKey = ctx.owns("providerFiles")
    ? ""
    : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("providerFiles").name}_file_key`)} on ${providerFiles} (${pf.file}, ${pf.provider});`;

  const expiring = ctx.has("providerFiles", "expiresAt")
    ? `  select coalesce(jsonb_agg(jsonb_build_object('file_id', p.${pf.file}, 'provider', p.${pf.provider}, 'reference', p.${pf.reference}, 'expires_at', p.${pf.expiresAt})), '[]'::jsonb)
  from (
    select * from ${providerFiles}
    where ${pf.expiresAt} is not null and ${pf.expiresAt} <= now() + coalesce(horizon, interval '1 day')
    order by ${pf.expiresAt}
    limit greatest(coalesce(batch, 100), 1)
  ) p`
    : "  select '[]'::jsonb";

  return `${schemaPreamble(ctx)}
-- Files for AI chats: uploads, generated images and audio, and what a
-- provider's file API returned for them. Objects live in the private
-- ${bucket} bucket at {organization_id}/{owner_id}/{id}/{filename}; the record is
-- reserved first, so the storage policies only accept the upload it expects.
${create("files", [
  ["id", `${f.id} uuid primary key default gen_random_uuid()`],
  ["tenant", `${f.tenant} ${id} not null`],
  [
    "owner",
    `${f.owner} uuid not null references auth.users (id) on delete cascade`,
  ],
  ["chat", `${f.chat} uuid`],
  ["project", `${f.project} uuid`],
  ["bucket", `${f.bucket} text not null`],
  [
    "filename",
    `${f.filename} text not null check (length(${f.filename}) >= 1 and length(${f.filename}) <= 255 and ${f.filename} !~ '[/\\\\]' and ${f.filename} not in ('.', '..'))`,
  ],
  [
    "path",
    `${f.path} text generated always as (${f.tenant}::text || '/' || ${f.owner}::text || '/' || ${f.id}::text || '/' || ${f.filename}) stored`,
  ],
  [
    "mediaType",
    `${f.mediaType} text not null check (${f.mediaType} ~ '^[a-z0-9.+-]+/[a-z0-9.+-]+$')`,
  ],
  [
    "size",
    `${f.size} bigint not null check (${f.size} between 0 and ${String(maxSize)})`,
  ],
  ["sha256", `${f.sha256} text check (${f.sha256} ~ '^[0-9a-f]{64}$')`],
  [
    "status",
    `${f.status} text not null default 'pending' check (${f.status} in ('pending', 'ready', 'failed'))`,
  ],
  [
    "source",
    `${f.source} text not null default 'upload' check (${f.source} in ('upload', 'generated', 'provider'))`,
  ],
  ["aiGenerated", `${f.aiGenerated} boolean not null default false`],
  [
    "digitalSourceType",
    `${f.digitalSourceType} text check (${f.digitalSourceType} ~ '${IPTC_SOURCE_TYPE}')`,
  ],
  [
    "c2paStatus",
    `${f.c2paStatus} text check (${f.c2paStatus} in ('absent', 'invalid', 'valid', 'trusted'))`,
  ],
  ["createdAt", `${f.createdAt} timestamptz not null default now()`],
  ["uploadedAt", `${f.uploadedAt} timestamptz`],
  ["expiresAt", `${f.expiresAt} timestamptz`],
])}
create unique index if not exists ai_files_object_idx on ${files} (${f.bucket}, ${f.path});
create index if not exists ai_files_owner_idx on ${files} (${f.owner});
create index if not exists ai_files_tenant_idx on ${files} (${f.tenant});
create index if not exists ai_files_chat_idx on ${files} (${f.chat}) where ${f.chat} is not null;
create index if not exists ai_files_pending_idx on ${files} (${f.createdAt}) where ${f.status} = 'pending';
${lockModuleTable(ctx, "files", { read: true })}
drop policy if exists ${tablePolicy("files", "ai_files_read")} on ${files};
${renderPolicy(makePolicy({ table: files, name: tablePolicy("files", "ai_files_read"), command: "select", roles: ["authenticated"], using: readable("", f.owner, f.tenant, f.chat) }), { target: files })}

-- What a provider's file API returned for a file (an OpenAI file id, a
-- Gemini file URI), so the next call reuses it until it expires.
${create("providerFiles", [
  [
    "file",
    `${pf.file} uuid not null references ${files} (${f.id}) on delete cascade`,
  ],
  [
    "provider",
    `${pf.provider} text not null check (length(${pf.provider}) between 1 and 100)`,
  ],
  [
    "reference",
    `${pf.reference} text not null check (length(${pf.reference}) between 1 and 2000)`,
  ],
  ["expiresAt", `${pf.expiresAt} timestamptz`],
  ["createdAt", `${pf.createdAt} timestamptz not null default now()`],
  [null, `primary key (${pf.file}, ${pf.provider})`],
])}${providerKey}${index("providerFiles", "expiresAt", `create index if not exists ai_provider_files_expires_idx on ${providerFiles} (${pf.expiresAt}) where ${pf.expiresAt} is not null;`)}
${lockModuleTable(ctx, "providerFiles")}

-- Documents an assistant writes and the user edits beside the chat (text,
-- code, sheets, images). Their versions live in the versions block, which
-- keeps the newest ones by its keep option.
${create("documents", [
  ["id", `${d.id} uuid primary key default gen_random_uuid()`],
  ["tenant", `${d.tenant} ${id} not null`],
  [
    "owner",
    `${d.owner} uuid not null references auth.users (id) on delete cascade`,
  ],
  ["chat", `${d.chat} uuid`],
  [
    "kind",
    `${d.kind} text not null check (${d.kind} in ('text', 'code', 'sheet', 'image', 'spec'))`,
  ],
  [
    "title",
    `${d.title} text not null check (length(${d.title}) between 1 and 500)`,
  ],
  [
    "version",
    `${d.version} integer not null default 1 check (${d.version} >= 1)`,
  ],
  ["createdAt", `${d.createdAt} timestamptz not null default now()`],
  ["updatedAt", `${d.updatedAt} timestamptz not null default now()`],
])}
create index if not exists ${ctx.naming.rename("ai_documents_owner_idx")} on ${documents} (${d.owner});
create index if not exists ${ctx.naming.rename("ai_documents_tenant_idx")} on ${documents} (${d.tenant});
create index if not exists ${ctx.naming.rename("ai_documents_chat_idx")} on ${documents} (${d.chat}) where ${d.chat} is not null;
${lockModuleTable(ctx, "documents", { read: true })}
drop policy if exists ${tablePolicy("documents", ctx.naming.rename("ai_documents_read"))} on ${documents};
${renderPolicy(makePolicy({ table: documents, name: tablePolicy("documents", ctx.naming.rename("ai_documents_read")), command: "select", roles: ["authenticated"], using: readable("", d.owner, d.tenant, d.chat) }), { target: documents })}

-- A document's versions live in the versions block (subject type
-- ${aiDocumentSubject(ctx)}); they go with the document.
create or replace function ${fn("ai_document_purge_versions")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from ${versions} x where ${ofDocument("x", `old.${d.id}`)};
  return old;
end;
$$;
revoke execute on function ${fn("ai_document_purge_versions")}() from public, anon, authenticated;
drop trigger if exists ${ctx.trigger("ai_document_purge_versions")} on ${documents};
create trigger ${ctx.trigger("ai_document_purge_versions")}
  after delete on ${documents}
  for each row execute function ${fn("ai_document_purge_versions")}();

${create("suggestions", [
  ["id", `${sg.id} uuid primary key default gen_random_uuid()`],
  [
    "document",
    `${sg.document} uuid not null references ${documents} (${d.id}) on delete cascade`,
  ],
  ["version", `${sg.version} integer not null`],
  ["original", `${sg.original} text not null`],
  ["suggested", `${sg.suggested} text not null`],
  ["description", `${sg.description} text`],
  [
    "createdBy",
    `${sg.createdBy} uuid references auth.users (id) on delete set null`,
  ],
  ["createdAt", `${sg.createdAt} timestamptz not null default now()`],
  ["resolvedAt", `${sg.resolvedAt} timestamptz`],
  ["accepted", `${sg.accepted} boolean`],
])}
create index if not exists ai_suggestions_document_idx on ${suggestions} (${sg.document});${index("suggestions", "createdBy", `create index if not exists ai_suggestions_created_by_idx on ${suggestions} (${sg.createdBy}) where ${sg.createdBy} is not null;`)}
${lockModuleTable(ctx, "suggestions", { read: true })}
drop policy if exists ${tablePolicy("suggestions", "ai_suggestions_read")} on ${suggestions};
${renderPolicy(makePolicy({ table: suggestions, name: tablePolicy("suggestions", "ai_suggestions_read"), command: "select", roles: ["authenticated"], using: `exists (select 1 from ${documents} doc where doc.${d.id} = ${sg.document})` }), { target: suggestions })}

-- Whether the caller may run action (insert, select or delete) on the
-- object at path in bucket: an upload needs the caller's pending record, a
-- read the owner, an ai_chat admin or a reader of the file's chat, a delete
-- the owner or an admin. It reads the table as its owner, so the storage
-- policies don't depend on the table's own policies.
create or replace function ${fn("ai_file_object_allowed")}(bucket text, path text, action text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from ${files} a
    where a.${f.bucket} = ai_file_object_allowed.bucket and a.${f.path} = ai_file_object_allowed.path
      and case ai_file_object_allowed.action
        when 'insert' then a.${f.status} = 'pending' and a.${f.owner} = auth.uid()
        when 'select' then a.${f.owner} = auth.uid() or ${ctx.scope.can(`a.${f.tenant}`, manage)} or ${chatReadable(`a.${f.chat}`)}
        when 'delete' then a.${f.owner} = auth.uid() or ${ctx.scope.can(`a.${f.tenant}`, manage)}
        else false
      end
  )
$$;
${userGrant(`${fn("ai_file_object_allowed")}(text, text, text)`)}

drop policy if exists ${policy("insert")} on storage.objects;
drop policy if exists ${policy("select")} on storage.objects;
drop policy if exists ${policy("delete")} on storage.objects;
${renderPolicy(makePolicy({ table: "storage.objects", name: policy("insert"), command: "insert", roles: ["authenticated"], check: `bucket_id = ${bucketLiteral} and ${fn("ai_file_object_allowed")}(bucket_id, name, 'insert')` }), { target: "storage.objects" })}
${renderPolicy(makePolicy({ table: "storage.objects", name: policy("select"), command: "select", roles: ["authenticated"], using: `bucket_id = ${bucketLiteral} and ${fn("ai_file_object_allowed")}(bucket_id, name, 'select')` }), { target: "storage.objects" })}
${renderPolicy(makePolicy({ table: "storage.objects", name: policy("delete"), command: "delete", roles: ["authenticated"], using: `bucket_id = ${bucketLiteral} and ${fn("ai_file_object_allowed")}(bucket_id, name, 'delete')` }), { target: "storage.objects" })}

-- Reserves a file for the caller, who then uploads to its path (a signed
-- upload URL, or TUS for large files). The size and type are checked here
-- and again by the bucket.
${extraFieldsArg(extras).drop(fn("reserve_ai_file"), `${id}, text, text, bigint, uuid, uuid`)}
create or replace function ${fn("reserve_ai_file")}(
  tenant ${id},
  filename text,
  media_type text,
  byte_size bigint,
  chat_id uuid default null,
  project_id uuid default null${extraFieldsArg(extras).param}
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${files}%rowtype;
begin
  if auth.uid() is null or not ${ctx.scope.can("reserve_ai_file.tenant", upload)} then
    ${raise("you may not upload files here", "42501", "AI_FILE_FORBIDDEN")}
  end if;
  if byte_size < 0 or byte_size > ${String(maxSize)} then
    ${raise("files are limited to % bytes", "22023", "AI_FILE_TOO_LARGE", String(maxSize))}
  end if;${mimeCheck}
  insert into ${files} (${columnList("files", reserveInsert)})
  values (${valueList("files", reserveInsert)})
  returning * into v_row;${setExtras("reserve_ai_file")}
  return ${fileJson("v_row")};
end;
$$;
${userGrant(`${fn("reserve_ai_file")}(${id}, text, text, bigint, uuid, uuid${extraFieldsArg(extras).type})`)}

-- Marks an upload done once its object exists, taking the stored size.
create or replace function ${fn("confirm_ai_file")}(file_id uuid, sha256 text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${files}%rowtype;
  v_size bigint;
begin
  select * into v_row from ${files} x where x.${f.id} = confirm_ai_file.file_id for update;
  if not found or not (${SERVICE_CALLER} or coalesce(v_row.${f.owner} = auth.uid(), false)) then
    ${raise("file % not found", "P0002", "AI_FILE_NOT_FOUND", "file_id")}
  end if;
  if v_row.${f.status} <> 'pending' then
    return ${fileJson("v_row")};
  end if;
  ${loadRecordUnguarded(
    `select (o.metadata ->> 'size')::bigint into v_size
  from storage.objects o where o.bucket_id = v_row.${f.bucket} and o.name = v_row.${f.path};`,
    raise(
      "file % has no uploaded object yet",
      "P0001",
      "AI_FILE_NOT_UPLOADED",
      "file_id",
    ),
    "parent record",
  )}
  update ${files} x set
    ${sets("files", confirmSets, ",\n    ")}
  where x.${f.id} = v_row.${f.id}
  returning * into v_row;
  return ${fileJson("v_row")};
end;
$$;
${userGrant(`${fn("confirm_ai_file")}(uuid, text)`)}

-- A file the caller may read, by id or by object path; null otherwise.
create or replace function ${fn("get_ai_file")}(file_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${fileJson("x")} from ${files} x where x.${f.id} = get_ai_file.file_id
$$;
${userGrant(`${fn("get_ai_file")}(uuid)`)}

create or replace function ${fn("get_ai_file_by_path")}(bucket text, path text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${fileJson("x")} from ${files} x
  where x.${f.bucket} = get_ai_file_by_path.bucket and x.${f.path} = get_ai_file_by_path.path
$$;
${userGrant(`${fn("get_ai_file_by_path")}(text, text)`)}

-- The files of a chat the caller can read, oldest first.
create or replace function ${fn("list_ai_files")}(chat_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${fileJson("x")} order by x.${f.createdAt}), '[]'::jsonb)
  from ${files} x where x.${f.chat} = list_ai_files.chat_id
$$;
${userGrant(`${fn("list_ai_files")}(uuid)`)}

${aiFilePageSql(ctx, { id, f, files, fileJson })}

-- Deletes the record; returns { bucket, path } for the Storage API to
-- remove the object, or null when the caller may not delete it.
create or replace function ${fn("delete_ai_file")}(file_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${files}%rowtype;
begin
  select * into v_row from ${files} x where x.${f.id} = delete_ai_file.file_id;
  if not found or not ${ownFile("v_row")} then
    return null;
  end if;
  delete from ${files} x where x.${f.id} = v_row.${f.id};
  return jsonb_build_object('bucket', v_row.${f.bucket}, 'path', v_row.${f.path});
end;
$$;
${userGrant(`${fn("delete_ai_file")}(uuid)`)}

-- A ready file the server writes itself (a generated image, speech, a file
-- a provider returned), owned by owner; the caller uploads to its path.
${extraFieldsArg(extras).drop(fn("store_ai_file"), `${id}, uuid, text, text, bigint, uuid, text, text`)}
create or replace function ${fn("store_ai_file")}(
  tenant ${id},
  owner uuid,
  filename text,
  media_type text,
  byte_size bigint,
  chat_id uuid default null,
  source text default 'generated',
  sha256 text default null${extraFieldsArg(extras).param}
)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_row ${files}%rowtype;
begin
  insert into ${files} (${columnList("files", storeInsert)})
  values (${valueList("files", storeInsert)})
  returning * into v_row;${setExtras("store_ai_file")}
  return ${fileJson("v_row")};
end;
$$;
${serviceGrant(`${fn("store_ai_file")}(${id}, uuid, text, text, bigint, uuid, text, text${extraFieldsArg(extras).type})`)}

-- Records where a file came from (service role): whether a model made it, its
-- IPTC digital source type, and what reading its C2PA manifest found (absent,
-- valid or invalid; null keeps the last reading). Returns the file, or null.
create or replace function ${fn("set_ai_file_provenance")}(file_id uuid, ai_generated boolean, digital_source_type text default null, c2pa_status text default null)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_row ${files}%rowtype;
begin
  ${requireTouched(
    `update ${files} x set
    ${sets("files", provenanceSets, ",\n    ") || `${f.id} = x.${f.id}`}
  where x.${f.id} = set_ai_file_provenance.file_id
  returning * into v_row;`,
    `return null;`,
  )}
  return ${fileJson("v_row")};
end;
$$;
${serviceGrant(`${fn("set_ai_file_provenance")}(uuid, boolean, text, text)`)}

create or replace function ${fn("set_ai_provider_file")}(file_id uuid, provider text, reference text, expires_at timestamptz default null)
returns boolean
language sql
set search_path = ''
as $$
  insert into ${providerFiles} (${columnList("providerFiles", providerInsert)})
  values (${valueList("providerFiles", providerInsert)})
  on conflict (${pf.file}, ${pf.provider}) do update
    set ${sets("providerFiles", providerSets, ", ")}
  returning true
$$;
${serviceGrant(`${fn("set_ai_provider_file")}(uuid, text, text, timestamptz)`)}

-- The provider's reference while it is still valid, or null.
create or replace function ${fn("get_ai_provider_file")}(file_id uuid, provider text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('file_id', p.${pf.file}, 'provider', p.${pf.provider}, 'reference', p.${pf.reference}, 'expires_at', ${or("providerFiles", "p", "expiresAt", "null")})
  from ${providerFiles} p
  where p.${pf.file} = get_ai_provider_file.file_id and p.${pf.provider} = get_ai_provider_file.provider${
    ctx.has("providerFiles", "expiresAt")
      ? `
    and (p.${pf.expiresAt} is null or p.${pf.expiresAt} > now())`
      : ""
  }
$$;
${serviceGrant(`${fn("get_ai_provider_file")}(uuid, text)`)}

-- Provider references that expire within horizon, for a refresh job.
create or replace function ${fn("expiring_ai_provider_files")}(horizon interval default '1 day', batch integer default 100)
returns jsonb
language sql
stable
set search_path = ''
as $$
${expiring}
$$;
${serviceGrant(`${fn("expiring_ai_provider_files")}(interval, integer)`)}

-- Deletes pending uploads older than older_than, expired files and, with
-- ai-chat installed, the files of deleted chats. Returns the { bucket, path }
-- objects for the Storage API to remove.
create or replace function ${fn("purge_ai_files")}(older_than interval default ${sqlString(pendingTtl)}, batch integer default 500)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_removed jsonb;
begin
  with doomed as (
    select x.${f.id} from ${files} x
    where (x.${f.status} = 'pending' and x.${f.createdAt} <= now() - coalesce(older_than, interval ${sqlString(pendingTtl)}))${ctx.has("files", "expiresAt") ? `\n      or x.${f.expiresAt} <= now()` : ""}${
      ctx.installed("ai-chat")
        ? `
      or (x.${f.chat} is not null and not exists (select 1 from ${ctx.of("ai-chat").table("chats")} ch where ch.${ctx.of("ai-chat").col("chats", "id")} = x.${f.chat}))`
        : ""
    }
    limit greatest(coalesce(batch, 500), 1)
  ),
  gone as (
    delete from ${files} x using doomed where x.${f.id} = doomed.${f.id}
    returning x.${f.bucket} as bucket, x.${f.path} as path
  )
  select coalesce(jsonb_agg(jsonb_build_object('bucket', gone.bucket, 'path', gone.path)), '[]'::jsonb) into v_removed from gone;
  return v_removed;
end;
$$;
${serviceGrant(`${fn("purge_ai_files")}(interval, integer)`)}

${aiFileDocumentSql(ctx, {
  id,
  d,
  sg,
  documents,
  suggestions,
  subject,
  upload,
  manage,
  or,
  ofDocument,
  readable,
  columnList,
  valueList,
  sets,
})}`;
}

// An existing bucket keeps its settings.
function data(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const { bucket, maxSize, mimeTypes } = bucketOptions(ctx);

  const mimeArray =
    mimeTypes.length === 0
      ? "null"
      : `array[${mimeTypes.map(sqlString).join(", ")}]::text[]`;

  return `insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (${sqlString(bucket)}, ${sqlString(bucket)}, false, ${String(maxSize)}, ${mimeArray})
on conflict (id) do nothing;`;
}

export const AI_FILES: BlockSqlDefinition = {
  internal: ["ai_file_object_allowed"],
  name: "ai-files",
  scopes: ["tenant"],
  title: "AI files",
  description:
    "Files and documents for AI chats: a private bucket whose policies only accept an upload a reserved record expects, provider file references with expiry, versioned documents with suggested edits, and a purge that hands back the objects to remove.",
  requires: ["memberships", "permissions", "versions"],
  integrates: ["ai-chat"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 4,
  names: NAMES,
  contract,
  upgrades: [provenanceUpgrade],
  build,
  data,
};
