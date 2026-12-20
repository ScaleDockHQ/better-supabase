-- ==== alone: schema supabase/schemas/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block document-lifecycle@1 managed
-- @bsb-hash sha256:622eb30d28fc23fb9e67e065436ef46638b6b7e16766bf42ba9668b3610374a1
-- Submit, cancel and amend for any record type: a submitted record is read-only for every role, a cancelled record is final, and an amended copy is a new draft linked to the original and named with -1, -2 after it. Invoices, quotes, timesheets and payroll runs have presets; app tables name their own frozen columns.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Document lifecycle: submit, cancel and amend for any record type listed in
-- blocks.document-lifecycle.on. A submitted record is read-only for every
-- role, a cancelled one is final, and an amended copy is a new draft linked
-- to the original and named <original>-1, -2 and so on.

-- One row per record that has left draft: submitted (1), cancelled (2), or a
-- draft made by amend (0) that remembers the document it amends. A record
-- with no row is a draft. The row, not the record's own table, holds the
-- lifecycle, so an invoice, a quote or an app table can follow it unchanged.
create table "better_supabase"."lifecycle_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_lifecycle_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_lifecycle_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "docstatus" smallint not null default 0 constraint bsb_lifecycle_documents_docstatus_check check ("docstatus" in (0, 1, 2)),
  -- The record's number when submitted, or the original's with -1, -2 and so on.
  "name" text constraint bsb_lifecycle_documents_name_check check ("name" is null or length("name") >= 1 and length("name") <= 400),
  "root_name" text,
  "amendment" integer not null default 0 constraint bsb_lifecycle_documents_amendment_check check ("amendment" >= 0),
  "amended_from" uuid references "better_supabase"."lifecycle_documents" ("id") on delete restrict,
  "submitted_at" timestamptz,
  "submitted_by" uuid,
  "cancelled_at" timestamptz,
  "cancelled_by" uuid,
  "cancel_reason" text constraint bsb_lifecycle_documents_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("document_type", "document_id")
);
create index "lifecycle_documents_tenant_idx" on "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "docstatus");
-- A cancelled document is amended once at a time: only one live amendment.
create unique index "lifecycle_documents_amendment_idx" on "better_supabase"."lifecycle_documents" ("amended_from") where "amended_from" is not null and "docstatus" <> 2;
alter table "better_supabase"."lifecycle_documents" enable row level security;
revoke all on "better_supabase"."lifecycle_documents" from public, anon, authenticated;
grant select on "better_supabase"."lifecycle_documents" to authenticated;
grant all on "better_supabase"."lifecycle_documents" to service_role;
create policy bsb_lifecycle_documents_read on "better_supabase"."lifecycle_documents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))));

-- The record types under the lifecycle and how to reach their rows. The
-- bodies are rendered from blocks.document-lifecycle.on, so a call with any
-- other type fails before it reads a table.
create or replace function "better_supabase"."lifecycle_host"(doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_host jsonb;
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."lifecycle_host"(text, text) from public, anon, authenticated;

create or replace function "better_supabase"."lifecycle_settings"(doc_type text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."lifecycle_settings"(text) from public, anon, authenticated;

-- Row trigger of a table under the lifecycle: after submit the row can't be
-- deleted and only the allowed columns change (or, in freeze mode, every
-- column but the frozen ones). It runs for every role, the owner included.
-- Arguments: type, id column, mode, a json list of columns.
create or replace function "better_supabase"."lifecycle_guard"()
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
  select x."docstatus" into v_status from "better_supabase"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = v_old ->> tg_argv[1];
  if v_status is null or v_status = 0 then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'a submitted or cancelled document can''t be deleted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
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
    raise exception 'a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."lifecycle_guard"() from public, anon, authenticated;

-- Row trigger of a child table (lines): its rows follow the parent, which is
-- locked after submit. Arguments: type, parent key column.
create or replace function "better_supabase"."lifecycle_child_guard"()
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
    select 1 from "better_supabase"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = any (v_parent) and x."docstatus" in (1, 2)
  ) then
    raise exception 'the lines of a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."lifecycle_child_guard"() from public, anon, authenticated;

-- Submits a draft: from now on it is read-only. A draft made by amend keeps
-- its name and its link to the original.
create or replace function "better_supabase"."submit_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
  v_name text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(submit_document.doc_type, submit_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(submit_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.submit'), false)) then
    raise exception 'not allowed to submit documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = submit_document.doc_type and x."document_id" = submit_document.doc_id for update;
  if found and v_row."docstatus" = 1 then
    raise exception 'this document is already submitted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_SUBMITTED';
  end if;
  if found and v_row."docstatus" = 2 then
    raise exception 'a cancelled document can''t be submitted: amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_CANCELLED';
  end if;
  if found then
    update "better_supabase"."lifecycle_documents" x set "docstatus" = 1, "submitted_at" = now(), "submitted_by" = auth.uid(), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  else
    v_name := coalesce(nullif(v_host ->> (v_settings ->> 'name'), ''), submit_document.doc_id);
    insert into "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "document_id", "docstatus", "name", "root_name", "submitted_at", "submitted_by")
      values (v_tenant, submit_document.doc_type, submit_document.doc_id, 1, v_name, v_name, now(), auth.uid())
      returning * into v_row;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."submit_document"(text, text) from public, anon;
grant execute on function "better_supabase"."submit_document"(text, text) to authenticated, service_role;

-- Cancels a submitted document: submitted to cancelled and nothing else. It
-- fails while a live document was copied from it, and returns what it had
-- consumed on its own sources.
create or replace function "better_supabase"."cancel_document"(doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(cancel_document.doc_type, cancel_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(cancel_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.cancel'), false)) then
    raise exception 'not allowed to cancel documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = cancel_document.doc_type and x."document_id" = cancel_document.doc_id for update;
  if not found or v_row."docstatus" <> 1 then
    raise exception 'only a submitted document can be cancelled' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_SUBMITTED';
  end if;
  update "better_supabase"."lifecycle_documents" x set "docstatus" = 2, "cancelled_at" = now(), "cancelled_by" = auth.uid(),
      "cancel_reason" = nullif(trim(cancel_document.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_document"(text, text, text) from public, anon;
grant execute on function "better_supabase"."cancel_document"(text, text, text) to authenticated, service_role;

-- Amends a cancelled document: a new draft that copies it, named after the
-- original with -1, -2 and so on, and linked to the cancelled one.
create or replace function "better_supabase"."amend_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_source "better_supabase"."lifecycle_documents"%rowtype;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
  v_copy jsonb;
  v_name text;
  v_new_id text;
  v_columns text;
  v_child jsonb;
  v_child_row jsonb;
  v_key text;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(amend_document.doc_type, amend_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(amend_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.amend'), false)) then
    raise exception 'not allowed to amend documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_source from "better_supabase"."lifecycle_documents" x
    where x."document_type" = amend_document.doc_type and x."document_id" = amend_document.doc_id for update;
  if not found or v_source."docstatus" <> 2 then
    raise exception 'only a cancelled document can be amended' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_CANCELLED';
  end if;
  if exists (select 1 from "better_supabase"."lifecycle_documents" x where x."amended_from" = v_source."id" and x."docstatus" <> 2) then
    raise exception 'this document already has a live amendment' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_AMENDED';
  end if;
  v_name := coalesce(v_source."root_name", v_source."name", v_source."document_id") || '-' || (v_source."amendment" + 1)::text;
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
  insert into "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "document_id", "docstatus", "name", "root_name", "amendment", "amended_from")
    values (v_tenant, amend_document.doc_type, v_new_id, 0, v_name, coalesce(v_source."root_name", v_source."name"), v_source."amendment" + 1, v_source."id")
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."amend_document"(text, text) from public, anon;
grant execute on function "better_supabase"."amend_document"(text, text) to authenticated, service_role;

-- The lifecycle state of one document. A record with no row is a draft.
create or replace function "better_supabase"."get_lifecycle_document"(doc_type text, doc_id text)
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
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
begin
  v_host := "better_supabase"."lifecycle_host"(get_lifecycle_document.doc_type, get_lifecycle_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(get_lifecycle_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = get_lifecycle_document.doc_type and x."document_id" = get_lifecycle_document.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', v_tenant, 'documentType', get_lifecycle_document.doc_type,
      'documentId', get_lifecycle_document.doc_id, 'docstatus', 0, 'name', null, 'rootName', null, 'amendment', 0,
      'amendedFrom', null, 'amendedTo', null, 'submittedAt', null, 'submittedBy', null, 'cancelledAt', null,
      'cancelledBy', null, 'cancelReason', null, 'createdAt', null, 'updatedAt', null);
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_lifecycle_document"(text, text) from public, anon;
grant execute on function "better_supabase"."get_lifecycle_document"(text, text) to authenticated, service_role;

-- Documents with a lifecycle row, latest first. filters is { documentType,
-- docstatus, amendedFrom (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_lifecycle_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_lifecycle_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_lifecycle_documents.tenant, 'document_lifecycle.read'), false)) then
    raise exception 'not allowed to read the document lifecycle' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('documentType', 'docstatus') then
      raise exception 'facet is one of documentType, docstatus' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'documentType' then (x."document_type")::text when 'docstatus' then (x."docstatus"::text)::text end) as v
      from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_lifecycle_documents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_lifecycle_documents"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."lifecycle_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lifecycle_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lifecycle_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lifecycle_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."lifecycle_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block-data document-lifecycle
-- @bsb-hash sha256:2eeade303bebf86fdc2494cf6d729e6c576f399e0180286de0c28af1373d370f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-lifecycle', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block document-lifecycle@1 managed
-- @bsb-hash sha256:abed0a4b890d20d42237c7244205665888f6fb76731a5ef486ca4ee105a078cd
-- Submit, cancel and amend for any record type: a submitted record is read-only for every role, a cancelled record is final, and an amended copy is a new draft linked to the original and named with -1, -2 after it. Invoices, quotes, timesheets and payroll runs have presets; app tables name their own frozen columns.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Document lifecycle: submit, cancel and amend for any record type listed in
-- blocks.document-lifecycle.on. A submitted record is read-only for every
-- role, a cancelled one is final, and an amended copy is a new draft linked
-- to the original and named <original>-1, -2 and so on.

-- One row per record that has left draft: submitted (1), cancelled (2), or a
-- draft made by amend (0) that remembers the document it amends. A record
-- with no row is a draft. The row, not the record's own table, holds the
-- lifecycle, so an invoice, a quote or an app table can follow it unchanged.
create table "better_supabase"."lifecycle_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_lifecycle_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_lifecycle_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "docstatus" smallint not null default 0 constraint bsb_lifecycle_documents_docstatus_check check ("docstatus" in (0, 1, 2)),
  -- The record's number when submitted, or the original's with -1, -2 and so on.
  "name" text constraint bsb_lifecycle_documents_name_check check ("name" is null or length("name") >= 1 and length("name") <= 400),
  "root_name" text,
  "amendment" integer not null default 0 constraint bsb_lifecycle_documents_amendment_check check ("amendment" >= 0),
  "amended_from" uuid references "better_supabase"."lifecycle_documents" ("id") on delete restrict,
  "submitted_at" timestamptz,
  "submitted_by" uuid,
  "cancelled_at" timestamptz,
  "cancelled_by" uuid,
  "cancel_reason" text constraint bsb_lifecycle_documents_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("document_type", "document_id")
);
create index "lifecycle_documents_tenant_idx" on "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "docstatus");
-- A cancelled document is amended once at a time: only one live amendment.
create unique index "lifecycle_documents_amendment_idx" on "better_supabase"."lifecycle_documents" ("amended_from") where "amended_from" is not null and "docstatus" <> 2;
alter table "better_supabase"."lifecycle_documents" enable row level security;
revoke all on "better_supabase"."lifecycle_documents" from public, anon, authenticated;
grant select on "better_supabase"."lifecycle_documents" to authenticated;
grant all on "better_supabase"."lifecycle_documents" to service_role;
create policy bsb_lifecycle_documents_read on "better_supabase"."lifecycle_documents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))));

-- The record types under the lifecycle and how to reach their rows. The
-- bodies are rendered from blocks.document-lifecycle.on, so a call with any
-- other type fails before it reads a table.
create or replace function "better_supabase"."lifecycle_host"(doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_host jsonb;
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."lifecycle_host"(text, text) from public, anon, authenticated;

create or replace function "better_supabase"."lifecycle_settings"(doc_type text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."lifecycle_settings"(text) from public, anon, authenticated;

-- Row trigger of a table under the lifecycle: after submit the row can't be
-- deleted and only the allowed columns change (or, in freeze mode, every
-- column but the frozen ones). It runs for every role, the owner included.
-- Arguments: type, id column, mode, a json list of columns.
create or replace function "better_supabase"."lifecycle_guard"()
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
  select x."docstatus" into v_status from "better_supabase"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = v_old ->> tg_argv[1];
  if v_status is null or v_status = 0 then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'a submitted or cancelled document can''t be deleted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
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
    raise exception 'a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."lifecycle_guard"() from public, anon, authenticated;

-- Row trigger of a child table (lines): its rows follow the parent, which is
-- locked after submit. Arguments: type, parent key column.
create or replace function "better_supabase"."lifecycle_child_guard"()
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
    select 1 from "better_supabase"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = any (v_parent) and x."docstatus" in (1, 2)
  ) then
    raise exception 'the lines of a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."lifecycle_child_guard"() from public, anon, authenticated;

-- Submits a draft: from now on it is read-only. A draft made by amend keeps
-- its name and its link to the original.
create or replace function "better_supabase"."submit_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
  v_name text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(submit_document.doc_type, submit_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(submit_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.submit'), false)) then
    raise exception 'not allowed to submit documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = submit_document.doc_type and x."document_id" = submit_document.doc_id for update;
  if found and v_row."docstatus" = 1 then
    raise exception 'this document is already submitted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_SUBMITTED';
  end if;
  if found and v_row."docstatus" = 2 then
    raise exception 'a cancelled document can''t be submitted: amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_CANCELLED';
  end if;
  if found then
    update "better_supabase"."lifecycle_documents" x set "docstatus" = 1, "submitted_at" = now(), "submitted_by" = auth.uid(), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  else
    v_name := coalesce(nullif(v_host ->> (v_settings ->> 'name'), ''), submit_document.doc_id);
    insert into "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "document_id", "docstatus", "name", "root_name", "submitted_at", "submitted_by")
      values (v_tenant, submit_document.doc_type, submit_document.doc_id, 1, v_name, v_name, now(), auth.uid())
      returning * into v_row;
  end if;
  perform "better_supabase".emit_event(
    'lifecycle_document.submitted',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'documentType', v_row."document_type", 'documentId', v_row."document_id", 'name', v_row."name", 'docstatus', v_row."docstatus", 'amendedFrom', v_row."amended_from"),
    'lifecycle-documents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/document-lifecycle'
  );
  perform better_supabase.audit_event(
    event_type => 'lifecycle_document.submitted',
    category => 'data',
    target_type => 'lifecycle_document',
    record_id => v_row."id"::text,
    target_label => coalesce(v_row."name", v_row."document_id"),
    summary => 'submitted ' || v_row."document_type",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'documentType', v_row."document_type", 'documentId', v_row."document_id", 'name', v_row."name", 'docstatus', v_row."docstatus", 'amendedFrom', v_row."amended_from")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."submit_document"(text, text) from public, anon;
grant execute on function "better_supabase"."submit_document"(text, text) to authenticated, service_role;

-- Cancels a submitted document: submitted to cancelled and nothing else. It
-- fails while a live document was copied from it, and returns what it had
-- consumed on its own sources.
create or replace function "better_supabase"."cancel_document"(doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(cancel_document.doc_type, cancel_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(cancel_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.cancel'), false)) then
    raise exception 'not allowed to cancel documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = cancel_document.doc_type and x."document_id" = cancel_document.doc_id for update;
  if not found or v_row."docstatus" <> 1 then
    raise exception 'only a submitted document can be cancelled' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_SUBMITTED';
  end if;
  perform "better_supabase"."assert_document_cancellable"(v_row."tenant_id", v_row."document_type", v_row."document_id");
  update "better_supabase"."lifecycle_documents" x set "docstatus" = 2, "cancelled_at" = now(), "cancelled_by" = auth.uid(),
      "cancel_reason" = nullif(trim(cancel_document.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase"."release_links_for"(v_row."tenant_id", v_row."document_type", v_row."document_id", 'document cancelled');
  perform "better_supabase".emit_event(
    'lifecycle_document.cancelled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'documentType', v_row."document_type", 'documentId', v_row."document_id", 'name', v_row."name", 'docstatus', v_row."docstatus", 'amendedFrom', v_row."amended_from"),
    'lifecycle-documents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/document-lifecycle'
  );
  perform better_supabase.audit_event(
    event_type => 'lifecycle_document.cancelled',
    category => 'data',
    target_type => 'lifecycle_document',
    record_id => v_row."id"::text,
    target_label => coalesce(v_row."name", v_row."document_id"),
    summary => 'cancelled ' || v_row."document_type",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'documentType', v_row."document_type", 'documentId', v_row."document_id", 'name', v_row."name", 'docstatus', v_row."docstatus", 'amendedFrom', v_row."amended_from")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_document"(text, text, text) from public, anon;
grant execute on function "better_supabase"."cancel_document"(text, text, text) to authenticated, service_role;

-- Amends a cancelled document: a new draft that copies it, named after the
-- original with -1, -2 and so on, and linked to the cancelled one.
create or replace function "better_supabase"."amend_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_source "better_supabase"."lifecycle_documents"%rowtype;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
  v_copy jsonb;
  v_name text;
  v_new_id text;
  v_columns text;
  v_child jsonb;
  v_child_row jsonb;
  v_key text;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(amend_document.doc_type, amend_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(amend_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.amend'), false)) then
    raise exception 'not allowed to amend documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_source from "better_supabase"."lifecycle_documents" x
    where x."document_type" = amend_document.doc_type and x."document_id" = amend_document.doc_id for update;
  if not found or v_source."docstatus" <> 2 then
    raise exception 'only a cancelled document can be amended' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_CANCELLED';
  end if;
  if exists (select 1 from "better_supabase"."lifecycle_documents" x where x."amended_from" = v_source."id" and x."docstatus" <> 2) then
    raise exception 'this document already has a live amendment' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_AMENDED';
  end if;
  v_name := coalesce(v_source."root_name", v_source."name", v_source."document_id") || '-' || (v_source."amendment" + 1)::text;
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
  insert into "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "document_id", "docstatus", "name", "root_name", "amendment", "amended_from")
    values (v_tenant, amend_document.doc_type, v_new_id, 0, v_name, coalesce(v_source."root_name", v_source."name"), v_source."amendment" + 1, v_source."id")
    returning * into v_row;
  perform "better_supabase".emit_event(
    'lifecycle_document.amended',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'documentType', v_row."document_type", 'documentId', v_row."document_id", 'name', v_row."name", 'docstatus', v_row."docstatus", 'amendedFrom', v_row."amended_from"),
    'lifecycle-documents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/document-lifecycle'
  );
  perform better_supabase.audit_event(
    event_type => 'lifecycle_document.amended',
    category => 'data',
    target_type => 'lifecycle_document',
    record_id => v_row."id"::text,
    target_label => coalesce(v_row."name", v_row."document_id"),
    summary => 'amended ' || v_row."document_type",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'documentType', v_row."document_type", 'documentId', v_row."document_id", 'name', v_row."name", 'docstatus', v_row."docstatus", 'amendedFrom', v_row."amended_from")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."amend_document"(text, text) from public, anon;
grant execute on function "better_supabase"."amend_document"(text, text) to authenticated, service_role;

-- The lifecycle state of one document. A record with no row is a draft.
create or replace function "better_supabase"."get_lifecycle_document"(doc_type text, doc_id text)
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
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
begin
  v_host := "better_supabase"."lifecycle_host"(get_lifecycle_document.doc_type, get_lifecycle_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(get_lifecycle_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = get_lifecycle_document.doc_type and x."document_id" = get_lifecycle_document.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', v_tenant, 'documentType', get_lifecycle_document.doc_type,
      'documentId', get_lifecycle_document.doc_id, 'docstatus', 0, 'name', null, 'rootName', null, 'amendment', 0,
      'amendedFrom', null, 'amendedTo', null, 'submittedAt', null, 'submittedBy', null, 'cancelledAt', null,
      'cancelledBy', null, 'cancelReason', null, 'createdAt', null, 'updatedAt', null);
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_lifecycle_document"(text, text) from public, anon;
grant execute on function "better_supabase"."get_lifecycle_document"(text, text) to authenticated, service_role;

-- Documents with a lifecycle row, latest first. filters is { documentType,
-- docstatus, amendedFrom (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_lifecycle_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_lifecycle_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_lifecycle_documents.tenant, 'document_lifecycle.read'), false)) then
    raise exception 'not allowed to read the document lifecycle' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('documentType', 'docstatus') then
      raise exception 'facet is one of documentType, docstatus' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'documentType' then (x."document_type")::text when 'docstatus' then (x."docstatus"::text)::text end) as v
      from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_lifecycle_documents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_lifecycle_documents"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."lifecycle_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lifecycle_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lifecycle_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lifecycle_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."lifecycle_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.lifecycle_documents deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"lifecycle_document","event_prefix":"lifecycle_document"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block-data document-lifecycle
-- @bsb-hash sha256:2eeade303bebf86fdc2494cf6d729e6c576f399e0180286de0c28af1373d370f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-lifecycle', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block document-lifecycle@1 managed
-- @bsb-hash sha256:7c82eb98c084a22c708248c69d0ad7c8c8591ff361fa9067466ff9aff66773af
-- Submit, cancel and amend for any record type: a submitted record is read-only for every role, a cancelled record is final, and an amended copy is a new draft linked to the original and named with -1, -2 after it. Invoices, quotes, timesheets and payroll runs have presets; app tables name their own frozen columns.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Document lifecycle: submit, cancel and amend for any record type listed in
-- blocks.document-lifecycle.on. A submitted record is read-only for every
-- role, a cancelled one is final, and an amended copy is a new draft linked
-- to the original and named <original>-1, -2 and so on.

-- One row per record that has left draft: submitted (1), cancelled (2), or a
-- draft made by amend (0) that remembers the document it amends. A record
-- with no row is a draft. The row, not the record's own table, holds the
-- lifecycle, so an invoice, a quote or an app table can follow it unchanged.
create table "app_private"."lifecycle_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_lifecycle_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_lifecycle_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "docstatus" smallint not null default 0 constraint bsb_lifecycle_documents_docstatus_check check ("docstatus" in (0, 1, 2)),
  -- The record's number when submitted, or the original's with -1, -2 and so on.
  "name" text constraint bsb_lifecycle_documents_name_check check ("name" is null or length("name") >= 1 and length("name") <= 400),
  "root_name" text,
  "amendment" integer not null default 0 constraint bsb_lifecycle_documents_amendment_check check ("amendment" >= 0),
  "amended_from" uuid references "app_private"."lifecycle_documents" ("id") on delete restrict,
  "submitted_at" timestamptz,
  "submitted_by" uuid,
  "cancelled_at" timestamptz,
  "cancelled_by" uuid,
  "cancel_reason" text constraint bsb_lifecycle_documents_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("document_type", "document_id")
);
create index "lifecycle_documents_tenant_idx" on "app_private"."lifecycle_documents" ("tenant_id", "document_type", "docstatus");
-- A cancelled document is amended once at a time: only one live amendment.
create unique index "lifecycle_documents_amendment_idx" on "app_private"."lifecycle_documents" ("amended_from") where "amended_from" is not null and "docstatus" <> 2;
alter table "app_private"."lifecycle_documents" enable row level security;
revoke all on "app_private"."lifecycle_documents" from public, anon, authenticated;
grant select on "app_private"."lifecycle_documents" to authenticated;
grant all on "app_private"."lifecycle_documents" to service_role;
create policy bsb_lifecycle_documents_read on "app_private"."lifecycle_documents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))));

-- The record types under the lifecycle and how to reach their rows. The
-- bodies are rendered from blocks.document-lifecycle.on, so a call with any
-- other type fails before it reads a table.
create or replace function "app_private"."lifecycle_host"(doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_host jsonb;
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "app_private"."lifecycle_host"(text, text) from public, anon, authenticated;

create or replace function "app_private"."lifecycle_settings"(doc_type text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "app_private"."lifecycle_settings"(text) from public, anon, authenticated;

-- Row trigger of a table under the lifecycle: after submit the row can't be
-- deleted and only the allowed columns change (or, in freeze mode, every
-- column but the frozen ones). It runs for every role, the owner included.
-- Arguments: type, id column, mode, a json list of columns.
create or replace function "app_private"."lifecycle_guard"()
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
  select x."docstatus" into v_status from "app_private"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = v_old ->> tg_argv[1];
  if v_status is null or v_status = 0 then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'a submitted or cancelled document can''t be deleted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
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
    raise exception 'a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  return new;
end;
$$;
revoke execute on function "app_private"."lifecycle_guard"() from public, anon, authenticated;

-- Row trigger of a child table (lines): its rows follow the parent, which is
-- locked after submit. Arguments: type, parent key column.
create or replace function "app_private"."lifecycle_child_guard"()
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
    select 1 from "app_private"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = any (v_parent) and x."docstatus" in (1, 2)
  ) then
    raise exception 'the lines of a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;
revoke execute on function "app_private"."lifecycle_child_guard"() from public, anon, authenticated;

-- Submits a draft: from now on it is read-only. A draft made by amend keeps
-- its name and its link to the original.
create or replace function "app_private"."submit_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "app_private"."lifecycle_documents"%rowtype;
  v_name text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "app_private"."lifecycle_host"(submit_document.doc_type, submit_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "app_private"."lifecycle_settings"(submit_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.submit'), false)) then
    raise exception 'not allowed to submit documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."lifecycle_documents" x
    where x."document_type" = submit_document.doc_type and x."document_id" = submit_document.doc_id for update;
  if found and v_row."docstatus" = 1 then
    raise exception 'this document is already submitted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_SUBMITTED';
  end if;
  if found and v_row."docstatus" = 2 then
    raise exception 'a cancelled document can''t be submitted: amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_CANCELLED';
  end if;
  if found then
    update "app_private"."lifecycle_documents" x set "docstatus" = 1, "submitted_at" = now(), "submitted_by" = auth.uid(), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  else
    v_name := coalesce(nullif(v_host ->> (v_settings ->> 'name'), ''), submit_document.doc_id);
    insert into "app_private"."lifecycle_documents" ("tenant_id", "document_type", "document_id", "docstatus", "name", "root_name", "submitted_at", "submitted_by")
      values (v_tenant, submit_document.doc_type, submit_document.doc_id, 1, v_name, v_name, now(), auth.uid())
      returning * into v_row;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "app_private"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."submit_document"(text, text) from public, anon;
grant execute on function "app_private"."submit_document"(text, text) to authenticated, service_role;

-- Cancels a submitted document: submitted to cancelled and nothing else. It
-- fails while a live document was copied from it, and returns what it had
-- consumed on its own sources.
create or replace function "app_private"."cancel_document"(doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "app_private"."lifecycle_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "app_private"."lifecycle_host"(cancel_document.doc_type, cancel_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "app_private"."lifecycle_settings"(cancel_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.cancel'), false)) then
    raise exception 'not allowed to cancel documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."lifecycle_documents" x
    where x."document_type" = cancel_document.doc_type and x."document_id" = cancel_document.doc_id for update;
  if not found or v_row."docstatus" <> 1 then
    raise exception 'only a submitted document can be cancelled' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_SUBMITTED';
  end if;
  update "app_private"."lifecycle_documents" x set "docstatus" = 2, "cancelled_at" = now(), "cancelled_by" = auth.uid(),
      "cancel_reason" = nullif(trim(cancel_document.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "app_private"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."cancel_document"(text, text, text) from public, anon;
grant execute on function "app_private"."cancel_document"(text, text, text) to authenticated, service_role;

-- Amends a cancelled document: a new draft that copies it, named after the
-- original with -1, -2 and so on, and linked to the cancelled one.
create or replace function "app_private"."amend_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_source "app_private"."lifecycle_documents"%rowtype;
  v_row "app_private"."lifecycle_documents"%rowtype;
  v_copy jsonb;
  v_name text;
  v_new_id text;
  v_columns text;
  v_child jsonb;
  v_child_row jsonb;
  v_key text;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "app_private"."lifecycle_host"(amend_document.doc_type, amend_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "app_private"."lifecycle_settings"(amend_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.amend'), false)) then
    raise exception 'not allowed to amend documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_source from "app_private"."lifecycle_documents" x
    where x."document_type" = amend_document.doc_type and x."document_id" = amend_document.doc_id for update;
  if not found or v_source."docstatus" <> 2 then
    raise exception 'only a cancelled document can be amended' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_CANCELLED';
  end if;
  if exists (select 1 from "app_private"."lifecycle_documents" x where x."amended_from" = v_source."id" and x."docstatus" <> 2) then
    raise exception 'this document already has a live amendment' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_AMENDED';
  end if;
  v_name := coalesce(v_source."root_name", v_source."name", v_source."document_id") || '-' || (v_source."amendment" + 1)::text;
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
  insert into "app_private"."lifecycle_documents" ("tenant_id", "document_type", "document_id", "docstatus", "name", "root_name", "amendment", "amended_from")
    values (v_tenant, amend_document.doc_type, v_new_id, 0, v_name, coalesce(v_source."root_name", v_source."name"), v_source."amendment" + 1, v_source."id")
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "app_private"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."amend_document"(text, text) from public, anon;
grant execute on function "app_private"."amend_document"(text, text) to authenticated, service_role;

-- The lifecycle state of one document. A record with no row is a draft.
create or replace function "app_private"."get_lifecycle_document"(doc_type text, doc_id text)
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
  v_tenant uuid;
  v_row "app_private"."lifecycle_documents"%rowtype;
begin
  v_host := "app_private"."lifecycle_host"(get_lifecycle_document.doc_type, get_lifecycle_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "app_private"."lifecycle_settings"(get_lifecycle_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  select * into v_row from "app_private"."lifecycle_documents" x
    where x."document_type" = get_lifecycle_document.doc_type and x."document_id" = get_lifecycle_document.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', v_tenant, 'documentType', get_lifecycle_document.doc_type,
      'documentId', get_lifecycle_document.doc_id, 'docstatus', 0, 'name', null, 'rootName', null, 'amendment', 0,
      'amendedFrom', null, 'amendedTo', null, 'submittedAt', null, 'submittedBy', null, 'cancelledAt', null,
      'cancelledBy', null, 'cancelReason', null, 'createdAt', null, 'updatedAt', null);
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "app_private"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."get_lifecycle_document"(text, text) from public, anon;
grant execute on function "app_private"."get_lifecycle_document"(text, text) to authenticated, service_role;

-- Documents with a lifecycle row, latest first. filters is { documentType,
-- docstatus, amendedFrom (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "app_private"."list_lifecycle_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_lifecycle_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_lifecycle_documents.tenant, 'document_lifecycle.read'), false)) then
    raise exception 'not allowed to read the document lifecycle' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('documentType', 'docstatus') then
      raise exception 'facet is one of documentType, docstatus' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'documentType' then (x."document_type")::text when 'docstatus' then (x."docstatus"::text)::text end) as v
      from "app_private"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "app_private"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "app_private"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "app_private"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "app_private"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_lifecycle_documents"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_lifecycle_documents"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."lifecycle_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."lifecycle_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."lifecycle_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."lifecycle_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."lifecycle_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block-data document-lifecycle
-- @bsb-hash sha256:2eeade303bebf86fdc2494cf6d729e6c576f399e0180286de0c28af1373d370f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-lifecycle', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block document-lifecycle@1 managed
-- @bsb-hash sha256:81abb79e0ebede58c491678de174070238a1d9891da3dddd9dcab83d88947a35
-- Submit, cancel and amend for any record type: a submitted record is read-only for every role, a cancelled record is final, and an amended copy is a new draft linked to the original and named with -1, -2 after it. Invoices, quotes, timesheets and payroll runs have presets; app tables name their own frozen columns.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Document lifecycle: submit, cancel and amend for any record type listed in
-- blocks.document-lifecycle.on. A submitted record is read-only for every
-- role, a cancelled one is final, and an amended copy is a new draft linked
-- to the original and named <original>-1, -2 and so on.

-- One row per record that has left draft: submitted (1), cancelled (2), or a
-- draft made by amend (0) that remembers the document it amends. A record
-- with no row is a draft. The row, not the record's own table, holds the
-- lifecycle, so an invoice, a quote or an app table can follow it unchanged.
create table "better_supabase"."lifecycle_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_lifecycle_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_lifecycle_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "docstatus" smallint not null default 0 constraint bsb_lifecycle_documents_docstatus_check check ("docstatus" in (0, 1, 2)),
  -- The record's number when submitted, or the original's with -1, -2 and so on.
  "name" text constraint bsb_lifecycle_documents_name_check check ("name" is null or length("name") >= 1 and length("name") <= 400),
  "root_name" text,
  "amendment" integer not null default 0 constraint bsb_lifecycle_documents_amendment_check check ("amendment" >= 0),
  "amended_from" uuid references "better_supabase"."lifecycle_documents" ("id") on delete restrict,
  "submitted_at" timestamptz,
  "submitted_by" uuid,
  "cancelled_at" timestamptz,
  "cancelled_by" uuid,
  "cancel_reason" text constraint bsb_lifecycle_documents_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("document_type", "document_id")
);
create index "lifecycle_documents_tenant_idx" on "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "docstatus");
-- A cancelled document is amended once at a time: only one live amendment.
create unique index "lifecycle_documents_amendment_idx" on "better_supabase"."lifecycle_documents" ("amended_from") where "amended_from" is not null and "docstatus" <> 2;
alter table "better_supabase"."lifecycle_documents" enable row level security;
revoke all on "better_supabase"."lifecycle_documents" from public, anon, authenticated;
grant select on "better_supabase"."lifecycle_documents" to authenticated;
grant all on "better_supabase"."lifecycle_documents" to service_role;
create policy bsb_lifecycle_documents_read on "better_supabase"."lifecycle_documents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))));

-- The record types under the lifecycle and how to reach their rows. The
-- bodies are rendered from blocks.document-lifecycle.on, so a call with any
-- other type fails before it reads a table.
create or replace function "better_supabase"."lifecycle_host"(doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_host jsonb;
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."lifecycle_host"(text, text) from public, anon, authenticated;

create or replace function "better_supabase"."lifecycle_settings"(doc_type text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."lifecycle_settings"(text) from public, anon, authenticated;

-- Row trigger of a table under the lifecycle: after submit the row can't be
-- deleted and only the allowed columns change (or, in freeze mode, every
-- column but the frozen ones). It runs for every role, the owner included.
-- Arguments: type, id column, mode, a json list of columns.
create or replace function "better_supabase"."lifecycle_guard"()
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
  select x."docstatus" into v_status from "better_supabase"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = v_old ->> tg_argv[1];
  if v_status is null or v_status = 0 then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'a submitted or cancelled document can''t be deleted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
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
    raise exception 'a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."lifecycle_guard"() from public, anon, authenticated;

-- Row trigger of a child table (lines): its rows follow the parent, which is
-- locked after submit. Arguments: type, parent key column.
create or replace function "better_supabase"."lifecycle_child_guard"()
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
    select 1 from "better_supabase"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = any (v_parent) and x."docstatus" in (1, 2)
  ) then
    raise exception 'the lines of a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."lifecycle_child_guard"() from public, anon, authenticated;

-- Submits a draft: from now on it is read-only. A draft made by amend keeps
-- its name and its link to the original.
create or replace function "better_supabase"."submit_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
  v_name text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(submit_document.doc_type, submit_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(submit_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.submit'), false)) then
    raise exception 'not allowed to submit documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = submit_document.doc_type and x."document_id" = submit_document.doc_id for update;
  if found and v_row."docstatus" = 1 then
    raise exception 'this document is already submitted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_SUBMITTED';
  end if;
  if found and v_row."docstatus" = 2 then
    raise exception 'a cancelled document can''t be submitted: amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_CANCELLED';
  end if;
  if found then
    update "better_supabase"."lifecycle_documents" x set "docstatus" = 1, "submitted_at" = now(), "submitted_by" = auth.uid(), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  else
    v_name := coalesce(nullif(v_host ->> (v_settings ->> 'name'), ''), submit_document.doc_id);
    insert into "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "document_id", "docstatus", "name", "root_name", "submitted_at", "submitted_by")
      values (v_tenant, submit_document.doc_type, submit_document.doc_id, 1, v_name, v_name, now(), auth.uid())
      returning * into v_row;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."submit_document"(text, text) from public, anon;
grant execute on function "better_supabase"."submit_document"(text, text) to authenticated, service_role;

-- Cancels a submitted document: submitted to cancelled and nothing else. It
-- fails while a live document was copied from it, and returns what it had
-- consumed on its own sources.
create or replace function "better_supabase"."cancel_document"(doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(cancel_document.doc_type, cancel_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(cancel_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.cancel'), false)) then
    raise exception 'not allowed to cancel documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = cancel_document.doc_type and x."document_id" = cancel_document.doc_id for update;
  if not found or v_row."docstatus" <> 1 then
    raise exception 'only a submitted document can be cancelled' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_SUBMITTED';
  end if;
  update "better_supabase"."lifecycle_documents" x set "docstatus" = 2, "cancelled_at" = now(), "cancelled_by" = auth.uid(),
      "cancel_reason" = nullif(trim(cancel_document.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_document"(text, text, text) from public, anon;
grant execute on function "better_supabase"."cancel_document"(text, text, text) to authenticated, service_role;

-- Amends a cancelled document: a new draft that copies it, named after the
-- original with -1, -2 and so on, and linked to the cancelled one.
create or replace function "better_supabase"."amend_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_source "better_supabase"."lifecycle_documents"%rowtype;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
  v_copy jsonb;
  v_name text;
  v_new_id text;
  v_columns text;
  v_child jsonb;
  v_child_row jsonb;
  v_key text;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(amend_document.doc_type, amend_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(amend_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.amend'), false)) then
    raise exception 'not allowed to amend documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_source from "better_supabase"."lifecycle_documents" x
    where x."document_type" = amend_document.doc_type and x."document_id" = amend_document.doc_id for update;
  if not found or v_source."docstatus" <> 2 then
    raise exception 'only a cancelled document can be amended' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_CANCELLED';
  end if;
  if exists (select 1 from "better_supabase"."lifecycle_documents" x where x."amended_from" = v_source."id" and x."docstatus" <> 2) then
    raise exception 'this document already has a live amendment' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_AMENDED';
  end if;
  v_name := coalesce(v_source."root_name", v_source."name", v_source."document_id") || '-' || (v_source."amendment" + 1)::text;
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
  insert into "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "document_id", "docstatus", "name", "root_name", "amendment", "amended_from")
    values (v_tenant, amend_document.doc_type, v_new_id, 0, v_name, coalesce(v_source."root_name", v_source."name"), v_source."amendment" + 1, v_source."id")
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."amend_document"(text, text) from public, anon;
grant execute on function "better_supabase"."amend_document"(text, text) to authenticated, service_role;

-- The lifecycle state of one document. A record with no row is a draft.
create or replace function "better_supabase"."get_lifecycle_document"(doc_type text, doc_id text)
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
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
begin
  v_host := "better_supabase"."lifecycle_host"(get_lifecycle_document.doc_type, get_lifecycle_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(get_lifecycle_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = get_lifecycle_document.doc_type and x."document_id" = get_lifecycle_document.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', v_tenant, 'documentType', get_lifecycle_document.doc_type,
      'documentId', get_lifecycle_document.doc_id, 'docstatus', 0, 'name', null, 'rootName', null, 'amendment', 0,
      'amendedFrom', null, 'amendedTo', null, 'submittedAt', null, 'submittedBy', null, 'cancelledAt', null,
      'cancelledBy', null, 'cancelReason', null, 'createdAt', null, 'updatedAt', null);
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_lifecycle_document"(text, text) from public, anon;
grant execute on function "better_supabase"."get_lifecycle_document"(text, text) to authenticated, service_role;

-- Documents with a lifecycle row, latest first. filters is { documentType,
-- docstatus, amendedFrom (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_lifecycle_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_lifecycle_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_lifecycle_documents.tenant, 'document_lifecycle.read'), false)) then
    raise exception 'not allowed to read the document lifecycle' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('documentType', 'docstatus') then
      raise exception 'facet is one of documentType, docstatus' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'documentType' then (x."document_type")::text when 'docstatus' then (x."docstatus"::text)::text end) as v
      from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_lifecycle_documents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_lifecycle_documents"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."lifecycle_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lifecycle_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lifecycle_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lifecycle_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."lifecycle_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.document-lifecycle.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."submit_document"(doc_type text, doc_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."submit_document"($1, $2) $$;
revoke execute on function "api"."submit_document"(text, text) from public, anon;
grant execute on function "api"."submit_document"(text, text) to authenticated, service_role;

create or replace function "api"."cancel_document"(doc_type text, doc_id text, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."cancel_document"($1, $2, $3) $$;
revoke execute on function "api"."cancel_document"(text, text, text) from public, anon;
grant execute on function "api"."cancel_document"(text, text, text) to authenticated, service_role;

create or replace function "api"."amend_document"(doc_type text, doc_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."amend_document"($1, $2) $$;
revoke execute on function "api"."amend_document"(text, text) from public, anon;
grant execute on function "api"."amend_document"(text, text) to authenticated, service_role;

create or replace function "api"."get_lifecycle_document"(doc_type text, doc_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_lifecycle_document"($1, $2) $$;
revoke execute on function "api"."get_lifecycle_document"(text, text) from public, anon;
grant execute on function "api"."get_lifecycle_document"(text, text) to authenticated, service_role;

create or replace function "api"."list_lifecycle_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_lifecycle_documents"($1, $2) $$;
revoke execute on function "api"."list_lifecycle_documents"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_lifecycle_documents"(uuid, jsonb) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block-data document-lifecycle
-- @bsb-hash sha256:2eeade303bebf86fdc2494cf6d729e6c576f399e0180286de0c28af1373d370f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-lifecycle', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block document-lifecycle@1 managed
-- @bsb-hash sha256:af4442d15713788a7f4065f475096ca86242954630b96681046b6225f2c52bc9
-- Submit, cancel and amend for any record type: a submitted record is read-only for every role, a cancelled record is final, and an amended copy is a new draft linked to the original and named with -1, -2 after it. Invoices, quotes, timesheets and payroll runs have presets; app tables name their own frozen columns.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Document lifecycle: submit, cancel and amend for any record type listed in
-- blocks.document-lifecycle.on. A submitted record is read-only for every
-- role, a cancelled one is final, and an amended copy is a new draft linked
-- to the original and named <original>-1, -2 and so on.

-- One row per record that has left draft: submitted (1), cancelled (2), or a
-- draft made by amend (0) that remembers the document it amends. A record
-- with no row is a draft. The row, not the record's own table, holds the
-- lifecycle, so an invoice, a quote or an app table can follow it unchanged.
-- better_supabase.lifecycle_documents is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."lifecycle_documents" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."lifecycle_documents" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."lifecycle_documents" add column if not exists "document_type" text constraint bsb_lifecycle_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."lifecycle_documents" add column if not exists "document_id" text constraint bsb_lifecycle_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200);
alter table "better_supabase"."lifecycle_documents" add column if not exists "docstatus" smallint not null default 0 constraint bsb_lifecycle_documents_docstatus_check check ("docstatus" in (0, 1, 2));
alter table "better_supabase"."lifecycle_documents" add column if not exists "name" text constraint bsb_lifecycle_documents_name_check check ("name" is null or length("name") >= 1 and length("name") <= 400);
alter table "better_supabase"."lifecycle_documents" add column if not exists "root_name" text;
alter table "better_supabase"."lifecycle_documents" add column if not exists "amendment" integer not null default 0 constraint bsb_lifecycle_documents_amendment_check check ("amendment" >= 0);
alter table "better_supabase"."lifecycle_documents" add column if not exists "amended_from" uuid references "better_supabase"."lifecycle_documents" ("id") on delete restrict;
alter table "better_supabase"."lifecycle_documents" add column if not exists "submitted_at" timestamptz;
alter table "better_supabase"."lifecycle_documents" add column if not exists "submitted_by" uuid;
alter table "better_supabase"."lifecycle_documents" add column if not exists "cancelled_at" timestamptz;
alter table "better_supabase"."lifecycle_documents" add column if not exists "cancelled_by" uuid;
alter table "better_supabase"."lifecycle_documents" add column if not exists "cancel_reason" text constraint bsb_lifecycle_documents_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000);
alter table "better_supabase"."lifecycle_documents" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."lifecycle_documents" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "lifecycle_documents_id_idx" on "better_supabase"."lifecycle_documents" ("id");
create unique index if not exists "bsb_lifecycle_documents_document_key" on "better_supabase"."lifecycle_documents" ("document_type", "document_id");
create index if not exists "lifecycle_documents_tenant_idx" on "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "docstatus");
-- A cancelled document is amended once at a time: only one live amendment.
create unique index if not exists "lifecycle_documents_amendment_idx" on "better_supabase"."lifecycle_documents" ("amended_from") where "amended_from" is not null and "docstatus" <> 2;
alter table "better_supabase"."lifecycle_documents" enable row level security;
grant select on "better_supabase"."lifecycle_documents" to authenticated;
grant all on "better_supabase"."lifecycle_documents" to service_role;
create policy bsb_lifecycle_documents_select on "better_supabase"."lifecycle_documents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))));

-- The record types under the lifecycle and how to reach their rows. The
-- bodies are rendered from blocks.document-lifecycle.on, so a call with any
-- other type fails before it reads a table.
create or replace function "better_supabase"."lifecycle_host"(doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_host jsonb;
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."lifecycle_host"(text, text) from public, anon, authenticated;

create or replace function "better_supabase"."lifecycle_settings"(doc_type text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."lifecycle_settings"(text) from public, anon, authenticated;

-- Row trigger of a table under the lifecycle: after submit the row can't be
-- deleted and only the allowed columns change (or, in freeze mode, every
-- column but the frozen ones). It runs for every role, the owner included.
-- Arguments: type, id column, mode, a json list of columns.
create or replace function "better_supabase"."lifecycle_guard"()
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
  select x."docstatus" into v_status from "better_supabase"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = v_old ->> tg_argv[1];
  if v_status is null or v_status = 0 then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'a submitted or cancelled document can''t be deleted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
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
    raise exception 'a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."lifecycle_guard"() from public, anon, authenticated;

-- Row trigger of a child table (lines): its rows follow the parent, which is
-- locked after submit. Arguments: type, parent key column.
create or replace function "better_supabase"."lifecycle_child_guard"()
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
    select 1 from "better_supabase"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = any (v_parent) and x."docstatus" in (1, 2)
  ) then
    raise exception 'the lines of a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."lifecycle_child_guard"() from public, anon, authenticated;

-- Submits a draft: from now on it is read-only. A draft made by amend keeps
-- its name and its link to the original.
create or replace function "better_supabase"."submit_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
  v_name text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(submit_document.doc_type, submit_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(submit_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.submit'), false)) then
    raise exception 'not allowed to submit documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = submit_document.doc_type and x."document_id" = submit_document.doc_id for update;
  if found and v_row."docstatus" = 1 then
    raise exception 'this document is already submitted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_SUBMITTED';
  end if;
  if found and v_row."docstatus" = 2 then
    raise exception 'a cancelled document can''t be submitted: amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_CANCELLED';
  end if;
  if found then
    update "better_supabase"."lifecycle_documents" x set "docstatus" = 1, "submitted_at" = now(), "submitted_by" = auth.uid(), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  else
    v_name := coalesce(nullif(v_host ->> (v_settings ->> 'name'), ''), submit_document.doc_id);
    insert into "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "document_id", "docstatus", "name", "root_name", "submitted_at", "submitted_by")
      values (v_tenant, submit_document.doc_type, submit_document.doc_id, 1, v_name, v_name, now(), auth.uid())
      returning * into v_row;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."submit_document"(text, text) from public, anon;
grant execute on function "better_supabase"."submit_document"(text, text) to authenticated, service_role;

-- Cancels a submitted document: submitted to cancelled and nothing else. It
-- fails while a live document was copied from it, and returns what it had
-- consumed on its own sources.
create or replace function "better_supabase"."cancel_document"(doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(cancel_document.doc_type, cancel_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(cancel_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.cancel'), false)) then
    raise exception 'not allowed to cancel documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = cancel_document.doc_type and x."document_id" = cancel_document.doc_id for update;
  if not found or v_row."docstatus" <> 1 then
    raise exception 'only a submitted document can be cancelled' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_SUBMITTED';
  end if;
  update "better_supabase"."lifecycle_documents" x set "docstatus" = 2, "cancelled_at" = now(), "cancelled_by" = auth.uid(),
      "cancel_reason" = nullif(trim(cancel_document.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_document"(text, text, text) from public, anon;
grant execute on function "better_supabase"."cancel_document"(text, text, text) to authenticated, service_role;

-- Amends a cancelled document: a new draft that copies it, named after the
-- original with -1, -2 and so on, and linked to the cancelled one.
create or replace function "better_supabase"."amend_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_source "better_supabase"."lifecycle_documents"%rowtype;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
  v_copy jsonb;
  v_name text;
  v_new_id text;
  v_columns text;
  v_child jsonb;
  v_child_row jsonb;
  v_key text;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(amend_document.doc_type, amend_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(amend_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.amend'), false)) then
    raise exception 'not allowed to amend documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_source from "better_supabase"."lifecycle_documents" x
    where x."document_type" = amend_document.doc_type and x."document_id" = amend_document.doc_id for update;
  if not found or v_source."docstatus" <> 2 then
    raise exception 'only a cancelled document can be amended' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_CANCELLED';
  end if;
  if exists (select 1 from "better_supabase"."lifecycle_documents" x where x."amended_from" = v_source."id" and x."docstatus" <> 2) then
    raise exception 'this document already has a live amendment' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_AMENDED';
  end if;
  v_name := coalesce(v_source."root_name", v_source."name", v_source."document_id") || '-' || (v_source."amendment" + 1)::text;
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
  insert into "better_supabase"."lifecycle_documents" ("tenant_id", "document_type", "document_id", "docstatus", "name", "root_name", "amendment", "amended_from")
    values (v_tenant, amend_document.doc_type, v_new_id, 0, v_name, coalesce(v_source."root_name", v_source."name"), v_source."amendment" + 1, v_source."id")
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."amend_document"(text, text) from public, anon;
grant execute on function "better_supabase"."amend_document"(text, text) to authenticated, service_role;

-- The lifecycle state of one document. A record with no row is a draft.
create or replace function "better_supabase"."get_lifecycle_document"(doc_type text, doc_id text)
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
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
begin
  v_host := "better_supabase"."lifecycle_host"(get_lifecycle_document.doc_type, get_lifecycle_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(get_lifecycle_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = get_lifecycle_document.doc_type and x."document_id" = get_lifecycle_document.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', v_tenant, 'documentType', get_lifecycle_document.doc_type,
      'documentId', get_lifecycle_document.doc_id, 'docstatus', 0, 'name', null, 'rootName', null, 'amendment', 0,
      'amendedFrom', null, 'amendedTo', null, 'submittedAt', null, 'submittedBy', null, 'cancelledAt', null,
      'cancelledBy', null, 'cancelReason', null, 'createdAt', null, 'updatedAt', null);
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_lifecycle_document"(text, text) from public, anon;
grant execute on function "better_supabase"."get_lifecycle_document"(text, text) to authenticated, service_role;

-- Documents with a lifecycle row, latest first. filters is { documentType,
-- docstatus, amendedFrom (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_lifecycle_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_lifecycle_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_lifecycle_documents.tenant, 'document_lifecycle.read'), false)) then
    raise exception 'not allowed to read the document lifecycle' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('documentType', 'docstatus') then
      raise exception 'facet is one of documentType, docstatus' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'documentType' then (x."document_type")::text when 'docstatus' then (x."docstatus"::text)::text end) as v
      from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lifecycle_documents" x
      where x."tenant_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_lifecycle_documents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_lifecycle_documents"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."lifecycle_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lifecycle_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lifecycle_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lifecycle_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."lifecycle_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block-data document-lifecycle
-- @bsb-hash sha256:2eeade303bebf86fdc2494cf6d729e6c576f399e0180286de0c28af1373d370f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-lifecycle', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block document-lifecycle@1 managed
-- @bsb-hash sha256:faa9356c790e275267997c3f93095480e69d54c293f860235c0a300be2e3c6d3
-- Submit, cancel and amend for any record type: a submitted record is read-only for every role, a cancelled record is final, and an amended copy is a new draft linked to the original and named with -1, -2 after it. Invoices, quotes, timesheets and payroll runs have presets; app tables name their own frozen columns.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Document lifecycle: submit, cancel and amend for any record type listed in
-- blocks.document-lifecycle.on. A submitted record is read-only for every
-- role, a cancelled one is final, and an amended copy is a new draft linked
-- to the original and named <original>-1, -2 and so on.

-- One row per record that has left draft: submitted (1), cancelled (2), or a
-- draft made by amend (0) that remembers the document it amends. A record
-- with no row is a draft. The row, not the record's own table, holds the
-- lifecycle, so an invoice, a quote or an app table can follow it unchanged.
create table "better_supabase"."lifecycle_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "document_type" text not null constraint bsb_lifecycle_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_lifecycle_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "docstatus" smallint not null default 0 constraint bsb_lifecycle_documents_docstatus_check check ("docstatus" in (0, 1, 2)),
  -- The record's number when submitted, or the original's with -1, -2 and so on.
  "name" text constraint bsb_lifecycle_documents_name_check check ("name" is null or length("name") >= 1 and length("name") <= 400),
  "root_name" text,
  "amendment" integer not null default 0 constraint bsb_lifecycle_documents_amendment_check check ("amendment" >= 0),
  "amended_from" uuid references "better_supabase"."lifecycle_documents" ("id") on delete restrict,
  "submitted_at" timestamptz,
  "submitted_by" uuid,
  "cancelled_at" timestamptz,
  "cancelled_by" uuid,
  "cancel_reason" text constraint bsb_lifecycle_documents_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("document_type", "document_id")
);
create index "lifecycle_documents_tenant_idx" on "better_supabase"."lifecycle_documents" ("org_id", "document_type", "docstatus");
-- A cancelled document is amended once at a time: only one live amendment.
create unique index "lifecycle_documents_amendment_idx" on "better_supabase"."lifecycle_documents" ("amended_from") where "amended_from" is not null and "docstatus" <> 2;
alter table "better_supabase"."lifecycle_documents" enable row level security;
revoke all on "better_supabase"."lifecycle_documents" from public, anon, authenticated;
grant select on "better_supabase"."lifecycle_documents" to authenticated;
grant all on "better_supabase"."lifecycle_documents" to service_role;
create policy bsb_lifecycle_documents_read on "better_supabase"."lifecycle_documents"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))));

-- The record types under the lifecycle and how to reach their rows. The
-- bodies are rendered from blocks.document-lifecycle.on, so a call with any
-- other type fails before it reads a table.
create or replace function "better_supabase"."lifecycle_host"(doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_host jsonb;
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."lifecycle_host"(text, text) from public, anon, authenticated;

create or replace function "better_supabase"."lifecycle_settings"(doc_type text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
begin

  raise exception 'this record type is not under the document lifecycle' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."lifecycle_settings"(text) from public, anon, authenticated;

-- Row trigger of a table under the lifecycle: after submit the row can't be
-- deleted and only the allowed columns change (or, in freeze mode, every
-- column but the frozen ones). It runs for every role, the owner included.
-- Arguments: type, id column, mode, a json list of columns.
create or replace function "better_supabase"."lifecycle_guard"()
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
  select x."docstatus" into v_status from "better_supabase"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = v_old ->> tg_argv[1];
  if v_status is null or v_status = 0 then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'a submitted or cancelled document can''t be deleted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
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
    raise exception 'a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."lifecycle_guard"() from public, anon, authenticated;

-- Row trigger of a child table (lines): its rows follow the parent, which is
-- locked after submit. Arguments: type, parent key column.
create or replace function "better_supabase"."lifecycle_child_guard"()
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
    select 1 from "better_supabase"."lifecycle_documents" x
    where x."document_type" = tg_argv[0] and x."document_id" = any (v_parent) and x."docstatus" in (1, 2)
  ) then
    raise exception 'the lines of a submitted or cancelled document can''t be changed: cancel it and amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_LOCKED';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."lifecycle_child_guard"() from public, anon, authenticated;

-- Submits a draft: from now on it is read-only. A draft made by amend keeps
-- its name and its link to the original.
create or replace function "better_supabase"."submit_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
  v_name text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(submit_document.doc_type, submit_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(submit_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.submit'), false)) then
    raise exception 'not allowed to submit documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = submit_document.doc_type and x."document_id" = submit_document.doc_id for update;
  if found and v_row."docstatus" = 1 then
    raise exception 'this document is already submitted' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_SUBMITTED';
  end if;
  if found and v_row."docstatus" = 2 then
    raise exception 'a cancelled document can''t be submitted: amend it' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_CANCELLED';
  end if;
  if found then
    update "better_supabase"."lifecycle_documents" x set "docstatus" = 1, "submitted_at" = now(), "submitted_by" = auth.uid(), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  else
    v_name := coalesce(nullif(v_host ->> (v_settings ->> 'name'), ''), submit_document.doc_id);
    insert into "better_supabase"."lifecycle_documents" ("org_id", "document_type", "document_id", "docstatus", "name", "root_name", "submitted_at", "submitted_by")
      values (v_tenant, submit_document.doc_type, submit_document.doc_id, 1, v_name, v_name, now(), auth.uid())
      returning * into v_row;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."submit_document"(text, text) from public, anon;
grant execute on function "better_supabase"."submit_document"(text, text) to authenticated, service_role;

-- Cancels a submitted document: submitted to cancelled and nothing else. It
-- fails while a live document was copied from it, and returns what it had
-- consumed on its own sources.
create or replace function "better_supabase"."cancel_document"(doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(cancel_document.doc_type, cancel_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(cancel_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.cancel'), false)) then
    raise exception 'not allowed to cancel documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = cancel_document.doc_type and x."document_id" = cancel_document.doc_id for update;
  if not found or v_row."docstatus" <> 1 then
    raise exception 'only a submitted document can be cancelled' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_SUBMITTED';
  end if;
  update "better_supabase"."lifecycle_documents" x set "docstatus" = 2, "cancelled_at" = now(), "cancelled_by" = auth.uid(),
      "cancel_reason" = nullif(trim(cancel_document.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_document"(text, text, text) from public, anon;
grant execute on function "better_supabase"."cancel_document"(text, text, text) to authenticated, service_role;

-- Amends a cancelled document: a new draft that copies it, named after the
-- original with -1, -2 and so on, and linked to the cancelled one.
create or replace function "better_supabase"."amend_document"(doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_host jsonb;
  v_settings jsonb;
  v_tenant uuid;
  v_source "better_supabase"."lifecycle_documents"%rowtype;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
  v_copy jsonb;
  v_name text;
  v_new_id text;
  v_columns text;
  v_child jsonb;
  v_child_row jsonb;
  v_key text;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_host := "better_supabase"."lifecycle_host"(amend_document.doc_type, amend_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(amend_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.amend'), false)) then
    raise exception 'not allowed to amend documents' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  select * into v_source from "better_supabase"."lifecycle_documents" x
    where x."document_type" = amend_document.doc_type and x."document_id" = amend_document.doc_id for update;
  if not found or v_source."docstatus" <> 2 then
    raise exception 'only a cancelled document can be amended' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_NOT_CANCELLED';
  end if;
  if exists (select 1 from "better_supabase"."lifecycle_documents" x where x."amended_from" = v_source."id" and x."docstatus" <> 2) then
    raise exception 'this document already has a live amendment' using errcode = 'PT409', hint = 'DOCUMENT_LIFECYCLE_AMENDED';
  end if;
  v_name := coalesce(v_source."root_name", v_source."name", v_source."document_id") || '-' || (v_source."amendment" + 1)::text;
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
  insert into "better_supabase"."lifecycle_documents" ("org_id", "document_type", "document_id", "docstatus", "name", "root_name", "amendment", "amended_from")
    values (v_tenant, amend_document.doc_type, v_new_id, 0, v_name, coalesce(v_source."root_name", v_source."name"), v_source."amendment" + 1, v_source."id")
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."amend_document"(text, text) from public, anon;
grant execute on function "better_supabase"."amend_document"(text, text) to authenticated, service_role;

-- The lifecycle state of one document. A record with no row is a draft.
create or replace function "better_supabase"."get_lifecycle_document"(doc_type text, doc_id text)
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
  v_tenant uuid;
  v_row "better_supabase"."lifecycle_documents"%rowtype;
begin
  v_host := "better_supabase"."lifecycle_host"(get_lifecycle_document.doc_type, get_lifecycle_document.doc_id);
  if v_host is null then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  v_settings := "better_supabase"."lifecycle_settings"(get_lifecycle_document.doc_type);
  v_tenant := (v_host ->> (v_settings ->> 'tenant'))::uuid;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'document_lifecycle.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LIFECYCLE_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."lifecycle_documents" x
    where x."document_type" = get_lifecycle_document.doc_type and x."document_id" = get_lifecycle_document.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', v_tenant, 'documentType', get_lifecycle_document.doc_type,
      'documentId', get_lifecycle_document.doc_id, 'docstatus', 0, 'name', null, 'rootName', null, 'amendment', 0,
      'amendedFrom', null, 'amendedTo', null, 'submittedAt', null, 'submittedBy', null, 'cancelledAt', null,
      'cancelledBy', null, 'cancelReason', null, 'createdAt', null, 'updatedAt', null);
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'docstatus', v_row."docstatus", 'name', v_row."name", 'rootName', v_row."root_name", 'amendment', v_row."amendment",
      'amendedFrom', v_row."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = v_row."id" and y."docstatus" <> 2),
      'submittedAt', v_row."submitted_at", 'submittedBy', v_row."submitted_by",
      'cancelledAt', v_row."cancelled_at", 'cancelledBy', v_row."cancelled_by", 'cancelReason', v_row."cancel_reason",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_lifecycle_document"(text, text) from public, anon;
grant execute on function "better_supabase"."get_lifecycle_document"(text, text) to authenticated, service_role;

-- Documents with a lifecycle row, latest first. filters is { documentType,
-- docstatus, amendedFrom (each a value or a list), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_lifecycle_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_lifecycle_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_lifecycle_documents.tenant, 'document_lifecycle.read'), false)) then
    raise exception 'not allowed to read the document lifecycle' using errcode = '42501', hint = 'DOCUMENT_LIFECYCLE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('documentType', 'docstatus') then
      raise exception 'facet is one of documentType, docstatus' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'documentType' then (x."document_type")::text when 'docstatus' then (x."docstatus"::text)::text end) as v
      from "better_supabase"."lifecycle_documents" x
      where x."org_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lifecycle_documents" x
      where x."org_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."org_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."org_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."org_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LIFECYCLE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'documentType', x."document_type", 'documentId', x."document_id",
      'docstatus', x."docstatus", 'name', x."name", 'rootName', x."root_name", 'amendment', x."amendment",
      'amendedFrom', x."amended_from",
      'amendedTo', (select y."id" from "better_supabase"."lifecycle_documents" y where y."amended_from" = x."id" and y."docstatus" <> 2),
      'submittedAt', x."submitted_at", 'submittedBy', x."submitted_by",
      'cancelledAt', x."cancelled_at", 'cancelledBy', x."cancelled_by", 'cancelReason', x."cancel_reason",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."lifecycle_documents" x
      where x."org_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."lifecycle_documents" x
      where x."org_id" = list_lifecycle_documents.tenant
        and (
      not (
        v_filters -> 'documentType' is not null
        and jsonb_typeof(v_filters -> 'documentType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'documentType') = 'array'
          and jsonb_array_length(v_filters -> 'documentType') = 0
        )
      )
      or (x."document_type")::text = any((case
        when jsonb_typeof(v_filters -> 'documentType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'documentType'))
        else array[v_filters ->> 'documentType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'docstatus' is not null
        and jsonb_typeof(v_filters -> 'docstatus') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'docstatus') = 'array'
          and jsonb_array_length(v_filters -> 'docstatus') = 0
        )
      )
      or x."docstatus"::text = any((case
        when jsonb_typeof(v_filters -> 'docstatus') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'docstatus'))
        else array[v_filters ->> 'docstatus']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'amendedFrom' is not null
        and jsonb_typeof(v_filters -> 'amendedFrom') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'amendedFrom') = 'array'
          and jsonb_array_length(v_filters -> 'amendedFrom') = 0
        )
      )
      or x."amended_from" = any((case
        when jsonb_typeof(v_filters -> 'amendedFrom') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'amendedFrom'))
        else array[v_filters ->> 'amendedFrom']
      end)::uuid[])
    )
        and (v_search is null or coalesce(x."name", x."document_id") ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_lifecycle_documents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_lifecycle_documents"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."lifecycle_documents" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('document_lifecycle.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."lifecycle_documents" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."lifecycle_documents" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."lifecycle_documents" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."lifecycle_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_193_document_lifecycle.sql
-- better-supabase module: document-lifecycle
-- @bsb-block-data document-lifecycle
-- @bsb-hash sha256:2eeade303bebf86fdc2494cf6d729e6c576f399e0180286de0c28af1373d370f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-lifecycle', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
