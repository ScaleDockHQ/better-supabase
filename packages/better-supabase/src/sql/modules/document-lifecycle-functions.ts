import type { BlockSqlContext } from "../context.ts";
import type { LifecycleType } from "./document-lifecycle-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  SERVICE_CALLER,
  conflict,
  fail,
  triggerGrant,
  userGrant,
} from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";

const jsonText = (items: readonly string[]): string =>
  sqlString(JSON.stringify(items));

/** The settings of a type that the functions read back, as a jsonb literal. */
function settingsJson(type: LifecycleType): string {
  const reset = Object.entries(type.reset)
    .map(
      ([column, value]) =>
        `${sqlString(column)}, ${value === null ? "null" : sqlString(value)}`,
    )
    .join(", ");

  const children = type.children
    .map(
      (child) =>
        `jsonb_build_object('table', ${sqlString(child.table)}, 'key', ${sqlString(child.key)})`,
    )
    .join(", ");

  return `jsonb_build_object('table', ${sqlString(type.table)}, 'id', ${sqlString(type.id)}, 'tenant', ${sqlString(type.tenant)}, 'name', ${type.name === undefined ? "null" : sqlString(type.name)}, 'skip', ${jsonText(type.skip)}::jsonb, 'reset', jsonb_build_object(${reset}), 'children', jsonb_build_array(${children}))`;
}

/** The lifecycle module's functions. */
export function lifecycleFunctions(
  ctx: BlockSqlContext,
  types: readonly LifecycleType[],
): string {
  const states = ctx.table("states");
  const s = (column: string): string => ctx.col("states", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const ops = moduleOperations("document-lifecycle");
  const read = ctx.permission("read", ops.read);
  const submit = ctx.permission("submit", ops.submit);
  const cancel = ctx.permission("cancel", ops.cancel);
  const amend = ctx.permission("amend", ops.amend);

  const links = ctx.installed("document-links")
    ? ctx.of("document-links")
    : undefined;

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("DOCUMENT_LIFECYCLE_FORBIDDEN", message);

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const notFound = fail(
    "DOCUMENT_LIFECYCLE_NOT_FOUND",
    "no such document you can read",
    "P0002",
  );

  const stateJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${s("id")}, 'organizationId', ${row}.${s("tenant")}, 'documentType', ${row}.${s("documentType")}, 'documentId', ${row}.${s("documentId")},
      'docstatus', ${row}.${s("docstatus")}, 'name', ${row}.${s("name")}, 'rootName', ${row}.${s("rootName")}, 'amendment', ${row}.${s("amendment")},
      'amendedFrom', ${row}.${s("amendedFrom")},
      'amendedTo', (select y.${s("id")} from ${states} y where y.${s("amendedFrom")} = ${row}.${s("id")} and y.${s("docstatus")} <> 2),
      'submittedAt', ${row}.${s("submittedAt")}, 'submittedBy', ${row}.${s("submittedBy")},
      'cancelledAt', ${row}.${s("cancelledAt")}, 'cancelledBy', ${row}.${s("cancelledBy")}, 'cancelReason', ${row}.${s("cancelReason")},
      'createdAt', ${row}.${s("createdAt")}, 'updatedAt', ${row}.${s("updatedAt")})`;

  const record = (
    type: "submitted" | "cancelled" | "amended",
    summary: string,
  ): string =>
    ctx.record({
      type: `lifecycle_document.${type}`,
      payload: `jsonb_build_object('organizationId', v_row.${s("tenant")}, 'id', v_row.${s("id")}, 'documentType', v_row.${s("documentType")}, 'documentId', v_row.${s("documentId")}, 'name', v_row.${s("name")}, 'docstatus', v_row.${s("docstatus")}, 'amendedFrom', v_row.${s("amendedFrom")})`,
      subject: `'lifecycle-documents/' || v_row.${s("id")}::text`,
      tenant: `v_row.${s("tenant")}`,
      audit: {
        category: "data",
        targetType: "lifecycle_document",
        recordId: `v_row.${s("id")}::text`,
        targetLabel: `coalesce(v_row.${s("name")}, v_row.${s("documentId")})`,
        summary: `'${summary} ' || v_row.${s("documentType")}`,
      },
    });

  const hostBranches = types
    .map(
      (type) => `  if lifecycle_host.doc_type = ${sqlString(type.type)} then
    select to_jsonb(x) into v_host from ${type.table} x where x.${sqlIdent(type.id)}::text = lifecycle_host.doc_id;
    return v_host;
  end if;`,
    )
    .join("\n");

  const settingsBranches = types
    .map(
      (type) => `  if lifecycle_settings.doc_type = ${sqlString(type.type)} then
    return ${settingsJson(type)};
  end if;`,
    )
    .join("\n");

  const typeError = invalid(
    "DOCUMENT_LIFECYCLE_TYPE_UNKNOWN",
    "this record type is not under the document lifecycle",
  );

  const linkCheck =
    links === undefined
      ? ""
      : `
  perform ${links.fn("assert_document_cancellable")}(v_row.${s("tenant")}, v_row.${s("documentType")}, v_row.${s("documentId")});`;

  const linkRelease =
    links === undefined
      ? ""
      : `
  perform ${links.fn("release_links_for")}(v_row.${s("tenant")}, v_row.${s("documentType")}, v_row.${s("documentId")}, ${sqlString("document cancelled")});`;

  const stateList = {
    name: "list_lifecycle_documents",
    from: states,
    alias: "x",
    where: [
      `x.${s("tenant")} = list_lifecycle_documents.tenant`,
      filterAny("documentType", `x.${s("documentType")}`),
      filterAny("docstatus", `x.${s("docstatus")}::text`),
      filterAny("amendedFrom", `x.${s("amendedFrom")}`, "uuid"),
      `(v_search is null or coalesce(x.${s("name")}, x.${s("documentId")}) ilike v_search)`,
    ],
    keys: [
      { expr: `x.${s("createdAt")}`, dir: "desc", type: "timestamptz" },
      { expr: `x.${s("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      createdAt: [
        { expr: `x.${s("createdAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${s("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: {
      documentType: `x.${s("documentType")}`,
      docstatus: `x.${s("docstatus")}::text`,
    },
    rowJson: stateJson("x"),
    defaultLimit: 100,
    maxLimit: 1000,
    invalid: (message: string) =>
      fail("DOCUMENT_LIFECYCLE_INVALID", message, "22023"),
  } as const;

  const loadHost = (type: string, id: string): string => `
  v_host := ${fn("lifecycle_host")}(${type}, ${id});
  if v_host is null then
    ${notFound}
  end if;
  v_settings := ${fn("lifecycle_settings")}(${type});
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::${idType};
  if not ${can("v_tenant", read)} then
    ${notFound}
  end if;`;

  return `
-- The record types under the lifecycle and how to reach their rows. The
-- bodies are rendered from blocks.document-lifecycle.on, so a call with any
-- other type fails before it reads a table.
create or replace function ${fn("lifecycle_host")}(doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_host jsonb;
begin
${hostBranches}
  ${typeError}
end;
$$;
revoke execute on function ${fn("lifecycle_host")}(text, text) from public, anon, authenticated;

create or replace function ${fn("lifecycle_settings")}(doc_type text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
begin
${settingsBranches}
  ${typeError}
end;
$$;
revoke execute on function ${fn("lifecycle_settings")}(text) from public, anon, authenticated;

-- Row trigger of a table under the lifecycle: after submit the row can't be
-- deleted and only the allowed columns change (or, in freeze mode, every
-- column but the frozen ones). It runs for every role, the owner included.
-- Arguments: type, id column, mode, a json list of columns.
create or replace function ${fn("lifecycle_guard")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status smallint;
  v_old jsonb := to_jsonb(old);
  v_new jsonb;
  v_columns text[] := array(select jsonb_array_elements_text(tg_argv[3]::jsonb));
begin
  select x.${s("docstatus")} into v_status from ${states} x
    where x.${s("documentType")} = tg_argv[0] and x.${s("documentId")} = v_old ->> tg_argv[1];
  if v_status is null or v_status = 0 then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  if tg_op = 'DELETE' then
    ${conflict("DOCUMENT_LIFECYCLE_LOCKED", "a submitted or cancelled document can't be deleted")}
  end if;
  v_new := to_jsonb(new);
  if tg_argv[2] = 'allow' then
    v_old := v_old - v_columns;
    v_new := v_new - v_columns;
  else
    v_old := (select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) from jsonb_each(v_old) e where e.key = any (v_columns));
    v_new := (select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) from jsonb_each(v_new) e where e.key = any (v_columns));
  end if;
  if v_old is distinct from v_new then
    ${conflict("DOCUMENT_LIFECYCLE_LOCKED", "a submitted or cancelled document can't be changed: cancel it and amend it")}
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn("lifecycle_guard")}()`)}

-- Row trigger of a child table (lines): its rows follow the parent, which is
-- locked after submit. Arguments: type, parent key column.
create or replace function ${fn("lifecycle_child_guard")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_parent text[];
begin
  if tg_op <> 'INSERT' then
    v_parent := array_append(v_parent, to_jsonb(old) ->> tg_argv[1]);
  end if;
  if tg_op <> 'DELETE' then
    v_parent := array_append(v_parent, to_jsonb(new) ->> tg_argv[1]);
  end if;
  if exists (
    select 1 from ${states} x
    where x.${s("documentType")} = tg_argv[0] and x.${s("documentId")} = any (v_parent) and x.${s("docstatus")} in (1, 2)
  ) then
    ${conflict("DOCUMENT_LIFECYCLE_LOCKED", "the lines of a submitted or cancelled document can't be changed: cancel it and amend it")}
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn("lifecycle_child_guard")}()`)}

-- Submits a draft: from now on it is read-only. A draft made by amend keeps
-- its name and its link to the original.
create or replace function ${fn("submit_document")}(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant ${idType};
  v_row ${states}%rowtype;
  v_name text;
begin${loadHost("submit_document.doc_type", "submit_document.doc_id")}
  if not ${can("v_tenant", submit)} then
    ${forbidden("not allowed to submit documents")}
  end if;
  select * into v_row from ${states} x
    where x.${s("documentType")} = submit_document.doc_type and x.${s("documentId")} = submit_document.doc_id for update;
  if found and v_row.${s("docstatus")} = 1 then
    ${conflict("DOCUMENT_LIFECYCLE_SUBMITTED", "this document is already submitted")}
  end if;
  if found and v_row.${s("docstatus")} = 2 then
    ${conflict("DOCUMENT_LIFECYCLE_CANCELLED", "a cancelled document can't be submitted: amend it")}
  end if;
  if found then
    update ${states} x set ${s("docstatus")} = 1, ${s("submittedAt")} = now(), ${s("submittedBy")} = auth.uid(), ${s("updatedAt")} = now()
      where x.${s("id")} = v_row.${s("id")}
      returning * into v_row;
  else
    v_name := coalesce(nullif(v_host ->> (v_settings ->> 'name'), ''), submit_document.doc_id);
    insert into ${states} (${s("tenant")}, ${s("documentType")}, ${s("documentId")}, ${s("docstatus")}, ${s("name")}, ${s("rootName")}, ${s("submittedAt")}, ${s("submittedBy")})
      values (v_tenant, submit_document.doc_type, submit_document.doc_id, 1, v_name, v_name, now(), auth.uid())
      returning * into v_row;
  end if;
  ${record("submitted", "submitted")}
  return ${stateJson("v_row")};
end;
$$;
${userGrant(`${fn("submit_document")}(text, text)`)}

-- Cancels a submitted document: submitted to cancelled and nothing else. It
-- fails while a live document was copied from it, and returns what it had
-- consumed on its own sources.
create or replace function ${fn("cancel_document")}(doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant ${idType};
  v_row ${states}%rowtype;
begin${loadHost("cancel_document.doc_type", "cancel_document.doc_id")}
  if not ${can("v_tenant", cancel)} then
    ${forbidden("not allowed to cancel documents")}
  end if;
  select * into v_row from ${states} x
    where x.${s("documentType")} = cancel_document.doc_type and x.${s("documentId")} = cancel_document.doc_id for update;
  if not found or v_row.${s("docstatus")} <> 1 then
    ${conflict("DOCUMENT_LIFECYCLE_NOT_SUBMITTED", "only a submitted document can be cancelled")}
  end if;${linkCheck}
  update ${states} x set ${s("docstatus")} = 2, ${s("cancelledAt")} = now(), ${s("cancelledBy")} = auth.uid(),
      ${s("cancelReason")} = nullif(trim(cancel_document.reason), ''), ${s("updatedAt")} = now()
    where x.${s("id")} = v_row.${s("id")}
    returning * into v_row;${linkRelease}
  ${record("cancelled", "cancelled")}
  return ${stateJson("v_row")};
end;
$$;
${userGrant(`${fn("cancel_document")}(text, text, text)`)}

-- Amends a cancelled document: a new draft that copies it, named after the
-- original with -1, -2 and so on, and linked to the cancelled one.
create or replace function ${fn("amend_document")}(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant ${idType};
  v_source ${states}%rowtype;
  v_row ${states}%rowtype;
  v_copy jsonb;
  v_name text;
  v_new_id text;
  v_columns text;
  v_child jsonb;
  v_child_row jsonb;
  v_key text;
  v_value jsonb;
begin${loadHost("amend_document.doc_type", "amend_document.doc_id")}
  if not ${can("v_tenant", amend)} then
    ${forbidden("not allowed to amend documents")}
  end if;
  select * into v_source from ${states} x
    where x.${s("documentType")} = amend_document.doc_type and x.${s("documentId")} = amend_document.doc_id for update;
  if not found or v_source.${s("docstatus")} <> 2 then
    ${conflict("DOCUMENT_LIFECYCLE_NOT_CANCELLED", "only a cancelled document can be amended")}
  end if;
  if exists (select 1 from ${states} x where x.${s("amendedFrom")} = v_source.${s("id")} and x.${s("docstatus")} <> 2) then
    ${conflict("DOCUMENT_LIFECYCLE_AMENDED", "this document already has a live amendment")}
  end if;
  v_name := coalesce(v_source.${s("rootName")}, v_source.${s("name")}, v_source.${s("documentId")}) || '-' || (v_source.${s("amendment")} + 1)::text;
  v_copy := v_host - (v_settings ->> 'id') - 'created_at' - 'updated_at';
  for v_key in select jsonb_array_elements_text(v_settings -> 'skip') loop
    v_copy := v_copy - v_key;
  end loop;
  for v_key, v_value in select e.key, e.value from jsonb_each(v_settings -> 'reset') e loop
    if v_value = 'null'::jsonb then
      v_copy := v_copy - v_key;
    else
      v_copy := v_copy || jsonb_build_object(v_key, v_value);
    end if;
  end loop;
  if v_settings ->> 'name' is not null then
    v_copy := v_copy || jsonb_build_object(v_settings ->> 'name', v_name);
  end if;
  select string_agg(quote_ident(e), ', ') into v_columns from jsonb_object_keys(v_copy) e;
  execute format('insert into %1$s (%2$s) select %2$s from jsonb_populate_record(null::%1$s, $1) returning %3$I::text', v_settings ->> 'table', v_columns, v_settings ->> 'id')
    into v_new_id using v_copy;
  for v_child in select e from jsonb_array_elements(v_settings -> 'children') e loop
    for v_child_row in execute format('select to_jsonb(x) from %s x where x.%I::text = $1', v_child ->> 'table', v_child ->> 'key') using amend_document.doc_id loop
      v_child_row := (v_child_row - 'id' - 'created_at' - 'updated_at') || jsonb_build_object(v_child ->> 'key', v_new_id);
      select string_agg(quote_ident(e), ', ') into v_columns from jsonb_object_keys(v_child_row) e;
      execute format('insert into %1$s (%2$s) select %2$s from jsonb_populate_record(null::%1$s, $1)', v_child ->> 'table', v_columns) using v_child_row;
    end loop;
  end loop;
  insert into ${states} (${s("tenant")}, ${s("documentType")}, ${s("documentId")}, ${s("docstatus")}, ${s("name")}, ${s("rootName")}, ${s("amendment")}, ${s("amendedFrom")})
    values (v_tenant, amend_document.doc_type, v_new_id, 0, v_name, coalesce(v_source.${s("rootName")}, v_source.${s("name")}), v_source.${s("amendment")} + 1, v_source.${s("id")})
    returning * into v_row;
  ${record("amended", "amended")}
  return ${stateJson("v_row")};
end;
$$;
${userGrant(`${fn("amend_document")}(text, text)`)}

-- The lifecycle state of one document. A record with no row is a draft.
create or replace function ${fn("get_lifecycle_document")}(doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant ${idType};
  v_row ${states}%rowtype;
begin${loadHost("get_lifecycle_document.doc_type", "get_lifecycle_document.doc_id")}
  ${loadRecordUnguarded(
    `select * into v_row from ${states} x
    where x.${s("documentType")} = get_lifecycle_document.doc_type and x.${s("documentId")} = get_lifecycle_document.doc_id;`,
    `return jsonb_build_object('id', null, 'organizationId', v_tenant, 'documentType', get_lifecycle_document.doc_type,
      'documentId', get_lifecycle_document.doc_id, 'docstatus', 0, 'name', null, 'rootName', null, 'amendment', 0,
      'amendedFrom', null, 'amendedTo', null, 'submittedAt', null, 'submittedBy', null, 'cancelledAt', null,
      'cancelledBy', null, 'cancelReason', null, 'createdAt', null, 'updatedAt', null);`,
    "parent record",
  )}
  return ${stateJson("v_row")};
end;
$$;
${userGrant(`${fn("get_lifecycle_document")}(text, text)`)}

-- Documents with a lifecycle row, latest first. filters is { documentType,
-- docstatus, amendedFrom (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function ${fn("list_lifecycle_documents")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_lifecycle_documents.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(stateList)}
begin
  if not ${can("list_lifecycle_documents.tenant", read)} then
    ${forbidden("not allowed to read the document lifecycle")}
  end if;
  ${listBody(stateList)}
end;
$$;
${userGrant(`${fn("list_lifecycle_documents")}(${idType}, jsonb)`)}
`;
}
