-- ==== alone: schema supabase/schemas/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block print-formats@1 managed
-- @bsb-hash sha256:18457464d809b84f6ccb05cb2bf463b634734b800007ba8d2e3134d752b32d89
-- Letterheads per legal entity, print formats per document type, entity and locale with paper, margins and CSS, and a record of every PDF that was made with the format and letterhead as they were, so editing a letterhead never changes a document that was already issued.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Print formats: a letterhead per legal entity, a format per document type,
-- entity and locale, and the record of every PDF that was made, with the
-- letterhead and format as they were.

-- The letterhead of a legal entity (null for the organization): the sender,
-- registration and tax numbers, bank details and footer that print on every
-- document, and the path of the logo in storage.
create table "better_supabase"."letterheads" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "legal_entity_id" uuid,
  "name" text not null default 'default' constraint bsb_letterheads_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$'),
  "logo_path" text constraint bsb_letterheads_logo_path_check check ("logo_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'),
  "sender_name" text constraint bsb_letterheads_sender_name_check check (length("sender_name") <= 200),
  "address" text constraint bsb_letterheads_address_check check (length("address") <= 1000),
  "registration" text constraint bsb_letterheads_registration_check check (length("registration") <= 200),
  "tax_id" text constraint bsb_letterheads_tax_id_check check (length("tax_id") <= 100),
  "bank" text constraint bsb_letterheads_bank_check check (length("bank") <= 500),
  "footer" text constraint bsb_letterheads_footer_check check (length("footer") <= 2000),
  "version" integer not null default 1 constraint bsb_letterheads_version_check check ("version" >= 1),
  "active" boolean not null default true,
  "created_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete restrict
);
create unique index "letterheads_slot_idx" on "better_supabase"."letterheads" ("tenant_id", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid));
create index "letterheads_entity_idx" on "better_supabase"."letterheads" ("tenant_id", "legal_entity_id") where "legal_entity_id" is not null;
create index "letterheads_created_by_idx" on "better_supabase"."letterheads" ("created_by") where "created_by" is not null;
alter table "better_supabase"."letterheads" enable row level security;
revoke all on "better_supabase"."letterheads" from public, anon, authenticated;
grant select on "better_supabase"."letterheads" to authenticated;
grant all on "better_supabase"."letterheads" to service_role;
create policy bsb_letterheads_read on "better_supabase"."letterheads"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- How a document type prints for a legal entity (null for the organization)
-- and a locale (null for any): the letterhead, the paper, the margins in
-- millimetres and extra CSS.
create table "better_supabase"."print_formats" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "legal_entity_id" uuid,
  "document_type" text not null constraint bsb_print_formats_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "locale" text constraint bsb_print_formats_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  "name" text not null default 'default' constraint bsb_print_formats_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$'),
  "letterhead_id" uuid references "better_supabase"."letterheads" ("id") on delete restrict,
  "paper" text not null default 'A4' constraint bsb_print_formats_paper_check check ("paper" in ('A4', 'A5', 'Letter', 'Legal')),
  "orientation" text not null default 'portrait' constraint bsb_print_formats_orientation_check check ("orientation" in ('portrait', 'landscape')),
  "margins" jsonb not null default '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb constraint bsb_print_formats_margins_check check (jsonb_typeof("margins") = 'object'),
  "css" text constraint bsb_print_formats_css_check check (length("css") <= 20000),
  "version" integer not null default 1 constraint bsb_print_formats_version_check check ("version" >= 1),
  "active" boolean not null default true,
  "created_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete restrict
);
create unique index "print_formats_slot_idx" on "better_supabase"."print_formats" ("tenant_id", "document_type", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid), coalesce("locale", ''));
create index "print_formats_letterhead_idx" on "better_supabase"."print_formats" ("letterhead_id") where "letterhead_id" is not null;
create index "print_formats_entity_idx" on "better_supabase"."print_formats" ("tenant_id", "legal_entity_id") where "legal_entity_id" is not null;
create index "print_formats_created_by_idx" on "better_supabase"."print_formats" ("created_by") where "created_by" is not null;
alter table "better_supabase"."print_formats" enable row level security;
revoke all on "better_supabase"."print_formats" from public, anon, authenticated;
grant select on "better_supabase"."print_formats" to authenticated;
grant all on "better_supabase"."print_formats" to service_role;
create policy bsb_print_formats_read on "better_supabase"."print_formats"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- A PDF that was made: the format and letterhead as they were (copies, so a
-- later edit leaves them alone), the SHA-256 of the HTML and of the PDF, and
-- the path of the file in storage. Rows never change.
create table "better_supabase"."printed_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_printed_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_printed_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "legal_entity_id" uuid,
  "locale" text constraint bsb_printed_documents_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  "format_id" uuid,
  "format_version" integer not null,
  "format" jsonb not null constraint bsb_printed_documents_format_check check (jsonb_typeof("format") = 'object'),
  "letterhead" jsonb constraint bsb_printed_documents_letterhead_check check ("letterhead" is null or jsonb_typeof("letterhead") = 'object'),
  "html_hash" text not null constraint bsb_printed_documents_html_hash_check check ("html_hash" ~ '^[0-9a-f]{64}$'),
  "pdf_hash" text not null constraint bsb_printed_documents_pdf_hash_check check ("pdf_hash" ~ '^[0-9a-f]{64}$'),
  "pdf_path" text constraint bsb_printed_documents_pdf_path_check check ("pdf_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'),
  "byte_size" bigint constraint bsb_printed_documents_byte_size_check check ("byte_size" is null or "byte_size" >= 0),
  "renderer" text constraint bsb_printed_documents_renderer_check check (length("renderer") <= 100),
  "printed_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "printed_at" timestamptz not null default now()
);
create index "printed_documents_document_idx" on "better_supabase"."printed_documents" ("tenant_id", "document_type", "document_id", "printed_at" desc);
create index "printed_documents_printed_by_idx" on "better_supabase"."printed_documents" ("printed_by") where "printed_by" is not null;
alter table "better_supabase"."printed_documents" enable row level security;
revoke all on "better_supabase"."printed_documents" from public, anon, authenticated;
grant select on "better_supabase"."printed_documents" to authenticated;
grant all on "better_supabase"."printed_documents" to service_role;
create policy bsb_printed_documents_read on "better_supabase"."printed_documents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- Saves the letterhead of a legal entity (null for the organization) under a
-- name. Changing any field raises the version; saving the same content again
-- returns the row as it is. fields: { logoPath, senderName, address,
-- registration, taxId, bank, footer, active, expectedVersion }. expectedVersion
-- is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "better_supabase"."upsert_letterhead"(tenant uuid, name text default 'default', legal_entity_id uuid default null, fields jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(upsert_letterhead.name), ''), 'default');
  v_fields jsonb := coalesce(upsert_letterhead.fields, '{}'::jsonb);
  v_row "better_supabase"."letterheads"%rowtype;
  v_new "better_supabase"."letterheads"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_letterhead.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('letterheads:' || upsert_letterhead.tenant::text, 0));
  select * into v_row from "better_supabase"."letterheads" x
    where x."tenant_id" = upsert_letterhead.tenant and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_letterhead.legal_entity_id;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the letterhead changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'logoPath' then v_new."logo_path" := nullif(v_fields ->> 'logoPath', ''); end if;
    if v_fields ? 'senderName' then v_new."sender_name" := nullif(v_fields ->> 'senderName', ''); end if;
    if v_fields ? 'address' then v_new."address" := nullif(v_fields ->> 'address', ''); end if;
    if v_fields ? 'registration' then v_new."registration" := nullif(v_fields ->> 'registration', ''); end if;
    if v_fields ? 'taxId' then v_new."tax_id" := nullif(v_fields ->> 'taxId', ''); end if;
    if v_fields ? 'bank' then v_new."bank" := nullif(v_fields ->> 'bank', ''); end if;
    if v_fields ? 'footer' then v_new."footer" := nullif(v_fields ->> 'footer', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "better_supabase"."letterheads" x set
      "logo_path" = v_new."logo_path", "sender_name" = v_new."sender_name", "address" = v_new."address",
      "registration" = v_new."registration", "tax_id" = v_new."tax_id", "bank" = v_new."bank",
      "footer" = v_new."footer", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."letterheads" ("tenant_id", "legal_entity_id", "name", "logo_path", "sender_name", "address", "registration", "tax_id", "bank", "footer", "active")
    values (upsert_letterhead.tenant, upsert_letterhead.legal_entity_id, v_name, nullif(v_fields ->> 'logoPath', ''), nullif(v_fields ->> 'senderName', ''),
      nullif(v_fields ->> 'address', ''), nullif(v_fields ->> 'registration', ''), nullif(v_fields ->> 'taxId', ''), nullif(v_fields ->> 'bank', ''),
      nullif(v_fields ->> 'footer', ''), coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_letterhead"(uuid, text, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_letterhead"(uuid, text, uuid, jsonb) to authenticated, service_role;

-- Saves the print format of a slot: a document type, a legal entity (null for
-- the organization), a locale (null for any) and a name. fields: {
-- letterheadId, paper, orientation, margins, css, active, expectedVersion }.
-- expectedVersion is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "better_supabase"."upsert_print_format"(tenant uuid, document_type text, fields jsonb default '{}', legal_entity_id uuid default null, locale text default null, name text default 'default')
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
  v_row "better_supabase"."print_formats"%rowtype;
  v_new "better_supabase"."print_formats"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_print_format.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('print_formats:' || upsert_print_format.tenant::text, 0));
  select * into v_row from "better_supabase"."print_formats" x
    where x."tenant_id" = upsert_print_format.tenant and x."document_type" = upsert_print_format.document_type and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_print_format.legal_entity_id
      and x."locale" is not distinct from v_locale;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the print format changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'letterheadId' then v_new."letterhead_id" := nullif(v_fields ->> 'letterheadId', '')::uuid; end if;
    if v_fields ? 'paper' then v_new."paper" := v_fields ->> 'paper'; end if;
    if v_fields ? 'orientation' then v_new."orientation" := v_fields ->> 'orientation'; end if;
    if v_fields ? 'margins' then v_new."margins" := v_fields -> 'margins'; end if;
    if v_fields ? 'css' then v_new."css" := nullif(v_fields ->> 'css', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "better_supabase"."print_formats" x set
      "letterhead_id" = v_new."letterhead_id", "paper" = v_new."paper", "orientation" = v_new."orientation",
      "margins" = v_new."margins", "css" = v_new."css", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."print_formats" ("tenant_id", "legal_entity_id", "document_type", "locale", "name", "letterhead_id", "paper", "orientation", "margins", "css", "active")
    values (upsert_print_format.tenant, upsert_print_format.legal_entity_id, upsert_print_format.document_type, v_locale, v_name,
      nullif(v_fields ->> 'letterheadId', '')::uuid, coalesce(v_fields ->> 'paper', 'A4'), coalesce(v_fields ->> 'orientation', 'portrait'),
      coalesce(v_fields -> 'margins', '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb), nullif(v_fields ->> 'css', ''),
      coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) to authenticated, service_role;

-- The letterheads of an organization, entity ones first.
create or replace function "better_supabase"."list_letterheads"(tenant uuid, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_letterheads.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'legalEntityId', x."legal_entity_id", 'name', x."name",
      'logoPath', x."logo_path", 'senderName', x."sender_name", 'address', x."address", 'registration', x."registration",
      'taxId', x."tax_id", 'bank', x."bank", 'footer', x."footer", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."legal_entity_id" nulls last, x."name")
    from "better_supabase"."letterheads" x
    where x."tenant_id" = list_letterheads.tenant
      and (list_letterheads.legal_entity_id is null or x."legal_entity_id" = list_letterheads.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_letterheads"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_letterheads"(uuid, uuid) to authenticated, service_role;

-- The print formats of an organization by document type, entity and locale.
create or replace function "better_supabase"."list_print_formats"(tenant uuid, document_type text default null, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_print_formats.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'legalEntityId', x."legal_entity_id", 'documentType', x."document_type",
      'locale', x."locale", 'name', x."name", 'letterheadId', x."letterhead_id", 'paper', x."paper", 'orientation', x."orientation",
      'margins', x."margins", 'css', x."css", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."document_type", x."name", x."legal_entity_id" nulls first, x."locale" nulls first)
    from "better_supabase"."print_formats" x
    where x."tenant_id" = list_print_formats.tenant
      and (list_print_formats.document_type is null or x."document_type" = list_print_formats.document_type)
      and (list_print_formats.legal_entity_id is null or x."legal_entity_id" = list_print_formats.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_print_formats"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."list_print_formats"(uuid, text, uuid) to authenticated, service_role;

-- The format a document prints with, and its letterhead. The entity's own
-- format beats the organization's, and inside each the exact locale beats a
-- format for any locale. The letterhead is the format's, else the entity's
-- 'default' one, else the organization's.
create or replace function "better_supabase"."resolve_print_format"(tenant uuid, document_type text, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(resolve_print_format.name), ''), 'default');
  v_format "better_supabase"."print_formats"%rowtype;
  v_head "better_supabase"."letterheads"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_print_format.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  select * into v_format from "better_supabase"."print_formats" x
    where x."tenant_id" = resolve_print_format.tenant and x."document_type" = resolve_print_format.document_type
      and x."name" = v_name and x."active"
      and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      and (x."locale" is null or x."locale" = resolve_print_format.locale)
    order by (x."legal_entity_id" is null), (x."locale" is null)
    limit 1;
  if not found then
    raise exception 'no print format for this document type' using errcode = 'P0002', hint = 'PRINT_FORMATS_FORMAT_NOT_FOUND';
  end if;
  if v_format."letterhead_id" is not null then
    select * into v_head from "better_supabase"."letterheads" x where x."id" = v_format."letterhead_id";
  else
    select * into v_head from "better_supabase"."letterheads" x
      where x."tenant_id" = resolve_print_format.tenant and x."name" = 'default' and x."active"
        and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      order by (x."legal_entity_id" is null)
      limit 1;
  end if;
  return jsonb_build_object('id', v_format."id", 'organizationId', v_format."tenant_id", 'legalEntityId', v_format."legal_entity_id", 'documentType', v_format."document_type",
      'locale', v_format."locale", 'name', v_format."name", 'letterheadId', v_format."letterhead_id", 'paper', v_format."paper", 'orientation', v_format."orientation",
      'margins', v_format."margins", 'css', v_format."css", 'version', v_format."version", 'active', v_format."active",
      'createdAt', v_format."created_at", 'updatedAt', v_format."updated_at") || jsonb_build_object('letterhead', case when v_head."id" is null then null else jsonb_build_object('id', v_head."id", 'organizationId', v_head."tenant_id", 'legalEntityId', v_head."legal_entity_id", 'name', v_head."name",
      'logoPath', v_head."logo_path", 'senderName', v_head."sender_name", 'address', v_head."address", 'registration', v_head."registration",
      'taxId', v_head."tax_id", 'bank', v_head."bank", 'footer', v_head."footer", 'version', v_head."version", 'active', v_head."active",
      'createdAt', v_head."created_at", 'updatedAt', v_head."updated_at") end);
end;
$$;
revoke execute on function "better_supabase"."resolve_print_format"(uuid, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_print_format"(uuid, text, uuid, text, text) to authenticated, service_role;

-- Records a PDF that was made: the format and letterhead as they were, the
-- hash of the HTML and of the PDF, and where the file is stored (a storage
-- path, never a URL). The row never changes, so a later edit of the letterhead
-- leaves it as issued.
create or replace function "better_supabase"."record_printed_document"(tenant uuid, document_type text, document_id text, html_hash text, pdf_hash text, pdf_path text default null, byte_size bigint default null, renderer text default null, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_resolved jsonb;
  v_row "better_supabase"."printed_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_printed_document.tenant, 'print_formats.print'), false)) then
    raise exception 'not allowed to print documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  v_resolved := "better_supabase"."resolve_print_format"(record_printed_document.tenant, record_printed_document.document_type, record_printed_document.legal_entity_id, record_printed_document.locale, record_printed_document.name);
  insert into "better_supabase"."printed_documents" ("tenant_id", "document_type", "document_id", "legal_entity_id", "locale", "format_id", "format_version", "format", "letterhead", "html_hash", "pdf_hash", "pdf_path", "byte_size", "renderer")
  values (record_printed_document.tenant, record_printed_document.document_type, record_printed_document.document_id, record_printed_document.legal_entity_id, record_printed_document.locale,
    (v_resolved ->> 'id')::uuid, (v_resolved ->> 'version')::integer, v_resolved - 'letterhead', v_resolved -> 'letterhead',
    record_printed_document.html_hash, record_printed_document.pdf_hash, nullif(record_printed_document.pdf_path, ''), record_printed_document.byte_size, nullif(record_printed_document.renderer, ''))
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'legalEntityId', v_row."legal_entity_id", 'locale', v_row."locale", 'formatId', v_row."format_id", 'formatVersion', v_row."format_version",
      'format', v_row."format", 'letterhead', v_row."letterhead", 'htmlHash', v_row."html_hash", 'pdfPath', v_row."pdf_path",
      'pdfHash', v_row."pdf_hash", 'byteSize', v_row."byte_size"::text, 'renderer', v_row."renderer",
      'printedBy', v_row."printed_by", 'printedAt', v_row."printed_at");
end;
$$;
revoke execute on function "better_supabase"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) to authenticated, service_role;

-- The PDFs made for a document, latest first. The first one is the issued
-- document: print it again from its own format and letterhead snapshots.
create or replace function "better_supabase"."list_printed_documents"(tenant uuid, document_type text default null, document_id text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_printed_documents.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read printed documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'documentType', y."document_type", 'documentId', y."document_id",
      'legalEntityId', y."legal_entity_id", 'locale', y."locale", 'formatId', y."format_id", 'formatVersion', y."format_version",
      'format', y."format", 'letterhead', y."letterhead", 'htmlHash', y."html_hash", 'pdfPath', y."pdf_path",
      'pdfHash', y."pdf_hash", 'byteSize', y."byte_size"::text, 'renderer', y."renderer",
      'printedBy', y."printed_by", 'printedAt', y."printed_at") order by y."printed_at" desc, y."id")
    from (
      select * from "better_supabase"."printed_documents" x
      where x."tenant_id" = list_printed_documents.tenant
        and (list_printed_documents.document_type is null or x."document_type" = list_printed_documents.document_type)
        and (list_printed_documents.document_id is null or x."document_id" = list_printed_documents.document_id)
      order by x."printed_at" desc, x."id"
      limit least(greatest(coalesce(list_printed_documents.max_rows, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_printed_documents"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_printed_documents"(uuid, text, text, integer) to authenticated, service_role;

-- Printed documents are append-only.
create or replace function "better_supabase"."printed_documents_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'printed documents never change: print the document again instead' using errcode = 'PT409', hint = 'PRINT_FORMATS_APPEND_ONLY';
end;
$$;
revoke execute on function "better_supabase"."printed_documents_guard"() from public, anon, authenticated;
create trigger "bsb_printed_documents_guard" before update or delete on "better_supabase"."printed_documents"
  for each row execute function "better_supabase"."printed_documents_guard"('tenant_id');

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."letterheads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."letterheads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."letterheads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."letterheads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."print_formats" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."print_formats" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."print_formats" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."print_formats" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."printed_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."printed_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."printed_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."printed_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."letterheads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."print_formats"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What print-formats declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_print_formats"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"print-formats","level":5,"operations":{"read":"print_formats.read","manage":"print_formats.manage","print":"print_formats.print"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_print_formats"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_print_formats"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block-data print-formats
-- @bsb-hash sha256:f3021263e4037a282814f5c507eb5d8b951c0c2a8e57d3a25ddd38e43b6813cb
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('print-formats', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block print-formats@1 managed
-- @bsb-hash sha256:0720fc54f931032f182a53f304d6e915d085eaa0a779b7ffc237dbd485b06054
-- Letterheads per legal entity, print formats per document type, entity and locale with paper, margins and CSS, and a record of every PDF that was made with the format and letterhead as they were, so editing a letterhead never changes a document that was already issued.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Print formats: a letterhead per legal entity, a format per document type,
-- entity and locale, and the record of every PDF that was made, with the
-- letterhead and format as they were.

-- The letterhead of a legal entity (null for the organization): the sender,
-- registration and tax numbers, bank details and footer that print on every
-- document, and the path of the logo in storage.
create table "better_supabase"."letterheads" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "legal_entity_id" uuid,
  "name" text not null default 'default' constraint bsb_letterheads_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$'),
  "logo_path" text constraint bsb_letterheads_logo_path_check check ("logo_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'),
  "sender_name" text constraint bsb_letterheads_sender_name_check check (length("sender_name") <= 200),
  "address" text constraint bsb_letterheads_address_check check (length("address") <= 1000),
  "registration" text constraint bsb_letterheads_registration_check check (length("registration") <= 200),
  "tax_id" text constraint bsb_letterheads_tax_id_check check (length("tax_id") <= 100),
  "bank" text constraint bsb_letterheads_bank_check check (length("bank") <= 500),
  "footer" text constraint bsb_letterheads_footer_check check (length("footer") <= 2000),
  "version" integer not null default 1 constraint bsb_letterheads_version_check check ("version" >= 1),
  "active" boolean not null default true,
  "created_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete restrict
);
create unique index "letterheads_slot_idx" on "better_supabase"."letterheads" ("tenant_id", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid));
create index "letterheads_entity_idx" on "better_supabase"."letterheads" ("tenant_id", "legal_entity_id") where "legal_entity_id" is not null;
create index "letterheads_created_by_idx" on "better_supabase"."letterheads" ("created_by") where "created_by" is not null;
alter table "better_supabase"."letterheads" enable row level security;
revoke all on "better_supabase"."letterheads" from public, anon, authenticated;
grant select on "better_supabase"."letterheads" to authenticated;
grant all on "better_supabase"."letterheads" to service_role;
create policy bsb_letterheads_read on "better_supabase"."letterheads"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- How a document type prints for a legal entity (null for the organization)
-- and a locale (null for any): the letterhead, the paper, the margins in
-- millimetres and extra CSS.
create table "better_supabase"."print_formats" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "legal_entity_id" uuid,
  "document_type" text not null constraint bsb_print_formats_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "locale" text constraint bsb_print_formats_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  "name" text not null default 'default' constraint bsb_print_formats_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$'),
  "letterhead_id" uuid references "better_supabase"."letterheads" ("id") on delete restrict,
  "paper" text not null default 'A4' constraint bsb_print_formats_paper_check check ("paper" in ('A4', 'A5', 'Letter', 'Legal')),
  "orientation" text not null default 'portrait' constraint bsb_print_formats_orientation_check check ("orientation" in ('portrait', 'landscape')),
  "margins" jsonb not null default '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb constraint bsb_print_formats_margins_check check (jsonb_typeof("margins") = 'object'),
  "css" text constraint bsb_print_formats_css_check check (length("css") <= 20000),
  "version" integer not null default 1 constraint bsb_print_formats_version_check check ("version" >= 1),
  "active" boolean not null default true,
  "created_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete restrict
);
create unique index "print_formats_slot_idx" on "better_supabase"."print_formats" ("tenant_id", "document_type", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid), coalesce("locale", ''));
create index "print_formats_letterhead_idx" on "better_supabase"."print_formats" ("letterhead_id") where "letterhead_id" is not null;
create index "print_formats_entity_idx" on "better_supabase"."print_formats" ("tenant_id", "legal_entity_id") where "legal_entity_id" is not null;
create index "print_formats_created_by_idx" on "better_supabase"."print_formats" ("created_by") where "created_by" is not null;
alter table "better_supabase"."print_formats" enable row level security;
revoke all on "better_supabase"."print_formats" from public, anon, authenticated;
grant select on "better_supabase"."print_formats" to authenticated;
grant all on "better_supabase"."print_formats" to service_role;
create policy bsb_print_formats_read on "better_supabase"."print_formats"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- A PDF that was made: the format and letterhead as they were (copies, so a
-- later edit leaves them alone), the SHA-256 of the HTML and of the PDF, and
-- the path of the file in storage. Rows never change.
create table "better_supabase"."printed_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_printed_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_printed_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "legal_entity_id" uuid,
  "locale" text constraint bsb_printed_documents_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  "format_id" uuid,
  "format_version" integer not null,
  "format" jsonb not null constraint bsb_printed_documents_format_check check (jsonb_typeof("format") = 'object'),
  "letterhead" jsonb constraint bsb_printed_documents_letterhead_check check ("letterhead" is null or jsonb_typeof("letterhead") = 'object'),
  "html_hash" text not null constraint bsb_printed_documents_html_hash_check check ("html_hash" ~ '^[0-9a-f]{64}$'),
  "pdf_hash" text not null constraint bsb_printed_documents_pdf_hash_check check ("pdf_hash" ~ '^[0-9a-f]{64}$'),
  "pdf_path" text constraint bsb_printed_documents_pdf_path_check check ("pdf_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'),
  "byte_size" bigint constraint bsb_printed_documents_byte_size_check check ("byte_size" is null or "byte_size" >= 0),
  "renderer" text constraint bsb_printed_documents_renderer_check check (length("renderer") <= 100),
  "printed_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "printed_at" timestamptz not null default now()
);
create index "printed_documents_document_idx" on "better_supabase"."printed_documents" ("tenant_id", "document_type", "document_id", "printed_at" desc);
create index "printed_documents_printed_by_idx" on "better_supabase"."printed_documents" ("printed_by") where "printed_by" is not null;
alter table "better_supabase"."printed_documents" enable row level security;
revoke all on "better_supabase"."printed_documents" from public, anon, authenticated;
grant select on "better_supabase"."printed_documents" to authenticated;
grant all on "better_supabase"."printed_documents" to service_role;
create policy bsb_printed_documents_read on "better_supabase"."printed_documents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- Saves the letterhead of a legal entity (null for the organization) under a
-- name. Changing any field raises the version; saving the same content again
-- returns the row as it is. fields: { logoPath, senderName, address,
-- registration, taxId, bank, footer, active, expectedVersion }. expectedVersion
-- is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "better_supabase"."upsert_letterhead"(tenant uuid, name text default 'default', legal_entity_id uuid default null, fields jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(upsert_letterhead.name), ''), 'default');
  v_fields jsonb := coalesce(upsert_letterhead.fields, '{}'::jsonb);
  v_row "better_supabase"."letterheads"%rowtype;
  v_new "better_supabase"."letterheads"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_letterhead.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('letterheads:' || upsert_letterhead.tenant::text, 0));
  select * into v_row from "better_supabase"."letterheads" x
    where x."tenant_id" = upsert_letterhead.tenant and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_letterhead.legal_entity_id;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the letterhead changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'logoPath' then v_new."logo_path" := nullif(v_fields ->> 'logoPath', ''); end if;
    if v_fields ? 'senderName' then v_new."sender_name" := nullif(v_fields ->> 'senderName', ''); end if;
    if v_fields ? 'address' then v_new."address" := nullif(v_fields ->> 'address', ''); end if;
    if v_fields ? 'registration' then v_new."registration" := nullif(v_fields ->> 'registration', ''); end if;
    if v_fields ? 'taxId' then v_new."tax_id" := nullif(v_fields ->> 'taxId', ''); end if;
    if v_fields ? 'bank' then v_new."bank" := nullif(v_fields ->> 'bank', ''); end if;
    if v_fields ? 'footer' then v_new."footer" := nullif(v_fields ->> 'footer', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "better_supabase"."letterheads" x set
      "logo_path" = v_new."logo_path", "sender_name" = v_new."sender_name", "address" = v_new."address",
      "registration" = v_new."registration", "tax_id" = v_new."tax_id", "bank" = v_new."bank",
      "footer" = v_new."footer", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    perform "better_supabase".emit_event('letterhead.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name", 'version', v_row."version"), 'letterheads/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/print-formats');
  perform better_supabase.audit_event(
    event_type => 'letterhead.updated',
    category => 'data',
    target_type => 'letterhead',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'updated letterhead ' || v_row."name",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name", 'version', v_row."version")
  );
  else
    insert into "better_supabase"."letterheads" ("tenant_id", "legal_entity_id", "name", "logo_path", "sender_name", "address", "registration", "tax_id", "bank", "footer", "active")
    values (upsert_letterhead.tenant, upsert_letterhead.legal_entity_id, v_name, nullif(v_fields ->> 'logoPath', ''), nullif(v_fields ->> 'senderName', ''),
      nullif(v_fields ->> 'address', ''), nullif(v_fields ->> 'registration', ''), nullif(v_fields ->> 'taxId', ''), nullif(v_fields ->> 'bank', ''),
      nullif(v_fields ->> 'footer', ''), coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    perform "better_supabase".emit_event('letterhead.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name", 'version', v_row."version"), 'letterheads/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/print-formats');
  perform better_supabase.audit_event(
    event_type => 'letterhead.created',
    category => 'data',
    target_type => 'letterhead',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'created letterhead ' || v_row."name",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name", 'version', v_row."version")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_letterhead"(uuid, text, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_letterhead"(uuid, text, uuid, jsonb) to authenticated, service_role;

-- Saves the print format of a slot: a document type, a legal entity (null for
-- the organization), a locale (null for any) and a name. fields: {
-- letterheadId, paper, orientation, margins, css, active, expectedVersion }.
-- expectedVersion is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "better_supabase"."upsert_print_format"(tenant uuid, document_type text, fields jsonb default '{}', legal_entity_id uuid default null, locale text default null, name text default 'default')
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
  v_row "better_supabase"."print_formats"%rowtype;
  v_new "better_supabase"."print_formats"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_print_format.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('print_formats:' || upsert_print_format.tenant::text, 0));
  select * into v_row from "better_supabase"."print_formats" x
    where x."tenant_id" = upsert_print_format.tenant and x."document_type" = upsert_print_format.document_type and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_print_format.legal_entity_id
      and x."locale" is not distinct from v_locale;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the print format changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'letterheadId' then v_new."letterhead_id" := nullif(v_fields ->> 'letterheadId', '')::uuid; end if;
    if v_fields ? 'paper' then v_new."paper" := v_fields ->> 'paper'; end if;
    if v_fields ? 'orientation' then v_new."orientation" := v_fields ->> 'orientation'; end if;
    if v_fields ? 'margins' then v_new."margins" := v_fields -> 'margins'; end if;
    if v_fields ? 'css' then v_new."css" := nullif(v_fields ->> 'css', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "better_supabase"."print_formats" x set
      "letterhead_id" = v_new."letterhead_id", "paper" = v_new."paper", "orientation" = v_new."orientation",
      "margins" = v_new."margins", "css" = v_new."css", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    perform "better_supabase".emit_event('print_format.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type", 'locale', v_row."locale", 'version', v_row."version"), 'print-formats/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/print-formats');
  perform better_supabase.audit_event(
    event_type => 'print_format.updated',
    category => 'data',
    target_type => 'print_format',
    record_id => v_row."id"::text,
    target_label => v_row."document_type",
    summary => 'updated print format for ' || v_row."document_type",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type", 'locale', v_row."locale", 'version', v_row."version")
  );
  else
    insert into "better_supabase"."print_formats" ("tenant_id", "legal_entity_id", "document_type", "locale", "name", "letterhead_id", "paper", "orientation", "margins", "css", "active")
    values (upsert_print_format.tenant, upsert_print_format.legal_entity_id, upsert_print_format.document_type, v_locale, v_name,
      nullif(v_fields ->> 'letterheadId', '')::uuid, coalesce(v_fields ->> 'paper', 'A4'), coalesce(v_fields ->> 'orientation', 'portrait'),
      coalesce(v_fields -> 'margins', '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb), nullif(v_fields ->> 'css', ''),
      coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    perform "better_supabase".emit_event('print_format.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type", 'locale', v_row."locale", 'version', v_row."version"), 'print-formats/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/print-formats');
  perform better_supabase.audit_event(
    event_type => 'print_format.created',
    category => 'data',
    target_type => 'print_format',
    record_id => v_row."id"::text,
    target_label => v_row."document_type",
    summary => 'created print format for ' || v_row."document_type",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type", 'locale', v_row."locale", 'version', v_row."version")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) to authenticated, service_role;

-- The letterheads of an organization, entity ones first.
create or replace function "better_supabase"."list_letterheads"(tenant uuid, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_letterheads.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'legalEntityId', x."legal_entity_id", 'name', x."name",
      'logoPath', x."logo_path", 'senderName', x."sender_name", 'address', x."address", 'registration', x."registration",
      'taxId', x."tax_id", 'bank', x."bank", 'footer', x."footer", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."legal_entity_id" nulls last, x."name")
    from "better_supabase"."letterheads" x
    where x."tenant_id" = list_letterheads.tenant
      and (list_letterheads.legal_entity_id is null or x."legal_entity_id" = list_letterheads.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_letterheads"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_letterheads"(uuid, uuid) to authenticated, service_role;

-- The print formats of an organization by document type, entity and locale.
create or replace function "better_supabase"."list_print_formats"(tenant uuid, document_type text default null, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_print_formats.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'legalEntityId', x."legal_entity_id", 'documentType', x."document_type",
      'locale', x."locale", 'name', x."name", 'letterheadId', x."letterhead_id", 'paper', x."paper", 'orientation', x."orientation",
      'margins', x."margins", 'css', x."css", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."document_type", x."name", x."legal_entity_id" nulls first, x."locale" nulls first)
    from "better_supabase"."print_formats" x
    where x."tenant_id" = list_print_formats.tenant
      and (list_print_formats.document_type is null or x."document_type" = list_print_formats.document_type)
      and (list_print_formats.legal_entity_id is null or x."legal_entity_id" = list_print_formats.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_print_formats"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."list_print_formats"(uuid, text, uuid) to authenticated, service_role;

-- The format a document prints with, and its letterhead. The entity's own
-- format beats the organization's, and inside each the exact locale beats a
-- format for any locale. The letterhead is the format's, else the entity's
-- 'default' one, else the organization's.
create or replace function "better_supabase"."resolve_print_format"(tenant uuid, document_type text, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(resolve_print_format.name), ''), 'default');
  v_format "better_supabase"."print_formats"%rowtype;
  v_head "better_supabase"."letterheads"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_print_format.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  select * into v_format from "better_supabase"."print_formats" x
    where x."tenant_id" = resolve_print_format.tenant and x."document_type" = resolve_print_format.document_type
      and x."name" = v_name and x."active"
      and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      and (x."locale" is null or x."locale" = resolve_print_format.locale)
    order by (x."legal_entity_id" is null), (x."locale" is null)
    limit 1;
  if not found then
    raise exception 'no print format for this document type' using errcode = 'P0002', hint = 'PRINT_FORMATS_FORMAT_NOT_FOUND';
  end if;
  if v_format."letterhead_id" is not null then
    select * into v_head from "better_supabase"."letterheads" x where x."id" = v_format."letterhead_id";
  else
    select * into v_head from "better_supabase"."letterheads" x
      where x."tenant_id" = resolve_print_format.tenant and x."name" = 'default' and x."active"
        and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      order by (x."legal_entity_id" is null)
      limit 1;
  end if;
  return jsonb_build_object('id', v_format."id", 'organizationId', v_format."tenant_id", 'legalEntityId', v_format."legal_entity_id", 'documentType', v_format."document_type",
      'locale', v_format."locale", 'name', v_format."name", 'letterheadId', v_format."letterhead_id", 'paper', v_format."paper", 'orientation', v_format."orientation",
      'margins', v_format."margins", 'css', v_format."css", 'version', v_format."version", 'active', v_format."active",
      'createdAt', v_format."created_at", 'updatedAt', v_format."updated_at") || jsonb_build_object('letterhead', case when v_head."id" is null then null else jsonb_build_object('id', v_head."id", 'organizationId', v_head."tenant_id", 'legalEntityId', v_head."legal_entity_id", 'name', v_head."name",
      'logoPath', v_head."logo_path", 'senderName', v_head."sender_name", 'address', v_head."address", 'registration', v_head."registration",
      'taxId', v_head."tax_id", 'bank', v_head."bank", 'footer', v_head."footer", 'version', v_head."version", 'active', v_head."active",
      'createdAt', v_head."created_at", 'updatedAt', v_head."updated_at") end);
end;
$$;
revoke execute on function "better_supabase"."resolve_print_format"(uuid, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_print_format"(uuid, text, uuid, text, text) to authenticated, service_role;

-- Records a PDF that was made: the format and letterhead as they were, the
-- hash of the HTML and of the PDF, and where the file is stored (a storage
-- path, never a URL). The row never changes, so a later edit of the letterhead
-- leaves it as issued.
create or replace function "better_supabase"."record_printed_document"(tenant uuid, document_type text, document_id text, html_hash text, pdf_hash text, pdf_path text default null, byte_size bigint default null, renderer text default null, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_resolved jsonb;
  v_row "better_supabase"."printed_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_printed_document.tenant, 'print_formats.print'), false)) then
    raise exception 'not allowed to print documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  v_resolved := "better_supabase"."resolve_print_format"(record_printed_document.tenant, record_printed_document.document_type, record_printed_document.legal_entity_id, record_printed_document.locale, record_printed_document.name);
  insert into "better_supabase"."printed_documents" ("tenant_id", "document_type", "document_id", "legal_entity_id", "locale", "format_id", "format_version", "format", "letterhead", "html_hash", "pdf_hash", "pdf_path", "byte_size", "renderer")
  values (record_printed_document.tenant, record_printed_document.document_type, record_printed_document.document_id, record_printed_document.legal_entity_id, record_printed_document.locale,
    (v_resolved ->> 'id')::uuid, (v_resolved ->> 'version')::integer, v_resolved - 'letterhead', v_resolved -> 'letterhead',
    record_printed_document.html_hash, record_printed_document.pdf_hash, nullif(record_printed_document.pdf_path, ''), record_printed_document.byte_size, nullif(record_printed_document.renderer, ''))
  returning * into v_row;
  perform "better_supabase".emit_event('printed_document.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'documentType', v_row."document_type", 'documentId', v_row."document_id", 'formatVersion', v_row."format_version", 'pdfHash', v_row."pdf_hash"), 'printed-documents/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/print-formats');
  perform better_supabase.audit_event(
    event_type => 'printed_document.created',
    category => 'data',
    target_type => 'printed_document',
    record_id => v_row."id"::text,
    target_label => v_row."document_type",
    summary => 'printed ' || v_row."document_type",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'documentType', v_row."document_type", 'documentId', v_row."document_id", 'formatVersion', v_row."format_version", 'pdfHash', v_row."pdf_hash")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'legalEntityId', v_row."legal_entity_id", 'locale', v_row."locale", 'formatId', v_row."format_id", 'formatVersion', v_row."format_version",
      'format', v_row."format", 'letterhead', v_row."letterhead", 'htmlHash', v_row."html_hash", 'pdfPath', v_row."pdf_path",
      'pdfHash', v_row."pdf_hash", 'byteSize', v_row."byte_size"::text, 'renderer', v_row."renderer",
      'printedBy', v_row."printed_by", 'printedAt', v_row."printed_at");
end;
$$;
revoke execute on function "better_supabase"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) to authenticated, service_role;

-- The PDFs made for a document, latest first. The first one is the issued
-- document: print it again from its own format and letterhead snapshots.
create or replace function "better_supabase"."list_printed_documents"(tenant uuid, document_type text default null, document_id text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_printed_documents.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read printed documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'documentType', y."document_type", 'documentId', y."document_id",
      'legalEntityId', y."legal_entity_id", 'locale', y."locale", 'formatId', y."format_id", 'formatVersion', y."format_version",
      'format', y."format", 'letterhead', y."letterhead", 'htmlHash', y."html_hash", 'pdfPath', y."pdf_path",
      'pdfHash', y."pdf_hash", 'byteSize', y."byte_size"::text, 'renderer', y."renderer",
      'printedBy', y."printed_by", 'printedAt', y."printed_at") order by y."printed_at" desc, y."id")
    from (
      select * from "better_supabase"."printed_documents" x
      where x."tenant_id" = list_printed_documents.tenant
        and (list_printed_documents.document_type is null or x."document_type" = list_printed_documents.document_type)
        and (list_printed_documents.document_id is null or x."document_id" = list_printed_documents.document_id)
      order by x."printed_at" desc, x."id"
      limit least(greatest(coalesce(list_printed_documents.max_rows, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_printed_documents"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_printed_documents"(uuid, text, text, integer) to authenticated, service_role;

-- Printed documents are append-only.
create or replace function "better_supabase"."printed_documents_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' and current_setting('better_supabase.purge_tenant', true) = to_jsonb(old) ->> tg_argv[0] then
    if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
      select 1 from "better_supabase"."organization_deletions" x
      where x."tenant_id"::text = to_jsonb(old) ->> tg_argv[0]
        and x."cancelled_at" is null and x."purged_at" is null and x."purge_at" <= now()
    ) then
      return old;
    end if;
  end if;
  raise exception 'printed documents never change: print the document again instead' using errcode = 'PT409', hint = 'PRINT_FORMATS_APPEND_ONLY';
end;
$$;
revoke execute on function "better_supabase"."printed_documents_guard"() from public, anon, authenticated;
create trigger "bsb_printed_documents_guard" before update or delete on "better_supabase"."printed_documents"
  for each row execute function "better_supabase"."printed_documents_guard"('tenant_id');

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."letterheads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."letterheads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."letterheads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."letterheads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."print_formats" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."print_formats" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."print_formats" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."print_formats" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."printed_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."printed_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."printed_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."printed_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."letterheads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."print_formats"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What print-formats declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_print_formats"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"print-formats","level":5,"operations":{"read":"print_formats.read","manage":"print_formats.manage","print":"print_formats.print"},"tables":[
  {"name":"better_supabase.letterheads","table":"\"better_supabase\".\"letterheads\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.print_formats","table":"\"better_supabase\".\"print_formats\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.printed_documents","table":"\"better_supabase\".\"printed_documents\"","user":"printed_by","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_print_formats"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_print_formats"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.letterheads deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"letterhead","event_prefix":"letterhead"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.print_formats deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"print_format","event_prefix":"print_format"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.printed_documents deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"printed_document","event_prefix":"printed_document"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block-data print-formats
-- @bsb-hash sha256:f3021263e4037a282814f5c507eb5d8b951c0c2a8e57d3a25ddd38e43b6813cb
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('print-formats', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block print-formats@1 managed
-- @bsb-hash sha256:2e27c4843ab2a4a9310c47420ff97e066b99a3c21873b1b25f7122005577c73c
-- Letterheads per legal entity, print formats per document type, entity and locale with paper, margins and CSS, and a record of every PDF that was made with the format and letterhead as they were, so editing a letterhead never changes a document that was already issued.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Print formats: a letterhead per legal entity, a format per document type,
-- entity and locale, and the record of every PDF that was made, with the
-- letterhead and format as they were.

-- The letterhead of a legal entity (null for the organization): the sender,
-- registration and tax numbers, bank details and footer that print on every
-- document, and the path of the logo in storage.
create table "app_private"."letterheads" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "legal_entity_id" uuid,
  "name" text not null default 'default' constraint bsb_letterheads_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$'),
  "logo_path" text constraint bsb_letterheads_logo_path_check check ("logo_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'),
  "sender_name" text constraint bsb_letterheads_sender_name_check check (length("sender_name") <= 200),
  "address" text constraint bsb_letterheads_address_check check (length("address") <= 1000),
  "registration" text constraint bsb_letterheads_registration_check check (length("registration") <= 200),
  "tax_id" text constraint bsb_letterheads_tax_id_check check (length("tax_id") <= 100),
  "bank" text constraint bsb_letterheads_bank_check check (length("bank") <= 500),
  "footer" text constraint bsb_letterheads_footer_check check (length("footer") <= 2000),
  "version" integer not null default 1 constraint bsb_letterheads_version_check check ("version" >= 1),
  "active" boolean not null default true,
  "created_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete restrict
);
create unique index "letterheads_slot_idx" on "app_private"."letterheads" ("tenant_id", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid));
create index "letterheads_entity_idx" on "app_private"."letterheads" ("tenant_id", "legal_entity_id") where "legal_entity_id" is not null;
create index "letterheads_created_by_idx" on "app_private"."letterheads" ("created_by") where "created_by" is not null;
alter table "app_private"."letterheads" enable row level security;
revoke all on "app_private"."letterheads" from public, anon, authenticated;
grant select on "app_private"."letterheads" to authenticated;
grant all on "app_private"."letterheads" to service_role;
create policy bsb_letterheads_read on "app_private"."letterheads"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- How a document type prints for a legal entity (null for the organization)
-- and a locale (null for any): the letterhead, the paper, the margins in
-- millimetres and extra CSS.
create table "app_private"."print_formats" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "legal_entity_id" uuid,
  "document_type" text not null constraint bsb_print_formats_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "locale" text constraint bsb_print_formats_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  "name" text not null default 'default' constraint bsb_print_formats_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$'),
  "letterhead_id" uuid references "app_private"."letterheads" ("id") on delete restrict,
  "paper" text not null default 'A4' constraint bsb_print_formats_paper_check check ("paper" in ('A4', 'A5', 'Letter', 'Legal')),
  "orientation" text not null default 'portrait' constraint bsb_print_formats_orientation_check check ("orientation" in ('portrait', 'landscape')),
  "margins" jsonb not null default '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb constraint bsb_print_formats_margins_check check (jsonb_typeof("margins") = 'object'),
  "css" text constraint bsb_print_formats_css_check check (length("css") <= 20000),
  "version" integer not null default 1 constraint bsb_print_formats_version_check check ("version" >= 1),
  "active" boolean not null default true,
  "created_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete restrict
);
create unique index "print_formats_slot_idx" on "app_private"."print_formats" ("tenant_id", "document_type", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid), coalesce("locale", ''));
create index "print_formats_letterhead_idx" on "app_private"."print_formats" ("letterhead_id") where "letterhead_id" is not null;
create index "print_formats_entity_idx" on "app_private"."print_formats" ("tenant_id", "legal_entity_id") where "legal_entity_id" is not null;
create index "print_formats_created_by_idx" on "app_private"."print_formats" ("created_by") where "created_by" is not null;
alter table "app_private"."print_formats" enable row level security;
revoke all on "app_private"."print_formats" from public, anon, authenticated;
grant select on "app_private"."print_formats" to authenticated;
grant all on "app_private"."print_formats" to service_role;
create policy bsb_print_formats_read on "app_private"."print_formats"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- A PDF that was made: the format and letterhead as they were (copies, so a
-- later edit leaves them alone), the SHA-256 of the HTML and of the PDF, and
-- the path of the file in storage. Rows never change.
create table "app_private"."printed_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_printed_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_printed_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "legal_entity_id" uuid,
  "locale" text constraint bsb_printed_documents_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  "format_id" uuid,
  "format_version" integer not null,
  "format" jsonb not null constraint bsb_printed_documents_format_check check (jsonb_typeof("format") = 'object'),
  "letterhead" jsonb constraint bsb_printed_documents_letterhead_check check ("letterhead" is null or jsonb_typeof("letterhead") = 'object'),
  "html_hash" text not null constraint bsb_printed_documents_html_hash_check check ("html_hash" ~ '^[0-9a-f]{64}$'),
  "pdf_hash" text not null constraint bsb_printed_documents_pdf_hash_check check ("pdf_hash" ~ '^[0-9a-f]{64}$'),
  "pdf_path" text constraint bsb_printed_documents_pdf_path_check check ("pdf_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'),
  "byte_size" bigint constraint bsb_printed_documents_byte_size_check check ("byte_size" is null or "byte_size" >= 0),
  "renderer" text constraint bsb_printed_documents_renderer_check check (length("renderer") <= 100),
  "printed_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "printed_at" timestamptz not null default now()
);
create index "printed_documents_document_idx" on "app_private"."printed_documents" ("tenant_id", "document_type", "document_id", "printed_at" desc);
create index "printed_documents_printed_by_idx" on "app_private"."printed_documents" ("printed_by") where "printed_by" is not null;
alter table "app_private"."printed_documents" enable row level security;
revoke all on "app_private"."printed_documents" from public, anon, authenticated;
grant select on "app_private"."printed_documents" to authenticated;
grant all on "app_private"."printed_documents" to service_role;
create policy bsb_printed_documents_read on "app_private"."printed_documents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- Saves the letterhead of a legal entity (null for the organization) under a
-- name. Changing any field raises the version; saving the same content again
-- returns the row as it is. fields: { logoPath, senderName, address,
-- registration, taxId, bank, footer, active, expectedVersion }. expectedVersion
-- is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "app_private"."upsert_letterhead"(tenant uuid, name text default 'default', legal_entity_id uuid default null, fields jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(upsert_letterhead.name), ''), 'default');
  v_fields jsonb := coalesce(upsert_letterhead.fields, '{}'::jsonb);
  v_row "app_private"."letterheads"%rowtype;
  v_new "app_private"."letterheads"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_letterhead.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('letterheads:' || upsert_letterhead.tenant::text, 0));
  select * into v_row from "app_private"."letterheads" x
    where x."tenant_id" = upsert_letterhead.tenant and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_letterhead.legal_entity_id;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the letterhead changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'logoPath' then v_new."logo_path" := nullif(v_fields ->> 'logoPath', ''); end if;
    if v_fields ? 'senderName' then v_new."sender_name" := nullif(v_fields ->> 'senderName', ''); end if;
    if v_fields ? 'address' then v_new."address" := nullif(v_fields ->> 'address', ''); end if;
    if v_fields ? 'registration' then v_new."registration" := nullif(v_fields ->> 'registration', ''); end if;
    if v_fields ? 'taxId' then v_new."tax_id" := nullif(v_fields ->> 'taxId', ''); end if;
    if v_fields ? 'bank' then v_new."bank" := nullif(v_fields ->> 'bank', ''); end if;
    if v_fields ? 'footer' then v_new."footer" := nullif(v_fields ->> 'footer', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "app_private"."letterheads" x set
      "logo_path" = v_new."logo_path", "sender_name" = v_new."sender_name", "address" = v_new."address",
      "registration" = v_new."registration", "tax_id" = v_new."tax_id", "bank" = v_new."bank",
      "footer" = v_new."footer", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "app_private"."letterheads" ("tenant_id", "legal_entity_id", "name", "logo_path", "sender_name", "address", "registration", "tax_id", "bank", "footer", "active")
    values (upsert_letterhead.tenant, upsert_letterhead.legal_entity_id, v_name, nullif(v_fields ->> 'logoPath', ''), nullif(v_fields ->> 'senderName', ''),
      nullif(v_fields ->> 'address', ''), nullif(v_fields ->> 'registration', ''), nullif(v_fields ->> 'taxId', ''), nullif(v_fields ->> 'bank', ''),
      nullif(v_fields ->> 'footer', ''), coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_letterhead"(uuid, text, uuid, jsonb) from public, anon;
grant execute on function "app_private"."upsert_letterhead"(uuid, text, uuid, jsonb) to authenticated, service_role;

-- Saves the print format of a slot: a document type, a legal entity (null for
-- the organization), a locale (null for any) and a name. fields: {
-- letterheadId, paper, orientation, margins, css, active, expectedVersion }.
-- expectedVersion is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "app_private"."upsert_print_format"(tenant uuid, document_type text, fields jsonb default '{}', legal_entity_id uuid default null, locale text default null, name text default 'default')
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
  v_row "app_private"."print_formats"%rowtype;
  v_new "app_private"."print_formats"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_print_format.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('print_formats:' || upsert_print_format.tenant::text, 0));
  select * into v_row from "app_private"."print_formats" x
    where x."tenant_id" = upsert_print_format.tenant and x."document_type" = upsert_print_format.document_type and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_print_format.legal_entity_id
      and x."locale" is not distinct from v_locale;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the print format changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'letterheadId' then v_new."letterhead_id" := nullif(v_fields ->> 'letterheadId', '')::uuid; end if;
    if v_fields ? 'paper' then v_new."paper" := v_fields ->> 'paper'; end if;
    if v_fields ? 'orientation' then v_new."orientation" := v_fields ->> 'orientation'; end if;
    if v_fields ? 'margins' then v_new."margins" := v_fields -> 'margins'; end if;
    if v_fields ? 'css' then v_new."css" := nullif(v_fields ->> 'css', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "app_private"."print_formats" x set
      "letterhead_id" = v_new."letterhead_id", "paper" = v_new."paper", "orientation" = v_new."orientation",
      "margins" = v_new."margins", "css" = v_new."css", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "app_private"."print_formats" ("tenant_id", "legal_entity_id", "document_type", "locale", "name", "letterhead_id", "paper", "orientation", "margins", "css", "active")
    values (upsert_print_format.tenant, upsert_print_format.legal_entity_id, upsert_print_format.document_type, v_locale, v_name,
      nullif(v_fields ->> 'letterheadId', '')::uuid, coalesce(v_fields ->> 'paper', 'A4'), coalesce(v_fields ->> 'orientation', 'portrait'),
      coalesce(v_fields -> 'margins', '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb), nullif(v_fields ->> 'css', ''),
      coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) from public, anon;
grant execute on function "app_private"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) to authenticated, service_role;

-- The letterheads of an organization, entity ones first.
create or replace function "app_private"."list_letterheads"(tenant uuid, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_letterheads.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'legalEntityId', x."legal_entity_id", 'name', x."name",
      'logoPath', x."logo_path", 'senderName', x."sender_name", 'address', x."address", 'registration', x."registration",
      'taxId', x."tax_id", 'bank', x."bank", 'footer', x."footer", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."legal_entity_id" nulls last, x."name")
    from "app_private"."letterheads" x
    where x."tenant_id" = list_letterheads.tenant
      and (list_letterheads.legal_entity_id is null or x."legal_entity_id" = list_letterheads.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_letterheads"(uuid, uuid) from public, anon;
grant execute on function "app_private"."list_letterheads"(uuid, uuid) to authenticated, service_role;

-- The print formats of an organization by document type, entity and locale.
create or replace function "app_private"."list_print_formats"(tenant uuid, document_type text default null, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_print_formats.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'legalEntityId', x."legal_entity_id", 'documentType', x."document_type",
      'locale', x."locale", 'name', x."name", 'letterheadId', x."letterhead_id", 'paper', x."paper", 'orientation', x."orientation",
      'margins', x."margins", 'css', x."css", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."document_type", x."name", x."legal_entity_id" nulls first, x."locale" nulls first)
    from "app_private"."print_formats" x
    where x."tenant_id" = list_print_formats.tenant
      and (list_print_formats.document_type is null or x."document_type" = list_print_formats.document_type)
      and (list_print_formats.legal_entity_id is null or x."legal_entity_id" = list_print_formats.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_print_formats"(uuid, text, uuid) from public, anon;
grant execute on function "app_private"."list_print_formats"(uuid, text, uuid) to authenticated, service_role;

-- The format a document prints with, and its letterhead. The entity's own
-- format beats the organization's, and inside each the exact locale beats a
-- format for any locale. The letterhead is the format's, else the entity's
-- 'default' one, else the organization's.
create or replace function "app_private"."resolve_print_format"(tenant uuid, document_type text, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(resolve_print_format.name), ''), 'default');
  v_format "app_private"."print_formats"%rowtype;
  v_head "app_private"."letterheads"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_print_format.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  select * into v_format from "app_private"."print_formats" x
    where x."tenant_id" = resolve_print_format.tenant and x."document_type" = resolve_print_format.document_type
      and x."name" = v_name and x."active"
      and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      and (x."locale" is null or x."locale" = resolve_print_format.locale)
    order by (x."legal_entity_id" is null), (x."locale" is null)
    limit 1;
  if not found then
    raise exception 'no print format for this document type' using errcode = 'P0002', hint = 'PRINT_FORMATS_FORMAT_NOT_FOUND';
  end if;
  if v_format."letterhead_id" is not null then
    select * into v_head from "app_private"."letterheads" x where x."id" = v_format."letterhead_id";
  else
    select * into v_head from "app_private"."letterheads" x
      where x."tenant_id" = resolve_print_format.tenant and x."name" = 'default' and x."active"
        and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      order by (x."legal_entity_id" is null)
      limit 1;
  end if;
  return jsonb_build_object('id', v_format."id", 'organizationId', v_format."tenant_id", 'legalEntityId', v_format."legal_entity_id", 'documentType', v_format."document_type",
      'locale', v_format."locale", 'name', v_format."name", 'letterheadId', v_format."letterhead_id", 'paper', v_format."paper", 'orientation', v_format."orientation",
      'margins', v_format."margins", 'css', v_format."css", 'version', v_format."version", 'active', v_format."active",
      'createdAt', v_format."created_at", 'updatedAt', v_format."updated_at") || jsonb_build_object('letterhead', case when v_head."id" is null then null else jsonb_build_object('id', v_head."id", 'organizationId', v_head."tenant_id", 'legalEntityId', v_head."legal_entity_id", 'name', v_head."name",
      'logoPath', v_head."logo_path", 'senderName', v_head."sender_name", 'address', v_head."address", 'registration', v_head."registration",
      'taxId', v_head."tax_id", 'bank', v_head."bank", 'footer', v_head."footer", 'version', v_head."version", 'active', v_head."active",
      'createdAt', v_head."created_at", 'updatedAt', v_head."updated_at") end);
end;
$$;
revoke execute on function "app_private"."resolve_print_format"(uuid, text, uuid, text, text) from public, anon;
grant execute on function "app_private"."resolve_print_format"(uuid, text, uuid, text, text) to authenticated, service_role;

-- Records a PDF that was made: the format and letterhead as they were, the
-- hash of the HTML and of the PDF, and where the file is stored (a storage
-- path, never a URL). The row never changes, so a later edit of the letterhead
-- leaves it as issued.
create or replace function "app_private"."record_printed_document"(tenant uuid, document_type text, document_id text, html_hash text, pdf_hash text, pdf_path text default null, byte_size bigint default null, renderer text default null, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_resolved jsonb;
  v_row "app_private"."printed_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_printed_document.tenant, 'print_formats.print'), false)) then
    raise exception 'not allowed to print documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  v_resolved := "app_private"."resolve_print_format"(record_printed_document.tenant, record_printed_document.document_type, record_printed_document.legal_entity_id, record_printed_document.locale, record_printed_document.name);
  insert into "app_private"."printed_documents" ("tenant_id", "document_type", "document_id", "legal_entity_id", "locale", "format_id", "format_version", "format", "letterhead", "html_hash", "pdf_hash", "pdf_path", "byte_size", "renderer")
  values (record_printed_document.tenant, record_printed_document.document_type, record_printed_document.document_id, record_printed_document.legal_entity_id, record_printed_document.locale,
    (v_resolved ->> 'id')::uuid, (v_resolved ->> 'version')::integer, v_resolved - 'letterhead', v_resolved -> 'letterhead',
    record_printed_document.html_hash, record_printed_document.pdf_hash, nullif(record_printed_document.pdf_path, ''), record_printed_document.byte_size, nullif(record_printed_document.renderer, ''))
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'legalEntityId', v_row."legal_entity_id", 'locale', v_row."locale", 'formatId', v_row."format_id", 'formatVersion', v_row."format_version",
      'format', v_row."format", 'letterhead', v_row."letterhead", 'htmlHash', v_row."html_hash", 'pdfPath', v_row."pdf_path",
      'pdfHash', v_row."pdf_hash", 'byteSize', v_row."byte_size"::text, 'renderer', v_row."renderer",
      'printedBy', v_row."printed_by", 'printedAt', v_row."printed_at");
end;
$$;
revoke execute on function "app_private"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) from public, anon;
grant execute on function "app_private"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) to authenticated, service_role;

-- The PDFs made for a document, latest first. The first one is the issued
-- document: print it again from its own format and letterhead snapshots.
create or replace function "app_private"."list_printed_documents"(tenant uuid, document_type text default null, document_id text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_printed_documents.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read printed documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'documentType', y."document_type", 'documentId', y."document_id",
      'legalEntityId', y."legal_entity_id", 'locale', y."locale", 'formatId', y."format_id", 'formatVersion', y."format_version",
      'format', y."format", 'letterhead', y."letterhead", 'htmlHash', y."html_hash", 'pdfPath', y."pdf_path",
      'pdfHash', y."pdf_hash", 'byteSize', y."byte_size"::text, 'renderer', y."renderer",
      'printedBy', y."printed_by", 'printedAt', y."printed_at") order by y."printed_at" desc, y."id")
    from (
      select * from "app_private"."printed_documents" x
      where x."tenant_id" = list_printed_documents.tenant
        and (list_printed_documents.document_type is null or x."document_type" = list_printed_documents.document_type)
        and (list_printed_documents.document_id is null or x."document_id" = list_printed_documents.document_id)
      order by x."printed_at" desc, x."id"
      limit least(greatest(coalesce(list_printed_documents.max_rows, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_printed_documents"(uuid, text, text, integer) from public, anon;
grant execute on function "app_private"."list_printed_documents"(uuid, text, text, integer) to authenticated, service_role;

-- Printed documents are append-only.
create or replace function "app_private"."printed_documents_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'printed documents never change: print the document again instead' using errcode = 'PT409', hint = 'PRINT_FORMATS_APPEND_ONLY';
end;
$$;
revoke execute on function "app_private"."printed_documents_guard"() from public, anon, authenticated;
create trigger "bsb_printed_documents_guard" before update or delete on "app_private"."printed_documents"
  for each row execute function "app_private"."printed_documents_guard"('tenant_id');

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."letterheads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."letterheads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."letterheads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."letterheads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."print_formats" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."print_formats" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."print_formats" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."print_formats" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."printed_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."printed_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."printed_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."printed_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."letterheads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."print_formats"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What print-formats declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_print_formats"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"print-formats","level":5,"operations":{"read":"print_formats.read","manage":"print_formats.manage","print":"print_formats.print"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_print_formats"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_print_formats"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block-data print-formats
-- @bsb-hash sha256:f3021263e4037a282814f5c507eb5d8b951c0c2a8e57d3a25ddd38e43b6813cb
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('print-formats', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block print-formats@1 managed
-- @bsb-hash sha256:6034e286d13ec735fe3a1b4a4fccf4ba7c38323d5d720e152ce5e4b14306de39
-- Letterheads per legal entity, print formats per document type, entity and locale with paper, margins and CSS, and a record of every PDF that was made with the format and letterhead as they were, so editing a letterhead never changes a document that was already issued.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Print formats: a letterhead per legal entity, a format per document type,
-- entity and locale, and the record of every PDF that was made, with the
-- letterhead and format as they were.

-- The letterhead of a legal entity (null for the organization): the sender,
-- registration and tax numbers, bank details and footer that print on every
-- document, and the path of the logo in storage.
create table "better_supabase"."letterheads" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "legal_entity_id" uuid,
  "name" text not null default 'default' constraint bsb_letterheads_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$'),
  "logo_path" text constraint bsb_letterheads_logo_path_check check ("logo_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'),
  "sender_name" text constraint bsb_letterheads_sender_name_check check (length("sender_name") <= 200),
  "address" text constraint bsb_letterheads_address_check check (length("address") <= 1000),
  "registration" text constraint bsb_letterheads_registration_check check (length("registration") <= 200),
  "tax_id" text constraint bsb_letterheads_tax_id_check check (length("tax_id") <= 100),
  "bank" text constraint bsb_letterheads_bank_check check (length("bank") <= 500),
  "footer" text constraint bsb_letterheads_footer_check check (length("footer") <= 2000),
  "version" integer not null default 1 constraint bsb_letterheads_version_check check ("version" >= 1),
  "active" boolean not null default true,
  "created_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete restrict
);
create unique index "letterheads_slot_idx" on "better_supabase"."letterheads" ("tenant_id", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid));
create index "letterheads_entity_idx" on "better_supabase"."letterheads" ("tenant_id", "legal_entity_id") where "legal_entity_id" is not null;
create index "letterheads_created_by_idx" on "better_supabase"."letterheads" ("created_by") where "created_by" is not null;
alter table "better_supabase"."letterheads" enable row level security;
revoke all on "better_supabase"."letterheads" from public, anon, authenticated;
grant select on "better_supabase"."letterheads" to authenticated;
grant all on "better_supabase"."letterheads" to service_role;
create policy bsb_letterheads_read on "better_supabase"."letterheads"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- How a document type prints for a legal entity (null for the organization)
-- and a locale (null for any): the letterhead, the paper, the margins in
-- millimetres and extra CSS.
create table "better_supabase"."print_formats" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "legal_entity_id" uuid,
  "document_type" text not null constraint bsb_print_formats_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "locale" text constraint bsb_print_formats_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  "name" text not null default 'default' constraint bsb_print_formats_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$'),
  "letterhead_id" uuid references "better_supabase"."letterheads" ("id") on delete restrict,
  "paper" text not null default 'A4' constraint bsb_print_formats_paper_check check ("paper" in ('A4', 'A5', 'Letter', 'Legal')),
  "orientation" text not null default 'portrait' constraint bsb_print_formats_orientation_check check ("orientation" in ('portrait', 'landscape')),
  "margins" jsonb not null default '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb constraint bsb_print_formats_margins_check check (jsonb_typeof("margins") = 'object'),
  "css" text constraint bsb_print_formats_css_check check (length("css") <= 20000),
  "version" integer not null default 1 constraint bsb_print_formats_version_check check ("version" >= 1),
  "active" boolean not null default true,
  "created_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete restrict
);
create unique index "print_formats_slot_idx" on "better_supabase"."print_formats" ("tenant_id", "document_type", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid), coalesce("locale", ''));
create index "print_formats_letterhead_idx" on "better_supabase"."print_formats" ("letterhead_id") where "letterhead_id" is not null;
create index "print_formats_entity_idx" on "better_supabase"."print_formats" ("tenant_id", "legal_entity_id") where "legal_entity_id" is not null;
create index "print_formats_created_by_idx" on "better_supabase"."print_formats" ("created_by") where "created_by" is not null;
alter table "better_supabase"."print_formats" enable row level security;
revoke all on "better_supabase"."print_formats" from public, anon, authenticated;
grant select on "better_supabase"."print_formats" to authenticated;
grant all on "better_supabase"."print_formats" to service_role;
create policy bsb_print_formats_read on "better_supabase"."print_formats"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- A PDF that was made: the format and letterhead as they were (copies, so a
-- later edit leaves them alone), the SHA-256 of the HTML and of the PDF, and
-- the path of the file in storage. Rows never change.
create table "better_supabase"."printed_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_printed_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_printed_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "legal_entity_id" uuid,
  "locale" text constraint bsb_printed_documents_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  "format_id" uuid,
  "format_version" integer not null,
  "format" jsonb not null constraint bsb_printed_documents_format_check check (jsonb_typeof("format") = 'object'),
  "letterhead" jsonb constraint bsb_printed_documents_letterhead_check check ("letterhead" is null or jsonb_typeof("letterhead") = 'object'),
  "html_hash" text not null constraint bsb_printed_documents_html_hash_check check ("html_hash" ~ '^[0-9a-f]{64}$'),
  "pdf_hash" text not null constraint bsb_printed_documents_pdf_hash_check check ("pdf_hash" ~ '^[0-9a-f]{64}$'),
  "pdf_path" text constraint bsb_printed_documents_pdf_path_check check ("pdf_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'),
  "byte_size" bigint constraint bsb_printed_documents_byte_size_check check ("byte_size" is null or "byte_size" >= 0),
  "renderer" text constraint bsb_printed_documents_renderer_check check (length("renderer") <= 100),
  "printed_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "printed_at" timestamptz not null default now()
);
create index "printed_documents_document_idx" on "better_supabase"."printed_documents" ("tenant_id", "document_type", "document_id", "printed_at" desc);
create index "printed_documents_printed_by_idx" on "better_supabase"."printed_documents" ("printed_by") where "printed_by" is not null;
alter table "better_supabase"."printed_documents" enable row level security;
revoke all on "better_supabase"."printed_documents" from public, anon, authenticated;
grant select on "better_supabase"."printed_documents" to authenticated;
grant all on "better_supabase"."printed_documents" to service_role;
create policy bsb_printed_documents_read on "better_supabase"."printed_documents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- Saves the letterhead of a legal entity (null for the organization) under a
-- name. Changing any field raises the version; saving the same content again
-- returns the row as it is. fields: { logoPath, senderName, address,
-- registration, taxId, bank, footer, active, expectedVersion }. expectedVersion
-- is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "better_supabase"."upsert_letterhead"(tenant uuid, name text default 'default', legal_entity_id uuid default null, fields jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(upsert_letterhead.name), ''), 'default');
  v_fields jsonb := coalesce(upsert_letterhead.fields, '{}'::jsonb);
  v_row "better_supabase"."letterheads"%rowtype;
  v_new "better_supabase"."letterheads"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_letterhead.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('letterheads:' || upsert_letterhead.tenant::text, 0));
  select * into v_row from "better_supabase"."letterheads" x
    where x."tenant_id" = upsert_letterhead.tenant and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_letterhead.legal_entity_id;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the letterhead changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'logoPath' then v_new."logo_path" := nullif(v_fields ->> 'logoPath', ''); end if;
    if v_fields ? 'senderName' then v_new."sender_name" := nullif(v_fields ->> 'senderName', ''); end if;
    if v_fields ? 'address' then v_new."address" := nullif(v_fields ->> 'address', ''); end if;
    if v_fields ? 'registration' then v_new."registration" := nullif(v_fields ->> 'registration', ''); end if;
    if v_fields ? 'taxId' then v_new."tax_id" := nullif(v_fields ->> 'taxId', ''); end if;
    if v_fields ? 'bank' then v_new."bank" := nullif(v_fields ->> 'bank', ''); end if;
    if v_fields ? 'footer' then v_new."footer" := nullif(v_fields ->> 'footer', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "better_supabase"."letterheads" x set
      "logo_path" = v_new."logo_path", "sender_name" = v_new."sender_name", "address" = v_new."address",
      "registration" = v_new."registration", "tax_id" = v_new."tax_id", "bank" = v_new."bank",
      "footer" = v_new."footer", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."letterheads" ("tenant_id", "legal_entity_id", "name", "logo_path", "sender_name", "address", "registration", "tax_id", "bank", "footer", "active")
    values (upsert_letterhead.tenant, upsert_letterhead.legal_entity_id, v_name, nullif(v_fields ->> 'logoPath', ''), nullif(v_fields ->> 'senderName', ''),
      nullif(v_fields ->> 'address', ''), nullif(v_fields ->> 'registration', ''), nullif(v_fields ->> 'taxId', ''), nullif(v_fields ->> 'bank', ''),
      nullif(v_fields ->> 'footer', ''), coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_letterhead"(uuid, text, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_letterhead"(uuid, text, uuid, jsonb) to authenticated, service_role;

-- Saves the print format of a slot: a document type, a legal entity (null for
-- the organization), a locale (null for any) and a name. fields: {
-- letterheadId, paper, orientation, margins, css, active, expectedVersion }.
-- expectedVersion is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "better_supabase"."upsert_print_format"(tenant uuid, document_type text, fields jsonb default '{}', legal_entity_id uuid default null, locale text default null, name text default 'default')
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
  v_row "better_supabase"."print_formats"%rowtype;
  v_new "better_supabase"."print_formats"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_print_format.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('print_formats:' || upsert_print_format.tenant::text, 0));
  select * into v_row from "better_supabase"."print_formats" x
    where x."tenant_id" = upsert_print_format.tenant and x."document_type" = upsert_print_format.document_type and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_print_format.legal_entity_id
      and x."locale" is not distinct from v_locale;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the print format changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'letterheadId' then v_new."letterhead_id" := nullif(v_fields ->> 'letterheadId', '')::uuid; end if;
    if v_fields ? 'paper' then v_new."paper" := v_fields ->> 'paper'; end if;
    if v_fields ? 'orientation' then v_new."orientation" := v_fields ->> 'orientation'; end if;
    if v_fields ? 'margins' then v_new."margins" := v_fields -> 'margins'; end if;
    if v_fields ? 'css' then v_new."css" := nullif(v_fields ->> 'css', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "better_supabase"."print_formats" x set
      "letterhead_id" = v_new."letterhead_id", "paper" = v_new."paper", "orientation" = v_new."orientation",
      "margins" = v_new."margins", "css" = v_new."css", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."print_formats" ("tenant_id", "legal_entity_id", "document_type", "locale", "name", "letterhead_id", "paper", "orientation", "margins", "css", "active")
    values (upsert_print_format.tenant, upsert_print_format.legal_entity_id, upsert_print_format.document_type, v_locale, v_name,
      nullif(v_fields ->> 'letterheadId', '')::uuid, coalesce(v_fields ->> 'paper', 'A4'), coalesce(v_fields ->> 'orientation', 'portrait'),
      coalesce(v_fields -> 'margins', '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb), nullif(v_fields ->> 'css', ''),
      coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) to authenticated, service_role;

-- The letterheads of an organization, entity ones first.
create or replace function "better_supabase"."list_letterheads"(tenant uuid, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_letterheads.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'legalEntityId', x."legal_entity_id", 'name', x."name",
      'logoPath', x."logo_path", 'senderName', x."sender_name", 'address', x."address", 'registration', x."registration",
      'taxId', x."tax_id", 'bank', x."bank", 'footer', x."footer", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."legal_entity_id" nulls last, x."name")
    from "better_supabase"."letterheads" x
    where x."tenant_id" = list_letterheads.tenant
      and (list_letterheads.legal_entity_id is null or x."legal_entity_id" = list_letterheads.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_letterheads"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_letterheads"(uuid, uuid) to authenticated, service_role;

-- The print formats of an organization by document type, entity and locale.
create or replace function "better_supabase"."list_print_formats"(tenant uuid, document_type text default null, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_print_formats.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'legalEntityId', x."legal_entity_id", 'documentType', x."document_type",
      'locale', x."locale", 'name', x."name", 'letterheadId', x."letterhead_id", 'paper', x."paper", 'orientation', x."orientation",
      'margins', x."margins", 'css', x."css", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."document_type", x."name", x."legal_entity_id" nulls first, x."locale" nulls first)
    from "better_supabase"."print_formats" x
    where x."tenant_id" = list_print_formats.tenant
      and (list_print_formats.document_type is null or x."document_type" = list_print_formats.document_type)
      and (list_print_formats.legal_entity_id is null or x."legal_entity_id" = list_print_formats.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_print_formats"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."list_print_formats"(uuid, text, uuid) to authenticated, service_role;

-- The format a document prints with, and its letterhead. The entity's own
-- format beats the organization's, and inside each the exact locale beats a
-- format for any locale. The letterhead is the format's, else the entity's
-- 'default' one, else the organization's.
create or replace function "better_supabase"."resolve_print_format"(tenant uuid, document_type text, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(resolve_print_format.name), ''), 'default');
  v_format "better_supabase"."print_formats"%rowtype;
  v_head "better_supabase"."letterheads"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_print_format.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  select * into v_format from "better_supabase"."print_formats" x
    where x."tenant_id" = resolve_print_format.tenant and x."document_type" = resolve_print_format.document_type
      and x."name" = v_name and x."active"
      and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      and (x."locale" is null or x."locale" = resolve_print_format.locale)
    order by (x."legal_entity_id" is null), (x."locale" is null)
    limit 1;
  if not found then
    raise exception 'no print format for this document type' using errcode = 'P0002', hint = 'PRINT_FORMATS_FORMAT_NOT_FOUND';
  end if;
  if v_format."letterhead_id" is not null then
    select * into v_head from "better_supabase"."letterheads" x where x."id" = v_format."letterhead_id";
  else
    select * into v_head from "better_supabase"."letterheads" x
      where x."tenant_id" = resolve_print_format.tenant and x."name" = 'default' and x."active"
        and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      order by (x."legal_entity_id" is null)
      limit 1;
  end if;
  return jsonb_build_object('id', v_format."id", 'organizationId', v_format."tenant_id", 'legalEntityId', v_format."legal_entity_id", 'documentType', v_format."document_type",
      'locale', v_format."locale", 'name', v_format."name", 'letterheadId', v_format."letterhead_id", 'paper', v_format."paper", 'orientation', v_format."orientation",
      'margins', v_format."margins", 'css', v_format."css", 'version', v_format."version", 'active', v_format."active",
      'createdAt', v_format."created_at", 'updatedAt', v_format."updated_at") || jsonb_build_object('letterhead', case when v_head."id" is null then null else jsonb_build_object('id', v_head."id", 'organizationId', v_head."tenant_id", 'legalEntityId', v_head."legal_entity_id", 'name', v_head."name",
      'logoPath', v_head."logo_path", 'senderName', v_head."sender_name", 'address', v_head."address", 'registration', v_head."registration",
      'taxId', v_head."tax_id", 'bank', v_head."bank", 'footer', v_head."footer", 'version', v_head."version", 'active', v_head."active",
      'createdAt', v_head."created_at", 'updatedAt', v_head."updated_at") end);
end;
$$;
revoke execute on function "better_supabase"."resolve_print_format"(uuid, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_print_format"(uuid, text, uuid, text, text) to authenticated, service_role;

-- Records a PDF that was made: the format and letterhead as they were, the
-- hash of the HTML and of the PDF, and where the file is stored (a storage
-- path, never a URL). The row never changes, so a later edit of the letterhead
-- leaves it as issued.
create or replace function "better_supabase"."record_printed_document"(tenant uuid, document_type text, document_id text, html_hash text, pdf_hash text, pdf_path text default null, byte_size bigint default null, renderer text default null, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_resolved jsonb;
  v_row "better_supabase"."printed_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_printed_document.tenant, 'print_formats.print'), false)) then
    raise exception 'not allowed to print documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  v_resolved := "better_supabase"."resolve_print_format"(record_printed_document.tenant, record_printed_document.document_type, record_printed_document.legal_entity_id, record_printed_document.locale, record_printed_document.name);
  insert into "better_supabase"."printed_documents" ("tenant_id", "document_type", "document_id", "legal_entity_id", "locale", "format_id", "format_version", "format", "letterhead", "html_hash", "pdf_hash", "pdf_path", "byte_size", "renderer")
  values (record_printed_document.tenant, record_printed_document.document_type, record_printed_document.document_id, record_printed_document.legal_entity_id, record_printed_document.locale,
    (v_resolved ->> 'id')::uuid, (v_resolved ->> 'version')::integer, v_resolved - 'letterhead', v_resolved -> 'letterhead',
    record_printed_document.html_hash, record_printed_document.pdf_hash, nullif(record_printed_document.pdf_path, ''), record_printed_document.byte_size, nullif(record_printed_document.renderer, ''))
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'legalEntityId', v_row."legal_entity_id", 'locale', v_row."locale", 'formatId', v_row."format_id", 'formatVersion', v_row."format_version",
      'format', v_row."format", 'letterhead', v_row."letterhead", 'htmlHash', v_row."html_hash", 'pdfPath', v_row."pdf_path",
      'pdfHash', v_row."pdf_hash", 'byteSize', v_row."byte_size"::text, 'renderer', v_row."renderer",
      'printedBy', v_row."printed_by", 'printedAt', v_row."printed_at");
end;
$$;
revoke execute on function "better_supabase"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) to authenticated, service_role;

-- The PDFs made for a document, latest first. The first one is the issued
-- document: print it again from its own format and letterhead snapshots.
create or replace function "better_supabase"."list_printed_documents"(tenant uuid, document_type text default null, document_id text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_printed_documents.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read printed documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'documentType', y."document_type", 'documentId', y."document_id",
      'legalEntityId', y."legal_entity_id", 'locale', y."locale", 'formatId', y."format_id", 'formatVersion', y."format_version",
      'format', y."format", 'letterhead', y."letterhead", 'htmlHash', y."html_hash", 'pdfPath', y."pdf_path",
      'pdfHash', y."pdf_hash", 'byteSize', y."byte_size"::text, 'renderer', y."renderer",
      'printedBy', y."printed_by", 'printedAt', y."printed_at") order by y."printed_at" desc, y."id")
    from (
      select * from "better_supabase"."printed_documents" x
      where x."tenant_id" = list_printed_documents.tenant
        and (list_printed_documents.document_type is null or x."document_type" = list_printed_documents.document_type)
        and (list_printed_documents.document_id is null or x."document_id" = list_printed_documents.document_id)
      order by x."printed_at" desc, x."id"
      limit least(greatest(coalesce(list_printed_documents.max_rows, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_printed_documents"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_printed_documents"(uuid, text, text, integer) to authenticated, service_role;

-- Printed documents are append-only.
create or replace function "better_supabase"."printed_documents_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'printed documents never change: print the document again instead' using errcode = 'PT409', hint = 'PRINT_FORMATS_APPEND_ONLY';
end;
$$;
revoke execute on function "better_supabase"."printed_documents_guard"() from public, anon, authenticated;
create trigger "bsb_printed_documents_guard" before update or delete on "better_supabase"."printed_documents"
  for each row execute function "better_supabase"."printed_documents_guard"('tenant_id');

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."letterheads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."letterheads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."letterheads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."letterheads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."print_formats" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."print_formats" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."print_formats" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."print_formats" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."printed_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."printed_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."printed_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."printed_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."letterheads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."print_formats"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What print-formats declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_print_formats"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"print-formats","level":5,"operations":{"read":"print_formats.read","manage":"print_formats.manage","print":"print_formats.print"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_print_formats"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_print_formats"() to service_role;

-- blocks.print-formats.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."upsert_letterhead"(tenant uuid, name text default 'default', legal_entity_id uuid default null, fields jsonb default '{}')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_letterhead"($1, $2, $3, $4) $$;
revoke execute on function "api"."upsert_letterhead"(uuid, text, uuid, jsonb) from public, anon;
grant execute on function "api"."upsert_letterhead"(uuid, text, uuid, jsonb) to authenticated, service_role;

create or replace function "api"."upsert_print_format"(tenant uuid, document_type text, fields jsonb default '{}', legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_print_format"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) from public, anon;
grant execute on function "api"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) to authenticated, service_role;

create or replace function "api"."list_letterheads"(tenant uuid, legal_entity_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_letterheads"($1, $2) $$;
revoke execute on function "api"."list_letterheads"(uuid, uuid) from public, anon;
grant execute on function "api"."list_letterheads"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."list_print_formats"(tenant uuid, document_type text default null, legal_entity_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_print_formats"($1, $2, $3) $$;
revoke execute on function "api"."list_print_formats"(uuid, text, uuid) from public, anon;
grant execute on function "api"."list_print_formats"(uuid, text, uuid) to authenticated, service_role;

create or replace function "api"."resolve_print_format"(tenant uuid, document_type text, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."resolve_print_format"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."resolve_print_format"(uuid, text, uuid, text, text) from public, anon;
grant execute on function "api"."resolve_print_format"(uuid, text, uuid, text, text) to authenticated, service_role;

create or replace function "api"."record_printed_document"(tenant uuid, document_type text, document_id text, html_hash text, pdf_hash text, pdf_path text default null, byte_size bigint default null, renderer text default null, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_printed_document"($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11) $$;
revoke execute on function "api"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) from public, anon;
grant execute on function "api"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) to authenticated, service_role;

create or replace function "api"."list_printed_documents"(tenant uuid, document_type text default null, document_id text default null, max_rows integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_printed_documents"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_printed_documents"(uuid, text, text, integer) from public, anon;
grant execute on function "api"."list_printed_documents"(uuid, text, text, integer) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block-data print-formats
-- @bsb-hash sha256:f3021263e4037a282814f5c507eb5d8b951c0c2a8e57d3a25ddd38e43b6813cb
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('print-formats', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block print-formats@1 managed
-- @bsb-hash sha256:f259480b368e5984ff4d7e6e17e14681c327c0d6c536c99c30f589f66ef4c526
-- Letterheads per legal entity, print formats per document type, entity and locale with paper, margins and CSS, and a record of every PDF that was made with the format and letterhead as they were, so editing a letterhead never changes a document that was already issued.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Print formats: a letterhead per legal entity, a format per document type,
-- entity and locale, and the record of every PDF that was made, with the
-- letterhead and format as they were.

-- The letterhead of a legal entity (null for the organization): the sender,
-- registration and tax numbers, bank details and footer that print on every
-- document, and the path of the logo in storage.
-- better_supabase.letterheads is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."letterheads" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."letterheads" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."letterheads" add column if not exists "legal_entity_id" uuid;
alter table "better_supabase"."letterheads" add column if not exists "name" text not null default 'default' constraint bsb_letterheads_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$');
alter table "better_supabase"."letterheads" add column if not exists "logo_path" text constraint bsb_letterheads_logo_path_check check ("logo_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$');
alter table "better_supabase"."letterheads" add column if not exists "sender_name" text constraint bsb_letterheads_sender_name_check check (length("sender_name") <= 200);
alter table "better_supabase"."letterheads" add column if not exists "address" text constraint bsb_letterheads_address_check check (length("address") <= 1000);
alter table "better_supabase"."letterheads" add column if not exists "registration" text constraint bsb_letterheads_registration_check check (length("registration") <= 200);
alter table "better_supabase"."letterheads" add column if not exists "tax_id" text constraint bsb_letterheads_tax_id_check check (length("tax_id") <= 100);
alter table "better_supabase"."letterheads" add column if not exists "bank" text constraint bsb_letterheads_bank_check check (length("bank") <= 500);
alter table "better_supabase"."letterheads" add column if not exists "footer" text constraint bsb_letterheads_footer_check check (length("footer") <= 2000);
alter table "better_supabase"."letterheads" add column if not exists "version" integer not null default 1 constraint bsb_letterheads_version_check check ("version" >= 1);
alter table "better_supabase"."letterheads" add column if not exists "active" boolean not null default true;
alter table "better_supabase"."letterheads" add column if not exists "created_by" uuid references auth.users (id) on delete set null default auth.uid();
alter table "better_supabase"."letterheads" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."letterheads" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "letterheads_id_idx" on "better_supabase"."letterheads" ("id");
create unique index if not exists "letterheads_slot_idx" on "better_supabase"."letterheads" ("tenant_id", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid));
create index if not exists "letterheads_entity_idx" on "better_supabase"."letterheads" ("tenant_id", "legal_entity_id") where "legal_entity_id" is not null;
create index if not exists "letterheads_created_by_idx" on "better_supabase"."letterheads" ("created_by") where "created_by" is not null;
alter table "better_supabase"."letterheads" enable row level security;
grant select on "better_supabase"."letterheads" to authenticated;
grant all on "better_supabase"."letterheads" to service_role;
create policy bsb_letterheads_select on "better_supabase"."letterheads"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- How a document type prints for a legal entity (null for the organization)
-- and a locale (null for any): the letterhead, the paper, the margins in
-- millimetres and extra CSS.
-- better_supabase.print_formats is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."print_formats" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."print_formats" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."print_formats" add column if not exists "legal_entity_id" uuid;
alter table "better_supabase"."print_formats" add column if not exists "document_type" text constraint bsb_print_formats_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."print_formats" add column if not exists "locale" text constraint bsb_print_formats_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$');
alter table "better_supabase"."print_formats" add column if not exists "name" text not null default 'default' constraint bsb_print_formats_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$');
alter table "better_supabase"."print_formats" add column if not exists "letterhead_id" uuid references "better_supabase"."letterheads" ("id") on delete restrict;
alter table "better_supabase"."print_formats" add column if not exists "paper" text not null default 'A4' constraint bsb_print_formats_paper_check check ("paper" in ('A4', 'A5', 'Letter', 'Legal'));
alter table "better_supabase"."print_formats" add column if not exists "orientation" text not null default 'portrait' constraint bsb_print_formats_orientation_check check ("orientation" in ('portrait', 'landscape'));
alter table "better_supabase"."print_formats" add column if not exists "margins" jsonb not null default '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb constraint bsb_print_formats_margins_check check (jsonb_typeof("margins") = 'object');
alter table "better_supabase"."print_formats" add column if not exists "css" text constraint bsb_print_formats_css_check check (length("css") <= 20000);
alter table "better_supabase"."print_formats" add column if not exists "version" integer not null default 1 constraint bsb_print_formats_version_check check ("version" >= 1);
alter table "better_supabase"."print_formats" add column if not exists "active" boolean not null default true;
alter table "better_supabase"."print_formats" add column if not exists "created_by" uuid references auth.users (id) on delete set null default auth.uid();
alter table "better_supabase"."print_formats" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."print_formats" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "print_formats_id_idx" on "better_supabase"."print_formats" ("id");
create unique index if not exists "print_formats_slot_idx" on "better_supabase"."print_formats" ("tenant_id", "document_type", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid), coalesce("locale", ''));
create index if not exists "print_formats_letterhead_idx" on "better_supabase"."print_formats" ("letterhead_id") where "letterhead_id" is not null;
create index if not exists "print_formats_entity_idx" on "better_supabase"."print_formats" ("tenant_id", "legal_entity_id") where "legal_entity_id" is not null;
create index if not exists "print_formats_created_by_idx" on "better_supabase"."print_formats" ("created_by") where "created_by" is not null;
alter table "better_supabase"."print_formats" enable row level security;
grant select on "better_supabase"."print_formats" to authenticated;
grant all on "better_supabase"."print_formats" to service_role;
create policy bsb_print_formats_select on "better_supabase"."print_formats"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- A PDF that was made: the format and letterhead as they were (copies, so a
-- later edit leaves them alone), the SHA-256 of the HTML and of the PDF, and
-- the path of the file in storage. Rows never change.
-- better_supabase.printed_documents is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."printed_documents" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."printed_documents" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."printed_documents" add column if not exists "document_type" text constraint bsb_printed_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."printed_documents" add column if not exists "document_id" text constraint bsb_printed_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200);
alter table "better_supabase"."printed_documents" add column if not exists "legal_entity_id" uuid;
alter table "better_supabase"."printed_documents" add column if not exists "locale" text constraint bsb_printed_documents_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$');
alter table "better_supabase"."printed_documents" add column if not exists "format_id" uuid;
alter table "better_supabase"."printed_documents" add column if not exists "format_version" integer;
alter table "better_supabase"."printed_documents" add column if not exists "format" jsonb constraint bsb_printed_documents_format_check check (jsonb_typeof("format") = 'object');
alter table "better_supabase"."printed_documents" add column if not exists "letterhead" jsonb constraint bsb_printed_documents_letterhead_check check ("letterhead" is null or jsonb_typeof("letterhead") = 'object');
alter table "better_supabase"."printed_documents" add column if not exists "html_hash" text constraint bsb_printed_documents_html_hash_check check ("html_hash" ~ '^[0-9a-f]{64}$');
alter table "better_supabase"."printed_documents" add column if not exists "pdf_hash" text constraint bsb_printed_documents_pdf_hash_check check ("pdf_hash" ~ '^[0-9a-f]{64}$');
alter table "better_supabase"."printed_documents" add column if not exists "pdf_path" text constraint bsb_printed_documents_pdf_path_check check ("pdf_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$');
alter table "better_supabase"."printed_documents" add column if not exists "byte_size" bigint constraint bsb_printed_documents_byte_size_check check ("byte_size" is null or "byte_size" >= 0);
alter table "better_supabase"."printed_documents" add column if not exists "renderer" text constraint bsb_printed_documents_renderer_check check (length("renderer") <= 100);
alter table "better_supabase"."printed_documents" add column if not exists "printed_by" uuid references auth.users (id) on delete set null default auth.uid();
alter table "better_supabase"."printed_documents" add column if not exists "printed_at" timestamptz not null default now();
create index if not exists "printed_documents_id_idx" on "better_supabase"."printed_documents" ("id");
create index if not exists "printed_documents_document_idx" on "better_supabase"."printed_documents" ("tenant_id", "document_type", "document_id", "printed_at" desc);
create index if not exists "printed_documents_printed_by_idx" on "better_supabase"."printed_documents" ("printed_by") where "printed_by" is not null;
alter table "better_supabase"."printed_documents" enable row level security;
grant select on "better_supabase"."printed_documents" to authenticated;
grant all on "better_supabase"."printed_documents" to service_role;
create policy bsb_printed_documents_select on "better_supabase"."printed_documents"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- Saves the letterhead of a legal entity (null for the organization) under a
-- name. Changing any field raises the version; saving the same content again
-- returns the row as it is. fields: { logoPath, senderName, address,
-- registration, taxId, bank, footer, active, expectedVersion }. expectedVersion
-- is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "better_supabase"."upsert_letterhead"(tenant uuid, name text default 'default', legal_entity_id uuid default null, fields jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(upsert_letterhead.name), ''), 'default');
  v_fields jsonb := coalesce(upsert_letterhead.fields, '{}'::jsonb);
  v_row "better_supabase"."letterheads"%rowtype;
  v_new "better_supabase"."letterheads"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_letterhead.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('letterheads:' || upsert_letterhead.tenant::text, 0));
  select * into v_row from "better_supabase"."letterheads" x
    where x."tenant_id" = upsert_letterhead.tenant and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_letterhead.legal_entity_id;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the letterhead changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'logoPath' then v_new."logo_path" := nullif(v_fields ->> 'logoPath', ''); end if;
    if v_fields ? 'senderName' then v_new."sender_name" := nullif(v_fields ->> 'senderName', ''); end if;
    if v_fields ? 'address' then v_new."address" := nullif(v_fields ->> 'address', ''); end if;
    if v_fields ? 'registration' then v_new."registration" := nullif(v_fields ->> 'registration', ''); end if;
    if v_fields ? 'taxId' then v_new."tax_id" := nullif(v_fields ->> 'taxId', ''); end if;
    if v_fields ? 'bank' then v_new."bank" := nullif(v_fields ->> 'bank', ''); end if;
    if v_fields ? 'footer' then v_new."footer" := nullif(v_fields ->> 'footer', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "better_supabase"."letterheads" x set
      "logo_path" = v_new."logo_path", "sender_name" = v_new."sender_name", "address" = v_new."address",
      "registration" = v_new."registration", "tax_id" = v_new."tax_id", "bank" = v_new."bank",
      "footer" = v_new."footer", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."letterheads" ("tenant_id", "legal_entity_id", "name", "logo_path", "sender_name", "address", "registration", "tax_id", "bank", "footer", "active")
    values (upsert_letterhead.tenant, upsert_letterhead.legal_entity_id, v_name, nullif(v_fields ->> 'logoPath', ''), nullif(v_fields ->> 'senderName', ''),
      nullif(v_fields ->> 'address', ''), nullif(v_fields ->> 'registration', ''), nullif(v_fields ->> 'taxId', ''), nullif(v_fields ->> 'bank', ''),
      nullif(v_fields ->> 'footer', ''), coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_letterhead"(uuid, text, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_letterhead"(uuid, text, uuid, jsonb) to authenticated, service_role;

-- Saves the print format of a slot: a document type, a legal entity (null for
-- the organization), a locale (null for any) and a name. fields: {
-- letterheadId, paper, orientation, margins, css, active, expectedVersion }.
-- expectedVersion is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "better_supabase"."upsert_print_format"(tenant uuid, document_type text, fields jsonb default '{}', legal_entity_id uuid default null, locale text default null, name text default 'default')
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
  v_row "better_supabase"."print_formats"%rowtype;
  v_new "better_supabase"."print_formats"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_print_format.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('print_formats:' || upsert_print_format.tenant::text, 0));
  select * into v_row from "better_supabase"."print_formats" x
    where x."tenant_id" = upsert_print_format.tenant and x."document_type" = upsert_print_format.document_type and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_print_format.legal_entity_id
      and x."locale" is not distinct from v_locale;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the print format changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'letterheadId' then v_new."letterhead_id" := nullif(v_fields ->> 'letterheadId', '')::uuid; end if;
    if v_fields ? 'paper' then v_new."paper" := v_fields ->> 'paper'; end if;
    if v_fields ? 'orientation' then v_new."orientation" := v_fields ->> 'orientation'; end if;
    if v_fields ? 'margins' then v_new."margins" := v_fields -> 'margins'; end if;
    if v_fields ? 'css' then v_new."css" := nullif(v_fields ->> 'css', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "better_supabase"."print_formats" x set
      "letterhead_id" = v_new."letterhead_id", "paper" = v_new."paper", "orientation" = v_new."orientation",
      "margins" = v_new."margins", "css" = v_new."css", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."print_formats" ("tenant_id", "legal_entity_id", "document_type", "locale", "name", "letterhead_id", "paper", "orientation", "margins", "css", "active")
    values (upsert_print_format.tenant, upsert_print_format.legal_entity_id, upsert_print_format.document_type, v_locale, v_name,
      nullif(v_fields ->> 'letterheadId', '')::uuid, coalesce(v_fields ->> 'paper', 'A4'), coalesce(v_fields ->> 'orientation', 'portrait'),
      coalesce(v_fields -> 'margins', '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb), nullif(v_fields ->> 'css', ''),
      coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) to authenticated, service_role;

-- The letterheads of an organization, entity ones first.
create or replace function "better_supabase"."list_letterheads"(tenant uuid, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_letterheads.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'legalEntityId', x."legal_entity_id", 'name', x."name",
      'logoPath', x."logo_path", 'senderName', x."sender_name", 'address', x."address", 'registration', x."registration",
      'taxId', x."tax_id", 'bank', x."bank", 'footer', x."footer", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."legal_entity_id" nulls last, x."name")
    from "better_supabase"."letterheads" x
    where x."tenant_id" = list_letterheads.tenant
      and (list_letterheads.legal_entity_id is null or x."legal_entity_id" = list_letterheads.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_letterheads"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_letterheads"(uuid, uuid) to authenticated, service_role;

-- The print formats of an organization by document type, entity and locale.
create or replace function "better_supabase"."list_print_formats"(tenant uuid, document_type text default null, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_print_formats.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'legalEntityId', x."legal_entity_id", 'documentType', x."document_type",
      'locale', x."locale", 'name', x."name", 'letterheadId', x."letterhead_id", 'paper', x."paper", 'orientation', x."orientation",
      'margins', x."margins", 'css', x."css", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."document_type", x."name", x."legal_entity_id" nulls first, x."locale" nulls first)
    from "better_supabase"."print_formats" x
    where x."tenant_id" = list_print_formats.tenant
      and (list_print_formats.document_type is null or x."document_type" = list_print_formats.document_type)
      and (list_print_formats.legal_entity_id is null or x."legal_entity_id" = list_print_formats.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_print_formats"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."list_print_formats"(uuid, text, uuid) to authenticated, service_role;

-- The format a document prints with, and its letterhead. The entity's own
-- format beats the organization's, and inside each the exact locale beats a
-- format for any locale. The letterhead is the format's, else the entity's
-- 'default' one, else the organization's.
create or replace function "better_supabase"."resolve_print_format"(tenant uuid, document_type text, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(resolve_print_format.name), ''), 'default');
  v_format "better_supabase"."print_formats"%rowtype;
  v_head "better_supabase"."letterheads"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_print_format.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  select * into v_format from "better_supabase"."print_formats" x
    where x."tenant_id" = resolve_print_format.tenant and x."document_type" = resolve_print_format.document_type
      and x."name" = v_name and x."active"
      and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      and (x."locale" is null or x."locale" = resolve_print_format.locale)
    order by (x."legal_entity_id" is null), (x."locale" is null)
    limit 1;
  if not found then
    raise exception 'no print format for this document type' using errcode = 'P0002', hint = 'PRINT_FORMATS_FORMAT_NOT_FOUND';
  end if;
  if v_format."letterhead_id" is not null then
    select * into v_head from "better_supabase"."letterheads" x where x."id" = v_format."letterhead_id";
  else
    select * into v_head from "better_supabase"."letterheads" x
      where x."tenant_id" = resolve_print_format.tenant and x."name" = 'default' and x."active"
        and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      order by (x."legal_entity_id" is null)
      limit 1;
  end if;
  return jsonb_build_object('id', v_format."id", 'organizationId', v_format."tenant_id", 'legalEntityId', v_format."legal_entity_id", 'documentType', v_format."document_type",
      'locale', v_format."locale", 'name', v_format."name", 'letterheadId', v_format."letterhead_id", 'paper', v_format."paper", 'orientation', v_format."orientation",
      'margins', v_format."margins", 'css', v_format."css", 'version', v_format."version", 'active', v_format."active",
      'createdAt', v_format."created_at", 'updatedAt', v_format."updated_at") || jsonb_build_object('letterhead', case when v_head."id" is null then null else jsonb_build_object('id', v_head."id", 'organizationId', v_head."tenant_id", 'legalEntityId', v_head."legal_entity_id", 'name', v_head."name",
      'logoPath', v_head."logo_path", 'senderName', v_head."sender_name", 'address', v_head."address", 'registration', v_head."registration",
      'taxId', v_head."tax_id", 'bank', v_head."bank", 'footer', v_head."footer", 'version', v_head."version", 'active', v_head."active",
      'createdAt', v_head."created_at", 'updatedAt', v_head."updated_at") end);
end;
$$;
revoke execute on function "better_supabase"."resolve_print_format"(uuid, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_print_format"(uuid, text, uuid, text, text) to authenticated, service_role;

-- Records a PDF that was made: the format and letterhead as they were, the
-- hash of the HTML and of the PDF, and where the file is stored (a storage
-- path, never a URL). The row never changes, so a later edit of the letterhead
-- leaves it as issued.
create or replace function "better_supabase"."record_printed_document"(tenant uuid, document_type text, document_id text, html_hash text, pdf_hash text, pdf_path text default null, byte_size bigint default null, renderer text default null, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_resolved jsonb;
  v_row "better_supabase"."printed_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_printed_document.tenant, 'print_formats.print'), false)) then
    raise exception 'not allowed to print documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  v_resolved := "better_supabase"."resolve_print_format"(record_printed_document.tenant, record_printed_document.document_type, record_printed_document.legal_entity_id, record_printed_document.locale, record_printed_document.name);
  insert into "better_supabase"."printed_documents" ("tenant_id", "document_type", "document_id", "legal_entity_id", "locale", "format_id", "format_version", "format", "letterhead", "html_hash", "pdf_hash", "pdf_path", "byte_size", "renderer")
  values (record_printed_document.tenant, record_printed_document.document_type, record_printed_document.document_id, record_printed_document.legal_entity_id, record_printed_document.locale,
    (v_resolved ->> 'id')::uuid, (v_resolved ->> 'version')::integer, v_resolved - 'letterhead', v_resolved -> 'letterhead',
    record_printed_document.html_hash, record_printed_document.pdf_hash, nullif(record_printed_document.pdf_path, ''), record_printed_document.byte_size, nullif(record_printed_document.renderer, ''))
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'legalEntityId', v_row."legal_entity_id", 'locale', v_row."locale", 'formatId', v_row."format_id", 'formatVersion', v_row."format_version",
      'format', v_row."format", 'letterhead', v_row."letterhead", 'htmlHash', v_row."html_hash", 'pdfPath', v_row."pdf_path",
      'pdfHash', v_row."pdf_hash", 'byteSize', v_row."byte_size"::text, 'renderer', v_row."renderer",
      'printedBy', v_row."printed_by", 'printedAt', v_row."printed_at");
end;
$$;
revoke execute on function "better_supabase"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) to authenticated, service_role;

-- The PDFs made for a document, latest first. The first one is the issued
-- document: print it again from its own format and letterhead snapshots.
create or replace function "better_supabase"."list_printed_documents"(tenant uuid, document_type text default null, document_id text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_printed_documents.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read printed documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'documentType', y."document_type", 'documentId', y."document_id",
      'legalEntityId', y."legal_entity_id", 'locale', y."locale", 'formatId', y."format_id", 'formatVersion', y."format_version",
      'format', y."format", 'letterhead', y."letterhead", 'htmlHash', y."html_hash", 'pdfPath', y."pdf_path",
      'pdfHash', y."pdf_hash", 'byteSize', y."byte_size"::text, 'renderer', y."renderer",
      'printedBy', y."printed_by", 'printedAt', y."printed_at") order by y."printed_at" desc, y."id")
    from (
      select * from "better_supabase"."printed_documents" x
      where x."tenant_id" = list_printed_documents.tenant
        and (list_printed_documents.document_type is null or x."document_type" = list_printed_documents.document_type)
        and (list_printed_documents.document_id is null or x."document_id" = list_printed_documents.document_id)
      order by x."printed_at" desc, x."id"
      limit least(greatest(coalesce(list_printed_documents.max_rows, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_printed_documents"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_printed_documents"(uuid, text, text, integer) to authenticated, service_role;

-- Printed documents are append-only.
create or replace function "better_supabase"."printed_documents_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'printed documents never change: print the document again instead' using errcode = 'PT409', hint = 'PRINT_FORMATS_APPEND_ONLY';
end;
$$;
revoke execute on function "better_supabase"."printed_documents_guard"() from public, anon, authenticated;
create trigger "bsb_printed_documents_guard" before update or delete on "better_supabase"."printed_documents"
  for each row execute function "better_supabase"."printed_documents_guard"('tenant_id');

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."letterheads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."letterheads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."letterheads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."letterheads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."print_formats" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."print_formats" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."print_formats" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."print_formats" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."printed_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."printed_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."printed_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."printed_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."letterheads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."print_formats"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What print-formats declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_print_formats"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"print-formats","level":5,"operations":{"read":"print_formats.read","manage":"print_formats.manage","print":"print_formats.print"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_print_formats"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_print_formats"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block-data print-formats
-- @bsb-hash sha256:f3021263e4037a282814f5c507eb5d8b951c0c2a8e57d3a25ddd38e43b6813cb
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('print-formats', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block print-formats@1 managed
-- @bsb-hash sha256:b0f8bace6023a8ce743f9a96a3c5dc8f583d97de7207bb19fc9bca783a792089
-- Letterheads per legal entity, print formats per document type, entity and locale with paper, margins and CSS, and a record of every PDF that was made with the format and letterhead as they were, so editing a letterhead never changes a document that was already issued.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Print formats: a letterhead per legal entity, a format per document type,
-- entity and locale, and the record of every PDF that was made, with the
-- letterhead and format as they were.

-- The letterhead of a legal entity (null for the organization): the sender,
-- registration and tax numbers, bank details and footer that print on every
-- document, and the path of the logo in storage.
create table "better_supabase"."letterheads" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "legal_entity_id" uuid,
  "name" text not null default 'default' constraint bsb_letterheads_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$'),
  "logo_path" text constraint bsb_letterheads_logo_path_check check ("logo_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'),
  "sender_name" text constraint bsb_letterheads_sender_name_check check (length("sender_name") <= 200),
  "address" text constraint bsb_letterheads_address_check check (length("address") <= 1000),
  "registration" text constraint bsb_letterheads_registration_check check (length("registration") <= 200),
  "tax_id" text constraint bsb_letterheads_tax_id_check check (length("tax_id") <= 100),
  "bank" text constraint bsb_letterheads_bank_check check (length("bank") <= 500),
  "footer" text constraint bsb_letterheads_footer_check check (length("footer") <= 2000),
  "version" integer not null default 1 constraint bsb_letterheads_version_check check ("version" >= 1),
  "active" boolean not null default true,
  "created_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("org_id", "legal_entity_id") references "better_supabase"."legal_entities" ("org_id", "id") on delete restrict
);
create unique index "letterheads_slot_idx" on "better_supabase"."letterheads" ("org_id", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid));
create index "letterheads_entity_idx" on "better_supabase"."letterheads" ("org_id", "legal_entity_id") where "legal_entity_id" is not null;
create index "letterheads_created_by_idx" on "better_supabase"."letterheads" ("created_by") where "created_by" is not null;
alter table "better_supabase"."letterheads" enable row level security;
revoke all on "better_supabase"."letterheads" from public, anon, authenticated;
grant select on "better_supabase"."letterheads" to authenticated;
grant all on "better_supabase"."letterheads" to service_role;
create policy bsb_letterheads_read on "better_supabase"."letterheads"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- How a document type prints for a legal entity (null for the organization)
-- and a locale (null for any): the letterhead, the paper, the margins in
-- millimetres and extra CSS.
create table "better_supabase"."print_formats" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "legal_entity_id" uuid,
  "document_type" text not null constraint bsb_print_formats_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "locale" text constraint bsb_print_formats_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  "name" text not null default 'default' constraint bsb_print_formats_name_check check ("name" ~ '^[a-z][a-z0-9_-]{0,63}$'),
  "letterhead_id" uuid references "better_supabase"."letterheads" ("id") on delete restrict,
  "paper" text not null default 'A4' constraint bsb_print_formats_paper_check check ("paper" in ('A4', 'A5', 'Letter', 'Legal')),
  "orientation" text not null default 'portrait' constraint bsb_print_formats_orientation_check check ("orientation" in ('portrait', 'landscape')),
  "margins" jsonb not null default '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb constraint bsb_print_formats_margins_check check (jsonb_typeof("margins") = 'object'),
  "css" text constraint bsb_print_formats_css_check check (length("css") <= 20000),
  "version" integer not null default 1 constraint bsb_print_formats_version_check check ("version" >= 1),
  "active" boolean not null default true,
  "created_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  foreign key ("org_id", "legal_entity_id") references "better_supabase"."legal_entities" ("org_id", "id") on delete restrict
);
create unique index "print_formats_slot_idx" on "better_supabase"."print_formats" ("org_id", "document_type", "name", coalesce("legal_entity_id", '00000000-0000-0000-0000-000000000000'::uuid), coalesce("locale", ''));
create index "print_formats_letterhead_idx" on "better_supabase"."print_formats" ("letterhead_id") where "letterhead_id" is not null;
create index "print_formats_entity_idx" on "better_supabase"."print_formats" ("org_id", "legal_entity_id") where "legal_entity_id" is not null;
create index "print_formats_created_by_idx" on "better_supabase"."print_formats" ("created_by") where "created_by" is not null;
alter table "better_supabase"."print_formats" enable row level security;
revoke all on "better_supabase"."print_formats" from public, anon, authenticated;
grant select on "better_supabase"."print_formats" to authenticated;
grant all on "better_supabase"."print_formats" to service_role;
create policy bsb_print_formats_read on "better_supabase"."print_formats"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- A PDF that was made: the format and letterhead as they were (copies, so a
-- later edit leaves them alone), the SHA-256 of the HTML and of the PDF, and
-- the path of the file in storage. Rows never change.
create table "better_supabase"."printed_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "document_type" text not null constraint bsb_printed_documents_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_printed_documents_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "legal_entity_id" uuid,
  "locale" text constraint bsb_printed_documents_locale_check check ("locale" is null or "locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  "format_id" uuid,
  "format_version" integer not null,
  "format" jsonb not null constraint bsb_printed_documents_format_check check (jsonb_typeof("format") = 'object'),
  "letterhead" jsonb constraint bsb_printed_documents_letterhead_check check ("letterhead" is null or jsonb_typeof("letterhead") = 'object'),
  "html_hash" text not null constraint bsb_printed_documents_html_hash_check check ("html_hash" ~ '^[0-9a-f]{64}$'),
  "pdf_hash" text not null constraint bsb_printed_documents_pdf_hash_check check ("pdf_hash" ~ '^[0-9a-f]{64}$'),
  "pdf_path" text constraint bsb_printed_documents_pdf_path_check check ("pdf_path" ~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'),
  "byte_size" bigint constraint bsb_printed_documents_byte_size_check check ("byte_size" is null or "byte_size" >= 0),
  "renderer" text constraint bsb_printed_documents_renderer_check check (length("renderer") <= 100),
  "printed_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "printed_at" timestamptz not null default now()
);
create index "printed_documents_document_idx" on "better_supabase"."printed_documents" ("org_id", "document_type", "document_id", "printed_at" desc);
create index "printed_documents_printed_by_idx" on "better_supabase"."printed_documents" ("printed_by") where "printed_by" is not null;
alter table "better_supabase"."printed_documents" enable row level security;
revoke all on "better_supabase"."printed_documents" from public, anon, authenticated;
grant select on "better_supabase"."printed_documents" to authenticated;
grant all on "better_supabase"."printed_documents" to service_role;
create policy bsb_printed_documents_read on "better_supabase"."printed_documents"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))));

-- Saves the letterhead of a legal entity (null for the organization) under a
-- name. Changing any field raises the version; saving the same content again
-- returns the row as it is. fields: { logoPath, senderName, address,
-- registration, taxId, bank, footer, active, expectedVersion }. expectedVersion
-- is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "better_supabase"."upsert_letterhead"(tenant uuid, name text default 'default', legal_entity_id uuid default null, fields jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(upsert_letterhead.name), ''), 'default');
  v_fields jsonb := coalesce(upsert_letterhead.fields, '{}'::jsonb);
  v_row "better_supabase"."letterheads"%rowtype;
  v_new "better_supabase"."letterheads"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_letterhead.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('letterheads:' || upsert_letterhead.tenant::text, 0));
  select * into v_row from "better_supabase"."letterheads" x
    where x."org_id" = upsert_letterhead.tenant and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_letterhead.legal_entity_id;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the letterhead changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'logoPath' then v_new."logo_path" := nullif(v_fields ->> 'logoPath', ''); end if;
    if v_fields ? 'senderName' then v_new."sender_name" := nullif(v_fields ->> 'senderName', ''); end if;
    if v_fields ? 'address' then v_new."address" := nullif(v_fields ->> 'address', ''); end if;
    if v_fields ? 'registration' then v_new."registration" := nullif(v_fields ->> 'registration', ''); end if;
    if v_fields ? 'taxId' then v_new."tax_id" := nullif(v_fields ->> 'taxId', ''); end if;
    if v_fields ? 'bank' then v_new."bank" := nullif(v_fields ->> 'bank', ''); end if;
    if v_fields ? 'footer' then v_new."footer" := nullif(v_fields ->> 'footer', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "better_supabase"."letterheads" x set
      "logo_path" = v_new."logo_path", "sender_name" = v_new."sender_name", "address" = v_new."address",
      "registration" = v_new."registration", "tax_id" = v_new."tax_id", "bank" = v_new."bank",
      "footer" = v_new."footer", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."letterheads" ("org_id", "legal_entity_id", "name", "logo_path", "sender_name", "address", "registration", "tax_id", "bank", "footer", "active")
    values (upsert_letterhead.tenant, upsert_letterhead.legal_entity_id, v_name, nullif(v_fields ->> 'logoPath', ''), nullif(v_fields ->> 'senderName', ''),
      nullif(v_fields ->> 'address', ''), nullif(v_fields ->> 'registration', ''), nullif(v_fields ->> 'taxId', ''), nullif(v_fields ->> 'bank', ''),
      nullif(v_fields ->> 'footer', ''), coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'legalEntityId', v_row."legal_entity_id", 'name', v_row."name",
      'logoPath', v_row."logo_path", 'senderName', v_row."sender_name", 'address', v_row."address", 'registration', v_row."registration",
      'taxId', v_row."tax_id", 'bank', v_row."bank", 'footer', v_row."footer", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_letterhead"(uuid, text, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_letterhead"(uuid, text, uuid, jsonb) to authenticated, service_role;

-- Saves the print format of a slot: a document type, a legal entity (null for
-- the organization), a locale (null for any) and a name. fields: {
-- letterheadId, paper, orientation, margins, css, active, expectedVersion }.
-- expectedVersion is the updatedAt the caller read; a changed row raises STALE_WRITE.
create or replace function "better_supabase"."upsert_print_format"(tenant uuid, document_type text, fields jsonb default '{}', legal_entity_id uuid default null, locale text default null, name text default 'default')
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
  v_row "better_supabase"."print_formats"%rowtype;
  v_new "better_supabase"."print_formats"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_print_format.tenant, 'print_formats.manage'), false)) then
    raise exception 'not allowed to manage print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  if jsonb_typeof(v_fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'PRINT_FORMATS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('print_formats:' || upsert_print_format.tenant::text, 0));
  select * into v_row from "better_supabase"."print_formats" x
    where x."org_id" = upsert_print_format.tenant and x."document_type" = upsert_print_format.document_type and x."name" = v_name
      and x."legal_entity_id" is not distinct from upsert_print_format.legal_entity_id
      and x."locale" is not distinct from v_locale;
  if v_fields ? 'expectedVersion' and (not found or v_row."updated_at" is distinct from (v_fields ->> 'expectedVersion')::timestamptz) then
    raise exception 'the print format changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if found then
    v_new := v_row;
    if v_fields ? 'letterheadId' then v_new."letterhead_id" := nullif(v_fields ->> 'letterheadId', '')::uuid; end if;
    if v_fields ? 'paper' then v_new."paper" := v_fields ->> 'paper'; end if;
    if v_fields ? 'orientation' then v_new."orientation" := v_fields ->> 'orientation'; end if;
    if v_fields ? 'margins' then v_new."margins" := v_fields -> 'margins'; end if;
    if v_fields ? 'css' then v_new."css" := nullif(v_fields ->> 'css', ''); end if;
    if v_fields ? 'active' then v_new."active" := (v_fields ->> 'active')::boolean; end if;
    if v_new is not distinct from v_row then
      return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
    end if;
    update "better_supabase"."print_formats" x set
      "letterhead_id" = v_new."letterhead_id", "paper" = v_new."paper", "orientation" = v_new."orientation",
      "margins" = v_new."margins", "css" = v_new."css", "active" = v_new."active",
      "version" = x."version" + 1, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."print_formats" ("org_id", "legal_entity_id", "document_type", "locale", "name", "letterhead_id", "paper", "orientation", "margins", "css", "active")
    values (upsert_print_format.tenant, upsert_print_format.legal_entity_id, upsert_print_format.document_type, v_locale, v_name,
      nullif(v_fields ->> 'letterheadId', '')::uuid, coalesce(v_fields ->> 'paper', 'A4'), coalesce(v_fields ->> 'orientation', 'portrait'),
      coalesce(v_fields -> 'margins', '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb), nullif(v_fields ->> 'css', ''),
      coalesce((v_fields ->> 'active')::boolean, true))
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'legalEntityId', v_row."legal_entity_id", 'documentType', v_row."document_type",
      'locale', v_row."locale", 'name', v_row."name", 'letterheadId', v_row."letterhead_id", 'paper', v_row."paper", 'orientation', v_row."orientation",
      'margins', v_row."margins", 'css', v_row."css", 'version', v_row."version", 'active', v_row."active",
      'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."upsert_print_format"(uuid, text, jsonb, uuid, text, text) to authenticated, service_role;

-- The letterheads of an organization, entity ones first.
create or replace function "better_supabase"."list_letterheads"(tenant uuid, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_letterheads.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read letterheads' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'legalEntityId', x."legal_entity_id", 'name', x."name",
      'logoPath', x."logo_path", 'senderName', x."sender_name", 'address', x."address", 'registration', x."registration",
      'taxId', x."tax_id", 'bank', x."bank", 'footer', x."footer", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."legal_entity_id" nulls last, x."name")
    from "better_supabase"."letterheads" x
    where x."org_id" = list_letterheads.tenant
      and (list_letterheads.legal_entity_id is null or x."legal_entity_id" = list_letterheads.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_letterheads"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_letterheads"(uuid, uuid) to authenticated, service_role;

-- The print formats of an organization by document type, entity and locale.
create or replace function "better_supabase"."list_print_formats"(tenant uuid, document_type text default null, legal_entity_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_print_formats.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'legalEntityId', x."legal_entity_id", 'documentType', x."document_type",
      'locale', x."locale", 'name', x."name", 'letterheadId', x."letterhead_id", 'paper', x."paper", 'orientation', x."orientation",
      'margins', x."margins", 'css', x."css", 'version', x."version", 'active', x."active",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."document_type", x."name", x."legal_entity_id" nulls first, x."locale" nulls first)
    from "better_supabase"."print_formats" x
    where x."org_id" = list_print_formats.tenant
      and (list_print_formats.document_type is null or x."document_type" = list_print_formats.document_type)
      and (list_print_formats.legal_entity_id is null or x."legal_entity_id" = list_print_formats.legal_entity_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_print_formats"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."list_print_formats"(uuid, text, uuid) to authenticated, service_role;

-- The format a document prints with, and its letterhead. The entity's own
-- format beats the organization's, and inside each the exact locale beats a
-- format for any locale. The letterhead is the format's, else the entity's
-- 'default' one, else the organization's.
create or replace function "better_supabase"."resolve_print_format"(tenant uuid, document_type text, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_name text := coalesce(nullif(btrim(resolve_print_format.name), ''), 'default');
  v_format "better_supabase"."print_formats"%rowtype;
  v_head "better_supabase"."letterheads"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_print_format.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read print formats' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  select * into v_format from "better_supabase"."print_formats" x
    where x."org_id" = resolve_print_format.tenant and x."document_type" = resolve_print_format.document_type
      and x."name" = v_name and x."active"
      and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      and (x."locale" is null or x."locale" = resolve_print_format.locale)
    order by (x."legal_entity_id" is null), (x."locale" is null)
    limit 1;
  if not found then
    raise exception 'no print format for this document type' using errcode = 'P0002', hint = 'PRINT_FORMATS_FORMAT_NOT_FOUND';
  end if;
  if v_format."letterhead_id" is not null then
    select * into v_head from "better_supabase"."letterheads" x where x."id" = v_format."letterhead_id";
  else
    select * into v_head from "better_supabase"."letterheads" x
      where x."org_id" = resolve_print_format.tenant and x."name" = 'default' and x."active"
        and (x."legal_entity_id" is null or x."legal_entity_id" = resolve_print_format.legal_entity_id)
      order by (x."legal_entity_id" is null)
      limit 1;
  end if;
  return jsonb_build_object('id', v_format."id", 'organizationId', v_format."org_id", 'legalEntityId', v_format."legal_entity_id", 'documentType', v_format."document_type",
      'locale', v_format."locale", 'name', v_format."name", 'letterheadId', v_format."letterhead_id", 'paper', v_format."paper", 'orientation', v_format."orientation",
      'margins', v_format."margins", 'css', v_format."css", 'version', v_format."version", 'active', v_format."active",
      'createdAt', v_format."created_at", 'updatedAt', v_format."updated_at") || jsonb_build_object('letterhead', case when v_head."id" is null then null else jsonb_build_object('id', v_head."id", 'organizationId', v_head."org_id", 'legalEntityId', v_head."legal_entity_id", 'name', v_head."name",
      'logoPath', v_head."logo_path", 'senderName', v_head."sender_name", 'address', v_head."address", 'registration', v_head."registration",
      'taxId', v_head."tax_id", 'bank', v_head."bank", 'footer', v_head."footer", 'version', v_head."version", 'active', v_head."active",
      'createdAt', v_head."created_at", 'updatedAt', v_head."updated_at") end);
end;
$$;
revoke execute on function "better_supabase"."resolve_print_format"(uuid, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_print_format"(uuid, text, uuid, text, text) to authenticated, service_role;

-- Records a PDF that was made: the format and letterhead as they were, the
-- hash of the HTML and of the PDF, and where the file is stored (a storage
-- path, never a URL). The row never changes, so a later edit of the letterhead
-- leaves it as issued.
create or replace function "better_supabase"."record_printed_document"(tenant uuid, document_type text, document_id text, html_hash text, pdf_hash text, pdf_path text default null, byte_size bigint default null, renderer text default null, legal_entity_id uuid default null, locale text default null, name text default 'default')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_resolved jsonb;
  v_row "better_supabase"."printed_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', record_printed_document.tenant, 'print_formats.print'), false)) then
    raise exception 'not allowed to print documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  v_resolved := "better_supabase"."resolve_print_format"(record_printed_document.tenant, record_printed_document.document_type, record_printed_document.legal_entity_id, record_printed_document.locale, record_printed_document.name);
  insert into "better_supabase"."printed_documents" ("org_id", "document_type", "document_id", "legal_entity_id", "locale", "format_id", "format_version", "format", "letterhead", "html_hash", "pdf_hash", "pdf_path", "byte_size", "renderer")
  values (record_printed_document.tenant, record_printed_document.document_type, record_printed_document.document_id, record_printed_document.legal_entity_id, record_printed_document.locale,
    (v_resolved ->> 'id')::uuid, (v_resolved ->> 'version')::integer, v_resolved - 'letterhead', v_resolved -> 'letterhead',
    record_printed_document.html_hash, record_printed_document.pdf_hash, nullif(record_printed_document.pdf_path, ''), record_printed_document.byte_size, nullif(record_printed_document.renderer, ''))
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'documentType', v_row."document_type", 'documentId', v_row."document_id",
      'legalEntityId', v_row."legal_entity_id", 'locale', v_row."locale", 'formatId', v_row."format_id", 'formatVersion', v_row."format_version",
      'format', v_row."format", 'letterhead', v_row."letterhead", 'htmlHash', v_row."html_hash", 'pdfPath', v_row."pdf_path",
      'pdfHash', v_row."pdf_hash", 'byteSize', v_row."byte_size"::text, 'renderer', v_row."renderer",
      'printedBy', v_row."printed_by", 'printedAt', v_row."printed_at");
end;
$$;
revoke execute on function "better_supabase"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."record_printed_document"(uuid, text, text, text, text, text, bigint, text, uuid, text, text) to authenticated, service_role;

-- The PDFs made for a document, latest first. The first one is the issued
-- document: print it again from its own format and letterhead snapshots.
create or replace function "better_supabase"."list_printed_documents"(tenant uuid, document_type text default null, document_id text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_printed_documents.tenant, 'print_formats.read'), false)) then
    raise exception 'not allowed to read printed documents' using errcode = '42501', hint = 'PRINT_FORMATS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'documentType', y."document_type", 'documentId', y."document_id",
      'legalEntityId', y."legal_entity_id", 'locale', y."locale", 'formatId', y."format_id", 'formatVersion', y."format_version",
      'format', y."format", 'letterhead', y."letterhead", 'htmlHash', y."html_hash", 'pdfPath', y."pdf_path",
      'pdfHash', y."pdf_hash", 'byteSize', y."byte_size"::text, 'renderer', y."renderer",
      'printedBy', y."printed_by", 'printedAt', y."printed_at") order by y."printed_at" desc, y."id")
    from (
      select * from "better_supabase"."printed_documents" x
      where x."org_id" = list_printed_documents.tenant
        and (list_printed_documents.document_type is null or x."document_type" = list_printed_documents.document_type)
        and (list_printed_documents.document_id is null or x."document_id" = list_printed_documents.document_id)
      order by x."printed_at" desc, x."id"
      limit least(greatest(coalesce(list_printed_documents.max_rows, 50), 1), 500)
    ) y
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_printed_documents"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_printed_documents"(uuid, text, text, integer) to authenticated, service_role;

-- Printed documents are append-only.
create or replace function "better_supabase"."printed_documents_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'printed documents never change: print the document again instead' using errcode = 'PT409', hint = 'PRINT_FORMATS_APPEND_ONLY';
end;
$$;
revoke execute on function "better_supabase"."printed_documents_guard"() from public, anon, authenticated;
create trigger "bsb_printed_documents_guard" before update or delete on "better_supabase"."printed_documents"
  for each row execute function "better_supabase"."printed_documents_guard"('org_id');

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."letterheads" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."letterheads" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."letterheads" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."letterheads" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."print_formats" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."print_formats" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."print_formats" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."print_formats" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."printed_documents" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('print_formats.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."printed_documents" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."printed_documents" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."printed_documents" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."letterheads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."print_formats"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What print-formats declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_print_formats"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"print-formats","level":5,"operations":{"read":"print_formats.read","manage":"print_formats.manage","print":"print_formats.print"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_print_formats"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_print_formats"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_195_print_formats.sql
-- better-supabase module: print-formats
-- @bsb-block-data print-formats
-- @bsb-hash sha256:f3021263e4037a282814f5c507eb5d8b951c0c2a8e57d3a25ddd38e43b6813cb
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('print-formats', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
