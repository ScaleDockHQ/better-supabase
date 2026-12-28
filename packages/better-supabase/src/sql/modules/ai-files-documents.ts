import type { BlockSqlContext } from "../context.ts";
import type { DOCUMENTS, SUGGESTIONS } from "./ai-files-names.ts";
import type { Columns } from "./module-columns.ts";

import { loadRecordUnguarded } from "../record-guard.ts";
import { raise, SERVICE_CALLER, userGrant } from "../shared.ts";

type Pair = readonly [string, string];

/** What the ai-files module's `build` hands the document functions. */
export interface AiFileDocumentDeps {
  readonly id: string;
  /** The quoted document columns, empty for one the app's table lacks. */
  readonly d: Columns<typeof DOCUMENTS>;
  /** The quoted suggestion columns, empty for one the app's table lacks. */
  readonly sg: Columns<typeof SUGGESTIONS>;
  readonly documents: string;
  readonly suggestions: string;
  /** The documents' subject type in the versions block, as a SQL literal. */
  readonly subject: string;
  /** The permission keys, as SQL literals. */
  readonly upload: string;
  readonly manage: string;
  /** A column of `row`, or `missing` when the app's table lacks it. */
  readonly or: (
    table: string,
    row: string,
    logical: string,
    missing: string,
  ) => string;
  readonly ofDocument: (row: string, document: string) => string;
  readonly readable: (
    prefix: string,
    owner: string,
    tenant: string,
    chat: string,
  ) => string;
  readonly columnList: (table: string, pairs: readonly Pair[]) => string;
  readonly valueList: (table: string, pairs: readonly Pair[]) => string;
  readonly sets: (
    table: string,
    pairs: readonly Pair[],
    separator: string,
  ) => string;
}

/**
 * The document functions of the ai-files module: create, update, roll back,
 * read and delete a document, and suggest and resolve edits on it.
 */
export function aiFileDocumentSql(
  ctx: BlockSqlContext,
  deps: AiFileDocumentDeps,
): string {
  const {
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
  } = deps;

  const fn = (name: string): string => ctx.fn(name);
  const versionsBlock = ctx.of("versions");
  const versions = versionsBlock.table("versions");
  const v = (column: string): string => versionsBlock.col("versions", column);

  const documentJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${d.id}, 'organization_id', ${row}.${d.tenant}, 'owner_id', ${row}.${d.owner}, 'chat_id', ${row}.${d.chat}, 'kind', ${row}.${d.kind}, 'title', ${row}.${d.title}, 'current_version', ${row}.${d.version}, 'created_at', ${or("documents", row, "createdAt", "null")}, 'updated_at', ${or("documents", row, "updatedAt", "null")})`;

  const versionJson = (row: string): string =>
    `jsonb_build_object('document_id', ${row}.${v("subjectId")}::uuid, 'version', ${row}.${v("number")}, 'content', ${row}.${v("content")} ->> 'text', 'storage_path', ${row}.${v("storagePath")}, 'created_by_message_id', ${row}.${v("content")} ->> 'messageId', 'created_by', ${row}.${v("createdBy")}, 'created_at', ${row}.${v("createdAt")})`;

  // The next version of a document, through the versions block: numbered
  // after the newest, skipped when nothing changed.
  const writeVersion = (
    document: string,
    content: string,
    storagePath: string,
    message: string,
    actor: string,
    source: string,
  ): string =>
    `${versionsBlock.fn("version_insert")}(${document}.${d.tenant}, ${subject}, ${document}.${d.id}::text, jsonb_build_object('text', ${content}, 'messageId', ${message}), ${storagePath}, null, ${source}, false, ${actor})`;

  const suggestionJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${sg.id}, 'document_id', ${row}.${sg.document}, 'version', ${row}.${sg.version}, 'original_text', ${row}.${sg.original}, 'suggested_text', ${row}.${sg.suggested}, 'description', ${or("suggestions", row, "description", "null")}, 'created_by', ${or("suggestions", row, "createdBy", "null")}, 'created_at', ${or("suggestions", row, "createdAt", "null")}, 'resolved_at', ${row}.${sg.resolvedAt}, 'accepted', ${row}.${sg.accepted})`;

  const ownDocument = (row: string): string =>
    `(${SERVICE_CALLER} or coalesce(${row}.${d.owner} = auth.uid(), false) or ${ctx.scope.can(`${row}.${d.tenant}`, manage)})`;

  const suggestionInsert: readonly Pair[] = [
    ["document", `v_doc.${d.id}`],
    ["version", `v_doc.${d.version}`],
    ["original", "suggest_ai_document_edit.original_text"],
    ["suggested", "suggest_ai_document_edit.suggested_text"],
    ["description", "suggest_ai_document_edit.description"],
    ["createdBy", "auth.uid()"],
  ];

  const docNotFound = raise(
    "document % not found",
    "P0002",
    "AI_DOCUMENT_NOT_FOUND",
    "document_id",
  );

  return `-- A document with its first version. The caller needs upload rights in the
-- organization; the service role writes for an owner.
create or replace function ${fn("create_ai_document")}(
  tenant ${id},
  kind text,
  title text,
  content text default null,
  chat_id uuid default null,
  message_id text default null,
  owner uuid default null,
  storage_path text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid := case when ${SERVICE_CALLER} then create_ai_document.owner else auth.uid() end;
  v_row ${documents}%rowtype;
  v_version jsonb;
begin
  if v_owner is null or not (${SERVICE_CALLER} or ${ctx.scope.can("create_ai_document.tenant", upload)}) then
    ${raise("you may not create documents here", "42501", "AI_DOCUMENT_FORBIDDEN")}
  end if;
  insert into ${documents} (${d.tenant}, ${d.owner}, ${d.chat}, ${d.kind}, ${d.title})
  values (create_ai_document.tenant, v_owner, create_ai_document.chat_id, ${ctx.cast("documents", "kind", "create_ai_document.kind")}, create_ai_document.title)
  returning * into v_row;
  v_version := ${writeVersion("v_row", "create_ai_document.content", "create_ai_document.storage_path", "create_ai_document.message_id", "v_owner", "'manual'")};
  update ${documents} x set ${d.version} = (v_version ->> 'number')::integer
  where x.${d.id} = v_row.${d.id}
  returning * into v_row;
  return ${documentJson("v_row")};
end;
$$;
${userGrant(`${fn("create_ai_document")}(${id}, text, text, text, uuid, text, uuid, text)`)}

-- A new version of the document. expected_version guards against two
-- writers: when it is set and not the current version, nothing changes.
create or replace function ${fn("update_ai_document")}(
  document_id uuid,
  content text default null,
  title text default null,
  message_id text default null,
  expected_version integer default null,
  storage_path text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${documents}%rowtype;
  v_version jsonb;
begin
  select * into v_row from ${documents} x where x.${d.id} = update_ai_document.document_id for update;
  if not found or not ${ownDocument("v_row")} then
    ${docNotFound}
  end if;
  if expected_version is not null and expected_version <> v_row.${d.version} then
    ${raise("document % is at version %", "40001", "AI_DOCUMENT_CONFLICT", "document_id", `v_row.${d.version}`)}
  end if;
  v_version := ${writeVersion("v_row", "update_ai_document.content", "update_ai_document.storage_path", "update_ai_document.message_id", "auth.uid()", "'manual'")};
  update ${documents} x set
    ${sets(
      "documents",
      [
        ["version", "(v_version ->> 'number')::integer"],
        ["title", `coalesce(update_ai_document.title, x.${d.title})`],
        ["updatedAt", "now()"],
      ],
      ",\n    ",
    )}
  where x.${d.id} = v_row.${d.id}
  returning * into v_row;
  return ${documentJson("v_row")};
end;
$$;
${userGrant(`${fn("update_ai_document")}(uuid, text, text, text, integer, text)`)}

-- Writes version as the newest version again.
create or replace function ${fn("rollback_ai_document")}(document_id uuid, version integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${documents}%rowtype;
  v_content jsonb;
  v_storage_path text;
  v_version jsonb;
begin
  select * into v_row from ${documents} x where x.${d.id} = rollback_ai_document.document_id for update;
  if not found or not ${ownDocument("v_row")} then
    ${docNotFound}
  end if;
  ${loadRecordUnguarded(
    `select x.${v("content")}, x.${v("storagePath")} into v_content, v_storage_path
  from ${versions} x where ${ofDocument("x", `v_row.${d.id}`)} and x.${v("number")} = rollback_ai_document.version;`,
    raise(
      "document % has no version %",
      "P0002",
      "AI_DOCUMENT_VERSION_NOT_FOUND",
      "document_id",
      "rollback_ai_document.version",
    ),
    "parent record",
  )}
  v_version := ${writeVersion("v_row", "v_content ->> 'text'", "v_storage_path", "null::text", "auth.uid()", "'restore'")};
  update ${documents} x set ${sets(
    "documents",
    [
      ["version", "(v_version ->> 'number')::integer"],
      ["updatedAt", "now()"],
    ],
    ", ",
  )}
  where x.${d.id} = v_row.${d.id}
  returning * into v_row;
  return ${documentJson("v_row")};
end;
$$;
${userGrant(`${fn("rollback_ai_document")}(uuid, integer)`)}

-- The document with its current version's content, for a reader of it.
create or replace function ${fn("get_ai_document")}(document_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${documents}%rowtype;
  v_content jsonb;
  v_storage_path text;
begin
  select * into v_row from ${documents} x where x.${d.id} = get_ai_document.document_id;
  if not found or not (${SERVICE_CALLER} or ${readable("v_row.", d.owner, d.tenant, d.chat)}) then
    return null;
  end if;
  select x.${v("content")}, x.${v("storagePath")} into v_content, v_storage_path
  from ${versions} x where ${ofDocument("x", `v_row.${d.id}`)} and x.${v("number")} = v_row.${d.version};
  return ${documentJson("v_row")} || jsonb_build_object('content', v_content ->> 'text', 'storage_path', v_storage_path);
end;
$$;
${userGrant(`${fn("get_ai_document")}(uuid)`)}

-- Every version of a document the caller can read, newest first.
create or replace function ${fn("list_ai_document_versions")}(document_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${documents}%rowtype;
  v_versions jsonb;
begin
  select * into v_row from ${documents} x where x.${d.id} = list_ai_document_versions.document_id;
  if not found or not (${SERVICE_CALLER} or ${readable("v_row.", d.owner, d.tenant, d.chat)}) then
    return '[]'::jsonb;
  end if;
  select coalesce(jsonb_agg(${versionJson("x")} order by x.${v("number")} desc), '[]'::jsonb) into v_versions
  from ${versions} x where ${ofDocument("x", `v_row.${d.id}`)};
  return v_versions;
end;
$$;
${userGrant(`${fn("list_ai_document_versions")}(uuid)`)}

-- A suggested edit on the current version; the assistant or a reader of the
-- document writes it, the owner resolves it.
create or replace function ${fn("suggest_ai_document_edit")}(document_id uuid, original_text text, suggested_text text, description text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_doc ${documents}%rowtype;
  v_row ${suggestions}%rowtype;
begin
  select * into v_doc from ${documents} x where x.${d.id} = suggest_ai_document_edit.document_id;
  if not found or not (${SERVICE_CALLER} or ${readable("v_doc.", d.owner, d.tenant, d.chat)}) then
    ${docNotFound}
  end if;
  insert into ${suggestions} (${columnList("suggestions", suggestionInsert)})
  values (${valueList("suggestions", suggestionInsert)})
  returning * into v_row;
  return ${suggestionJson("v_row")};
end;
$$;
${userGrant(`${fn("suggest_ai_document_edit")}(uuid, text, text, text)`)}

create or replace function ${fn("list_ai_suggestions")}(document_id uuid, open_only boolean default true)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${suggestionJson("x")} order by x.${sg.createdAt || sg.version}), '[]'::jsonb)
  from ${suggestions} x
  where x.${sg.document} = list_ai_suggestions.document_id
    and (not coalesce(open_only, true) or x.${sg.resolvedAt} is null)
$$;
${userGrant(`${fn("list_ai_suggestions")}(uuid, boolean)`)}

-- Accepts or rejects a suggestion; accepting doesn't edit the document, the
-- client writes the new version with update_ai_document.
create or replace function ${fn("resolve_ai_suggestion")}(suggestion_id uuid, accepted boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${suggestions}%rowtype;
  v_doc ${documents}%rowtype;
begin
  select * into v_row from ${suggestions} x where x.${sg.id} = resolve_ai_suggestion.suggestion_id for update;
  if found then
    select * into v_doc from ${documents} x where x.${d.id} = v_row.${sg.document};
  end if;
  if v_doc.${d.id} is null or not ${ownDocument("v_doc")} then
    ${raise("suggestion % not found", "P0002", "AI_SUGGESTION_NOT_FOUND", "suggestion_id")}
  end if;
  update ${suggestions} x set ${sg.resolvedAt} = now(), ${sg.accepted} = resolve_ai_suggestion.accepted
  where x.${sg.id} = v_row.${sg.id}
  returning * into v_row;
  return ${suggestionJson("v_row")};
end;
$$;
${userGrant(`${fn("resolve_ai_suggestion")}(uuid, boolean)`)}

-- Deletes a document and, through its trigger, its versions; true when the
-- caller could.
create or replace function ${fn("delete_ai_document")}(document_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${documents}%rowtype;
begin
  select * into v_row from ${documents} x where x.${d.id} = delete_ai_document.document_id;
  if not found or not ${ownDocument("v_row")} then
    return false;
  end if;
  delete from ${documents} x where x.${d.id} = v_row.${d.id};
  return true;
end;
$$;
${userGrant(`${fn("delete_ai_document")}(uuid)`)}`;
}
