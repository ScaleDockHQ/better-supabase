import type { BlockSqlContext } from "../context.ts";

import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  SERVICE_CALLER,
  conflict,
  fail,
  triggerGrant,
  userGrant,
} from "../shared.ts";
import { purgeBypass } from "./ledger.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The print-formats module's functions. */
export function printFormatFunctions(ctx: BlockSqlContext): string {
  const heads = ctx.table("letterheads");
  const formats = ctx.table("formats");
  const printed = ctx.table("printed");
  const h = (column: string): string => ctx.col("letterheads", column);
  const f = (column: string): string => ctx.col("formats", column);
  const p = (column: string): string => ctx.col("printed", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const ops = moduleOperations("print-formats");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const print = ctx.permission("print", ops.print);

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("PRINT_FORMATS_FORBIDDEN", message);

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const lock = (key: string): string =>
    `perform pg_advisory_xact_lock(hashtextextended(${key}, 0));`;

  const headJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${h("id")}, 'organizationId', ${row}.${h("tenant")}, 'legalEntityId', ${row}.${h("legalEntity")}, 'name', ${row}.${h("name")},
      'logoPath', ${row}.${h("logoPath")}, 'senderName', ${row}.${h("senderName")}, 'address', ${row}.${h("address")}, 'registration', ${row}.${h("registration")},
      'taxId', ${row}.${h("taxId")}, 'bank', ${row}.${h("bank")}, 'footer', ${row}.${h("footer")}, 'version', ${row}.${h("version")}, 'active', ${row}.${h("active")},
      'createdAt', ${row}.${h("createdAt")}, 'updatedAt', ${row}.${h("updatedAt")})`;

  const formatJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${f("id")}, 'organizationId', ${row}.${f("tenant")}, 'legalEntityId', ${row}.${f("legalEntity")}, 'documentType', ${row}.${f("documentType")},
      'locale', ${row}.${f("locale")}, 'name', ${row}.${f("name")}, 'letterheadId', ${row}.${f("letterhead")}, 'paper', ${row}.${f("paper")}, 'orientation', ${row}.${f("orientation")},
      'margins', ${row}.${f("margins")}, 'css', ${row}.${f("css")}, 'version', ${row}.${f("version")}, 'active', ${row}.${f("active")},
      'createdAt', ${row}.${f("createdAt")}, 'updatedAt', ${row}.${f("updatedAt")})`;

  const printedJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${p("id")}, 'organizationId', ${row}.${p("tenant")}, 'documentType', ${row}.${p("documentType")}, 'documentId', ${row}.${p("documentId")},
      'legalEntityId', ${row}.${p("legalEntity")}, 'locale', ${row}.${p("locale")}, 'formatId', ${row}.${p("formatId")}, 'formatVersion', ${row}.${p("formatVersion")},
      'format', ${row}.${p("format")}, 'letterhead', ${row}.${p("letterhead")}, 'htmlHash', ${row}.${p("htmlHash")}, 'pdfPath', ${row}.${p("pdfPath")},
      'pdfHash', ${row}.${p("pdfHash")}, 'byteSize', ${row}.${p("byteSize")}::text, 'renderer', ${row}.${p("renderer")},
      'printedBy', ${row}.${p("printedBy")}, 'printedAt', ${row}.${p("printedAt")})`;

  const recordHead = (type: "created" | "updated", row: string): string =>
    ctx.record({
      type: `letterhead.${type}`,
      payload: `jsonb_build_object('organizationId', ${row}.${h("tenant")}, 'id', ${row}.${h("id")}, 'legalEntityId', ${row}.${h("legalEntity")}, 'name', ${row}.${h("name")}, 'version', ${row}.${h("version")})`,
      subject: `'letterheads/' || ${row}.${h("id")}::text`,
      tenant: `${row}.${h("tenant")}`,
      audit: {
        category: "data",
        targetType: "letterhead",
        recordId: `${row}.${h("id")}::text`,
        targetLabel: `${row}.${h("name")}`,
        summary: `'${type} letterhead ' || ${row}.${h("name")}`,
      },
    });

  const recordFormat = (type: "created" | "updated", row: string): string =>
    ctx.record({
      type: `print_format.${type}`,
      payload: `jsonb_build_object('organizationId', ${row}.${f("tenant")}, 'id', ${row}.${f("id")}, 'legalEntityId', ${row}.${f("legalEntity")}, 'documentType', ${row}.${f("documentType")}, 'locale', ${row}.${f("locale")}, 'version', ${row}.${f("version")})`,
      subject: `'print-formats/' || ${row}.${f("id")}::text`,
      tenant: `${row}.${f("tenant")}`,
      audit: {
        category: "data",
        targetType: "print_format",
        recordId: `${row}.${f("id")}::text`,
        targetLabel: `${row}.${f("documentType")}`,
        summary: `'${type} print format for ' || ${row}.${f("documentType")}`,
      },
    });

  const recordPrinted = ctx.record({
    type: "printed_document.created",
    payload: `jsonb_build_object('organizationId', v_row.${p("tenant")}, 'id', v_row.${p("id")}, 'documentType', v_row.${p("documentType")}, 'documentId', v_row.${p("documentId")}, 'formatVersion', v_row.${p("formatVersion")}, 'pdfHash', v_row.${p("pdfHash")})`,
    subject: `'printed-documents/' || v_row.${p("id")}::text`,
    tenant: `v_row.${p("tenant")}`,
    audit: {
      category: "data",
      targetType: "printed_document",
      recordId: `v_row.${p("id")}::text`,
      targetLabel: `v_row.${p("documentType")}`,
      summary: `'printed ' || v_row.${p("documentType")}`,
    },
  });

  return `
-- Saves the letterhead of a legal entity (null for the organization) under a
-- name. Changing any field raises the version; saving the same content again
-- returns the row as it is. fields: { logoPath, senderName, address,
-- registration, taxId, bank, footer, active, expectedVersion }. expectedVersion
-- is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function ${fn("upsert_letterhead")}(tenant ${idType}, name text default 'default', legal_entity_id uuid default null, fields jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(upsert_letterhead.name), ''), 'default');
  v_fields jsonb := coalesce(upsert_letterhead.fields, '{}'::jsonb);
  v_row ${heads}%rowtype;
  v_new ${heads}%rowtype;
begin
  if not ${can("upsert_letterhead.tenant", manage)} then
    ${forbidden("not allowed to manage letterheads")}
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    ${invalid("PRINT_FORMATS_INVALID", "fields must be an object")}
  end if;
  ${lock(`'letterheads:' || upsert_letterhead.tenant::text`)}
  select * into v_row from ${heads} x
    where x.${h("tenant")} = upsert_letterhead.tenant and x.${h("name")} = v_name
      and x.${h("legalEntity")} is not distinct from upsert_letterhead.legal_entity_id;
  if v_fields ? 'expectedVersion' and (not found or v_row.${h("updatedAt")} is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    ${fail(STALE_WRITE, "the letterhead changed since it was read", STALE_WRITE_SQLSTATE)}
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'logoPath' then v_new.${h("logoPath")} := nullif(v_fields ->> 'logoPath', ''); end if;
    if v_fields ? 'senderName' then v_new.${h("senderName")} := nullif(v_fields ->> 'senderName', ''); end if;
    if v_fields ? 'address' then v_new.${h("address")} := nullif(v_fields ->> 'address', ''); end if;
    if v_fields ? 'registration' then v_new.${h("registration")} := nullif(v_fields ->> 'registration', ''); end if;
    if v_fields ? 'taxId' then v_new.${h("taxId")} := nullif(v_fields ->> 'taxId', ''); end if;
    if v_fields ? 'bank' then v_new.${h("bank")} := nullif(v_fields ->> 'bank', ''); end if;
    if v_fields ? 'footer' then v_new.${h("footer")} := nullif(v_fields ->> 'footer', ''); end if;
    if v_fields ? 'active' then v_new.${h("active")} := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return ${headJson("v_row")};
    end if;
    update ${heads} x set
      ${h("logoPath")} = v_new.${h("logoPath")}, ${h("senderName")} = v_new.${h("senderName")}, ${h("address")} = v_new.${h("address")},
      ${h("registration")} = v_new.${h("registration")}, ${h("taxId")} = v_new.${h("taxId")}, ${h("bank")} = v_new.${h("bank")},
      ${h("footer")} = v_new.${h("footer")}, ${h("active")} = v_new.${h("active")},
      ${h("version")} = x.${h("version")} + 1, ${h("updatedAt")} = now()
    where x.${h("id")} = v_row.${h("id")}
    returning * into v_row;
    ${recordHead("updated", "v_row")}
  else
    insert into ${heads} (${h("tenant")}, ${h("legalEntity")}, ${h("name")}, ${h("logoPath")}, ${h("senderName")}, ${h("address")}, ${h("registration")}, ${h("taxId")}, ${h("bank")}, ${h("footer")}, ${h("active")})
    values (upsert_letterhead.tenant, upsert_letterhead.legal_entity_id, v_name, nullif(v_fields ->> 'logoPath', ''), nullif(v_fields ->> 'senderName', ''),
      nullif(v_fields ->> 'address', ''), nullif(v_fields ->> 'registration', ''), nullif(v_fields ->> 'taxId', ''), nullif(v_fields ->> 'bank', ''),
      nullif(v_fields ->> 'footer', ''), coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    ${recordHead("created", "v_row")}
  end if;
  return ${headJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_letterhead")}(${idType}, text, uuid, jsonb)`)}

-- Saves the print format of a slot: a document type, a legal entity (null for
-- the organization), a locale (null for any) and a name. fields: {
-- letterheadId, paper, orientation, margins, css, active, expectedVersion }.
-- expectedVersion is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function ${fn("upsert_print_format")}(tenant ${idType}, document_type text, fields jsonb default '{}', legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(upsert_print_format.name), ''), 'default');
  v_locale text := nullif(btrim(upsert_print_format.locale), '');
  v_fields jsonb := coalesce(upsert_print_format.fields, '{}'::jsonb);
  v_row ${formats}%rowtype;
  v_new ${formats}%rowtype;
begin
  if not ${can("upsert_print_format.tenant", manage)} then
    ${forbidden("not allowed to manage print formats")}
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    ${invalid("PRINT_FORMATS_INVALID", "fields must be an object")}
  end if;
  ${lock(`'print_formats:' || upsert_print_format.tenant::text`)}
  select * into v_row from ${formats} x
    where x.${f("tenant")} = upsert_print_format.tenant and x.${f("documentType")} = upsert_print_format.document_type and x.${f("name")} = v_name
      and x.${f("legalEntity")} is not distinct from upsert_print_format.legal_entity_id
      and x.${f("locale")} is not distinct from v_locale;
  if v_fields ? 'expectedVersion' and (not found or v_row.${f("updatedAt")} is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    ${fail(STALE_WRITE, "the print format changed since it was read", STALE_WRITE_SQLSTATE)}
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'letterheadId' then v_new.${f("letterhead")} := nullif(v_fields ->> 'letterheadId', '')::uuid; end if;
    if v_fields ? 'paper' then v_new.${f("paper")} := v_fields ->> 'paper'; end if;
    if v_fields ? 'orientation' then v_new.${f("orientation")} := v_fields ->> 'orientation'; end if;
    if v_fields ? 'margins' then v_new.${f("margins")} := v_fields -> 'margins'; end if;
    if v_fields ? 'css' then v_new.${f("css")} := nullif(v_fields ->> 'css', ''); end if;
    if v_fields ? 'active' then v_new.${f("active")} := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return ${formatJson("v_row")};
    end if;
    update ${formats} x set
      ${f("letterhead")} = v_new.${f("letterhead")}, ${f("paper")} = v_new.${f("paper")}, ${f("orientation")} = v_new.${f("orientation")},
      ${f("margins")} = v_new.${f("margins")}, ${f("css")} = v_new.${f("css")}, ${f("active")} = v_new.${f("active")},
      ${f("version")} = x.${f("version")} + 1, ${f("updatedAt")} = now()
    where x.${f("id")} = v_row.${f("id")}
    returning * into v_row;
    ${recordFormat("updated", "v_row")}
  else
    insert into ${formats} (${f("tenant")}, ${f("legalEntity")}, ${f("documentType")}, ${f("locale")}, ${f("name")}, ${f("letterhead")}, ${f("paper")}, ${f("orientation")}, ${f("margins")}, ${f("css")}, ${f("active")})
    values (upsert_print_format.tenant, upsert_print_format.legal_entity_id, upsert_print_format.document_type, v_locale, v_name,
      nullif(v_fields ->> 'letterheadId', '')::uuid, coalesce(v_fields ->> 'paper', 'A4'), coalesce(v_fields ->> 'orientation', 'portrait'),
      coalesce(v_fields -> 'margins', '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb), nullif(v_fields ->> 'css', ''),
      coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    ${recordFormat("created", "v_row")}
  end if;
  return ${formatJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_print_format")}(${idType}, text, jsonb, uuid, text, text)`)}

-- The letterheads of an organization, entity ones first.
create or replace function ${fn("list_letterheads")}(tenant ${idType}, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not ${can("list_letterheads.tenant", read)} then
    ${forbidden("not allowed to read letterheads")}
  end if;
  return coalesce((
    select jsonb_agg(${headJson("x")} order by x.${h("legalEntity")} nulls last, x.${h("name")})
    from ${heads} x
    where x.${h("tenant")} = list_letterheads.tenant
      and (list_letterheads.legal_entity_id is null or x.${h("legalEntity")} = list_letterheads.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_letterheads")}(${idType}, uuid)`)}

-- The print formats of an organization by document type, entity and locale.
create or replace function ${fn("list_print_formats")}(tenant ${idType}, document_type text default null, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not ${can("list_print_formats.tenant", read)} then
    ${forbidden("not allowed to read print formats")}
  end if;
  return coalesce((
    select jsonb_agg(${formatJson("x")} order by x.${f("documentType")}, x.${f("name")}, x.${f("legalEntity")} nulls first, x.${f("locale")} nulls first)
    from ${formats} x
    where x.${f("tenant")} = list_print_formats.tenant
      and (list_print_formats.document_type is null or x.${f("documentType")} = list_print_formats.document_type)
      and (list_print_formats.legal_entity_id is null or x.${f("legalEntity")} = list_print_formats.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_print_formats")}(${idType}, text, uuid)`)}

-- The format a document prints with, and its letterhead. The entity's own
-- format beats the organization's, and inside each the exact locale beats a
-- format for any locale. The letterhead is the format's, else the entity's
-- 'default' one, else the organization's.
create or replace function ${fn("resolve_print_format")}(tenant ${idType}, document_type text, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(resolve_print_format.name), ''), 'default');
  v_format ${formats}%rowtype;
  v_head ${heads}%rowtype;
begin
  if not ${can("resolve_print_format.tenant", read)} then
    ${forbidden("not allowed to read print formats")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_format from ${formats} x
    where x.${f("tenant")} = resolve_print_format.tenant and x.${f("documentType")} = resolve_print_format.document_type
      and x.${f("name")} = v_name and x.${f("active")}
      and (x.${f("legalEntity")} is null or x.${f("legalEntity")} = resolve_print_format.legal_entity_id)
      and (x.${f("locale")} is null or x.${f("locale")} = resolve_print_format.locale)
    order by (x.${f("legalEntity")} is null), (x.${f("locale")} is null)
    limit 1;`,
    fail(
      "PRINT_FORMATS_FORMAT_NOT_FOUND",
      "no print format for this document type",
      "P0002",
    ),
    "organization argument",
  )}
  if v_format.${f("letterhead")} is not null then
    select * into v_head from ${heads} x where x.${h("id")} = v_format.${f("letterhead")};
  else
    select * into v_head from ${heads} x
      where x.${h("tenant")} = resolve_print_format.tenant and x.${h("name")} = 'default' and x.${h("active")}
        and (x.${h("legalEntity")} is null or x.${h("legalEntity")} = resolve_print_format.legal_entity_id)
      order by (x.${h("legalEntity")} is null)
      limit 1;
  end if;
  return ${formatJson("v_format")} || jsonb_build_object('letterhead', case when v_head.${h("id")} is null then null else ${headJson("v_head")} end);
end;
$$;
${userGrant(`${fn("resolve_print_format")}(${idType}, text, uuid, text, text)`)}

-- Records a PDF that was made: the format and letterhead as they were, the
-- hash of the HTML and of the PDF, and where the file is stored (a storage
-- path, never a URL). The row never changes, so a later edit of the letterhead
-- leaves it as issued.
create or replace function ${fn("record_printed_document")}(tenant ${idType}, document_type text, document_id text, html_hash text, pdf_hash text, pdf_path text default null, byte_size bigint default null, renderer text default null, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_resolved jsonb;
  v_row ${printed}%rowtype;
begin
  if not ${can("record_printed_document.tenant", print)} then
    ${forbidden("not allowed to print documents")}
  end if;
  v_resolved := ${fn("resolve_print_format")}(record_printed_document.tenant, record_printed_document.document_type, record_printed_document.legal_entity_id, record_printed_document.locale, record_printed_document.name);
  insert into ${printed} (${p("tenant")}, ${p("documentType")}, ${p("documentId")}, ${p("legalEntity")}, ${p("locale")}, ${p("formatId")}, ${p("formatVersion")}, ${p("format")}, ${p("letterhead")}, ${p("htmlHash")}, ${p("pdfHash")}, ${p("pdfPath")}, ${p("byteSize")}, ${p("renderer")})
  values (record_printed_document.tenant, record_printed_document.document_type, record_printed_document.document_id, record_printed_document.legal_entity_id, record_printed_document.locale,
    (v_resolved ->> 'id')::uuid, (v_resolved ->> 'version')::integer, v_resolved - 'letterhead', v_resolved -> 'letterhead',
    record_printed_document.html_hash, record_printed_document.pdf_hash, nullif(record_printed_document.pdf_path, ''), record_printed_document.byte_size, nullif(record_printed_document.renderer, ''))
  returning * into v_row;
  ${recordPrinted}
  return ${printedJson("v_row")};
end;
$$;
${userGrant(`${fn("record_printed_document")}(${idType}, text, text, text, text, text, bigint, text, uuid, text, text)`)}

-- The PDFs made for a document, latest first. The first one is the issued
-- document: print it again from its own format and letterhead snapshots.
create or replace function ${fn("list_printed_documents")}(tenant ${idType}, document_type text default null, document_id text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not ${can("list_printed_documents.tenant", read)} then
    ${forbidden("not allowed to read printed documents")}
  end if;
  return coalesce((
    select jsonb_agg(${printedJson("y")} order by y.${p("printedAt")} desc, y.${p("id")})
    from (
      select * from ${printed} x
      where x.${p("tenant")} = list_printed_documents.tenant
        and (list_printed_documents.document_type is null or x.${p("documentType")} = list_printed_documents.document_type)
        and (list_printed_documents.document_id is null or x.${p("documentId")} = list_printed_documents.document_id)
      order by x.${p("printedAt")} desc, x.${p("id")}
      limit least(greatest(coalesce(list_printed_documents.max_rows, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_printed_documents")}(${idType}, text, text, integer)`)}

-- Printed documents are append-only.
create or replace function ${fn("printed_documents_guard")}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin${purgeBypass(ctx)}
  ${conflict("PRINT_FORMATS_APPEND_ONLY", "printed documents never change: print the document again instead")}
end;
$$;
${triggerGrant(`${fn("printed_documents_guard")}()`)}
drop trigger if exists ${ctx.trigger("printed_documents_guard")} on ${printed};
create trigger ${ctx.trigger("printed_documents_guard")} before update or delete on ${printed}
  for each row execute function ${fn("printed_documents_guard")}('${ctx.colName("printed", "tenant")}');
`;
}
