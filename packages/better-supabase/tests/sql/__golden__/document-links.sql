-- ==== alone: schema supabase/schemas/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block document-links@2 managed
-- @bsb-hash sha256:a2c903c40b21a61c33914d6bca3151957a1489f7c09fdef2db586c42900db8be
-- Links between documents with the open quantity of every source line: copy a quote to an order, an order to a delivery or an invoice in parts, refuse a copy that takes more than a line has left, hand the quantity back when the copy is cancelled, refuse to cancel a document while a live copy of it exists, and close a document without a ledger or stock effect instead of cancelling it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Document links: which document was copied from which, line by line, with
-- the open quantity of every source line. A link that would take more than a
-- line has left is refused, cancelling a document fails while a live copy of
-- it exists, and closing a document stops further copies without touching
-- the ledger or stock.

-- A link from a source document to the document made from it, and for a line
-- the quantity it takes. It is the one store of lineage (ADR 1422). Links are append-only: a cancelled target releases
-- its links, which hands the quantity back to the source line.
create table "better_supabase"."document_links" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source_type" text not null constraint bsb_document_links_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "source_id" text not null constraint bsb_document_links_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200),
  "source_line_id" text constraint bsb_document_links_source_line_id_check check ("source_line_id" is null or length("source_line_id") >= 1 and length("source_line_id") <= 200),
  "target_type" text not null constraint bsb_document_links_target_type_check check ("target_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "target_id" text not null constraint bsb_document_links_target_id_check check (length("target_id") >= 1 and length("target_id") <= 200),
  "target_line_id" text constraint bsb_document_links_target_line_id_check check ("target_line_id" is null or length("target_line_id") >= 1 and length("target_line_id") <= 200),
  -- What the target line takes from the source line; null for a header link.
  "quantity" numeric constraint bsb_document_links_quantity_check check ("quantity" is null or "quantity" > 0),
  -- An amount in minor units, such as the share of a fee quote that was billed.
  "amount" bigint constraint bsb_document_links_amount_check check ("amount" is null or "amount" >= 0),
  -- copy: the target took the source's place or part of it, so the source can't
  -- be cancelled while the copy is live. lineage: only where it came from.
  "kind" text not null default 'copy' constraint bsb_document_links_kind_check check ("kind" in ('copy', 'lineage')),
  "created_by" uuid default auth.uid(),
  "created_at" timestamptz not null default now(),
  "released_at" timestamptz,
  "released_by" uuid,
  "release_reason" text constraint bsb_document_links_release_reason_check check ("release_reason" is null or length("release_reason") <= 2000),
  constraint bsb_document_links_check check (("source_line_id" is null) = ("quantity" is null)),
  constraint bsb_document_links_check1 check (not ("source_type" = "target_type" and "source_id" = "target_id")),
  constraint bsb_document_links_check2 check ("source_line_id" is null or "kind" = 'copy')
);
create index "document_links_source_idx" on "better_supabase"."document_links" ("tenant_id", "source_type", "source_id");
create index "document_links_target_idx" on "better_supabase"."document_links" ("tenant_id", "target_type", "target_id");
create index "document_links_line_idx" on "better_supabase"."document_links" ("source_type", "source_line_id") where "source_line_id" is not null and "released_at" is null;
alter table "better_supabase"."document_links" enable row level security;
revoke all on "better_supabase"."document_links" from public, anon, authenticated;
grant select on "better_supabase"."document_links" to authenticated;
grant all on "better_supabase"."document_links" to service_role;
create policy bsb_document_links_read on "better_supabase"."document_links"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- A document closed without a ledger or stock effect: no more copies are made
-- from it, and the ones already made stay. It can be reopened.
create table "better_supabase"."document_closures" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_document_closures_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_document_closures_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "closed_at" timestamptz not null default now(),
  "closed_by" uuid,
  "close_reason" text constraint bsb_document_closures_close_reason_check check ("close_reason" is null or length("close_reason") <= 2000),
  "reopened_at" timestamptz,
  "reopened_by" uuid,
  unique ("document_type", "document_id")
);
create index "document_closures_tenant_idx" on "better_supabase"."document_closures" ("tenant_id", "document_type");
alter table "better_supabase"."document_closures" enable row level security;
revoke all on "better_supabase"."document_closures" from public, anon, authenticated;
grant select on "better_supabase"."document_closures" to authenticated;
grant all on "better_supabase"."document_closures" to service_role;
create policy bsb_document_closures_read on "better_supabase"."document_closures"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- The tenant of a document type's header row, when blocks.document-links.on
-- names its table. A row that isn't there reads as null.
create or replace function "better_supabase"."link_header_tenant"(doc_type text, doc_id text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin

  return null;
end;
$$;
revoke execute on function "better_supabase"."link_header_tenant"(text, text) from public, anon, authenticated;

-- A source line's quantity, locked for update so two copies of one line queue.
create or replace function "better_supabase"."link_line_quantity"(doc_type text, doc_id text, line_id text)
returns numeric
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
begin

  raise exception 'this document type has no lines in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_LINES_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."link_line_quantity"(text, text, text) from public, anon, authenticated;

create or replace function "better_supabase"."link_tolerance"(doc_type text)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
begin

  return 0;
end;
$$;
revoke execute on function "better_supabase"."link_tolerance"(text) from public, anon, authenticated;

-- Calls the app's function that creates a draft of the target type, as the
-- caller: the app's own checks and row level security decide what it may make.
-- copy_document is the way in, and it checks the link permission first.
create or replace function "better_supabase"."build_target"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb, params jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin

  raise exception 'this document type has no build function in blocks.document-links.on: create the draft yourself and call link_documents' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_MISSING';
end;
$$;
revoke execute on function "better_supabase"."build_target"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."build_target"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Raises while an approval request for the document is pending.
create or replace function "better_supabase"."assert_document_not_pending"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  null;
end;
$$;
revoke execute on function "better_supabase"."assert_document_not_pending"(uuid, text, text) from public, anon, authenticated;

-- Raises unless the document may be copied from or closed: it is not closed,
-- and no approval request for it is pending.
create or replace function "better_supabase"."assert_document_openable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."document_closures" x
    where x."document_type" = assert_document_openable.doc_type and x."document_id" = assert_document_openable.doc_id and x."reopened_at" is null
  ) then
    raise exception 'this document is closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_CLOSED';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_openable.tenant, assert_document_openable.doc_type, assert_document_openable.doc_id);
end;
$$;
revoke execute on function "better_supabase"."assert_document_openable"(uuid, text, text) from public, anon, authenticated;

-- Cancel is refused while a live copy of this document exists. A lineage link
-- (a payment of an order, a task from a case) takes nothing from it and does
-- not hold it. A document pending approval can't be cancelled either.
create or replace function "better_supabase"."assert_document_cancellable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."document_links" x
    where x."tenant_id" = assert_document_cancellable.tenant and x."source_type" = assert_document_cancellable.doc_type
      and x."source_id" = assert_document_cancellable.doc_id and x."kind" = 'copy' and x."released_at" is null
  ) then
    raise exception 'a live document was copied from this one: cancel that first, or close this document' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_LIVE';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_cancellable.tenant, assert_document_cancellable.doc_type, assert_document_cancellable.doc_id);
end;
$$;
revoke execute on function "better_supabase"."assert_document_cancellable"(uuid, text, text) from public, anon, authenticated;

-- Returns the quantities a cancelled document had taken from its sources.
create or replace function "better_supabase"."release_links_for"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_count integer := 0;
begin
  for v_link in
    update "better_supabase"."document_links" x set "released_at" = now(), "released_by" = auth.uid(), "release_reason" = nullif(trim(release_links_for.reason), '')
      where x."tenant_id" = release_links_for.tenant and x."target_type" = release_links_for.doc_type
        and x."target_id" = release_links_for.doc_id and x."released_at" is null
      returning x.*
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."release_links_for"(uuid, text, text, text) from public, anon, authenticated;

-- Links are append-only: only a live link's release columns change, once.
create or replace function "better_supabase"."document_links_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'document links are append-only: release one instead of deleting it' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  if old."released_at" is not null
    or (to_jsonb(new) - 'released_at' - 'released_by' - 'release_reason')
      is distinct from (to_jsonb(old) - 'released_at' - 'released_by' - 'release_reason') then
    raise exception 'document links are append-only: only a live link can be released, once' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_guard"() from public, anon, authenticated;

-- A link to a source line can't take more than the line's quantity, with the
-- type's tolerance, over its live links to documents of the same type: an
-- order line is delivered in full and invoiced in full, and neither takes from
-- the other. The line is locked first, so two copies made at once queue
-- instead of both passing.
create or replace function "better_supabase"."document_links_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
  v_header uuid;
  v_used numeric;
begin
  v_header := "better_supabase"."link_header_tenant"(new."source_type", new."source_id");
  if v_header is not null and v_header is distinct from new."tenant_id" then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  if new."source_line_id" is not null and new."released_at" is null then
    v_quantity := "better_supabase"."link_line_quantity"(new."source_type", new."source_id", new."source_line_id");
    if v_quantity is null then
      raise exception 'the source line is not a line of the source document' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_LINE_NOT_FOUND';
    end if;
    select coalesce(sum(x."quantity"), 0) into v_used from "better_supabase"."document_links" x
      where x."source_type" = new."source_type" and x."source_line_id" = new."source_line_id" and x."target_type" = new."target_type" and x."released_at" is null;
    if v_used + new."quantity" > v_quantity * (1 + "better_supabase"."link_tolerance"(new."source_type")) then
      raise exception 'the line has less left than this link takes: copy no more than its open quantity' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_OVER_QUANTITY';
    end if;
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_check"() from public, anon, authenticated;

-- Row trigger on a header table: a status change to cancelled fails while a
-- live document was copied from it, and otherwise hands the quantities it
-- had taken back to its sources. Arguments: type, id, tenant and status
-- columns, a json list of cancelled statuses.
create or replace function "better_supabase"."document_links_cancel_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb := to_jsonb(old);
  v_new jsonb := to_jsonb(new);
  v_values jsonb := tg_argv[4]::jsonb;
  v_id text := v_new ->> tg_argv[1];
  v_tenant uuid := (v_new ->> tg_argv[2])::uuid;
begin
  if v_values ? (v_new ->> tg_argv[3]) and not (v_values ? (v_old ->> tg_argv[3])) then
    perform "better_supabase"."assert_document_cancellable"(v_tenant, tg_argv[0], v_id);
    perform "better_supabase"."release_links_for"(v_tenant, tg_argv[0], v_id, 'document cancelled');
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_cancel_guard"() from public, anon, authenticated;
create trigger "bsb_document_links_guard" before update or delete on "better_supabase"."document_links"
  for each row execute function "better_supabase"."document_links_guard"();
create trigger "bsb_document_links_check" before insert on "better_supabase"."document_links"
  for each row execute function "better_supabase"."document_links_check"();


-- The lines of a document with what was copied and what is open for copies to
-- target_type. Without one, what the type that took the most has taken.

create or replace function "better_supabase"."get_document_lines"(tenant uuid, doc_type text, doc_id text, target_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_header uuid;
begin
  if not false then
    raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(get_document_lines.doc_type, get_document_lines.doc_id);
  if v_header is distinct from get_document_lines.tenant or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_lines.tenant, 'document_links.read'), false))
    or get_document_lines.doc_type = any ("better_supabase"."hidden_document_types"(get_document_lines.tenant)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;

  raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."get_document_lines"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."get_document_lines"(uuid, text, text, text) to authenticated, service_role;

-- Records that a document was made from another: the lines it took with their
-- quantities, or the two headers. Every conversion of the installed blocks
-- calls it in its own transaction, after its own permission check, and so does
-- link_documents. kind copy holds the source: it must be open, and it can't be
-- cancelled while the copy is live. kind lineage only remembers where the
-- document came from, and adds nothing to a pair that is linked already. A pair
-- of headers is linked once.
create or replace function "better_supabase"."record_document_flow"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy', amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_line jsonb;
  v_made jsonb := '[]'::jsonb;
begin
  if record_document_flow.kind = 'copy' then
    perform "better_supabase"."assert_document_openable"(record_document_flow.tenant, record_document_flow.source_type, record_document_flow.source_id);
  end if;
  if record_document_flow.lines is null or jsonb_array_length(record_document_flow.lines) = 0 then
    select * into v_link from "better_supabase"."document_links" x
    where x."tenant_id" = record_document_flow.tenant and x."source_type" = record_document_flow.source_type and x."source_id" = record_document_flow.source_id
      and x."target_type" = record_document_flow.target_type and x."target_id" = record_document_flow.target_id
      and x."released_at" is null
      and (record_document_flow.kind = 'lineage' or (x."source_line_id" is null and x."kind" = 'copy'))
    limit 1;
    if found then
      return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
    end if;
    insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, null, record_document_flow.target_type, record_document_flow.target_id, null, null, record_document_flow.amount, record_document_flow.kind)
      returning * into v_link;
    null;
    return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
  end if;
  for v_line in select e from jsonb_array_elements(record_document_flow.lines) e loop
    insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, nullif(v_line ->> 'sourceLineId', ''), record_document_flow.target_type, record_document_flow.target_id, nullif(v_line ->> 'targetLineId', ''),
        nullif(v_line ->> 'quantity', '')::numeric, nullif(v_line ->> 'amount', '')::bigint, record_document_flow.kind)
      returning * into v_link;
    null;
    v_made := v_made || jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason");
  end loop;
  return v_made;
end;
$$;
revoke execute on function "better_supabase"."record_document_flow"(uuid, text, text, text, text, jsonb, text, bigint) from public, anon, authenticated;

-- Links existing documents: header to header, or line to line with the
-- quantity each line takes. Each line is { sourceLineId, targetLineId?,
-- quantity, amount? }; without lines the link is between the headers. kind
-- lineage only records where the target came from and takes no lines.

create or replace function "better_supabase"."link_documents"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_header uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', link_documents.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to link documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if link_documents.lines is not null and jsonb_typeof(link_documents.lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if coalesce(link_documents.kind, '') not in ('copy', 'lineage') or (link_documents.kind = 'lineage' and link_documents.lines is not null) then
    raise exception 'kind is copy or lineage, and lineage takes no lines' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_header := "better_supabase"."link_header_tenant"(link_documents.source_type, link_documents.source_id);
  if v_header is not null and v_header <> link_documents.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  return "better_supabase"."record_document_flow"(link_documents.tenant, link_documents.source_type, link_documents.source_id, link_documents.target_type, link_documents.target_id, link_documents.lines, link_documents.kind);
end;
$$;
revoke execute on function "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) to authenticated, service_role;

-- Copy to: makes a draft of the target type with the chosen quantities, by
-- the build function of blocks.document-links.on, and writes the links in the
-- same transaction. Without lines it copies every line's open quantity. It
-- runs as the caller, so the build function creates the draft under the
-- caller's own row level security; the links go through link_documents.
create or replace function "better_supabase"."copy_document"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb default null, params jsonb default '{}')
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_lines jsonb;
  v_result jsonb;
  v_target text;
  v_links jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', copy_document.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to copy documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_lines := copy_document.lines;
  if v_lines is null then
    select coalesce(jsonb_agg(jsonb_build_object('sourceLineId', e ->> 'sourceLineId', 'quantity', e ->> 'open')), '[]'::jsonb) into v_lines
      from jsonb_array_elements("better_supabase"."get_document_lines"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type)) e
      where (e ->> 'open')::numeric > 0;
  elsif jsonb_typeof(v_lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_result := "better_supabase"."build_target"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_lines, coalesce(copy_document.params, '{}'::jsonb));
  v_target := v_result ->> 'id';
  if v_target is null then
    raise exception 'the build function returns { id, lines: [{ sourceLineId, targetLineId }] }' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_INVALID';
  end if;
  v_links := "better_supabase"."link_documents"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_target,
    (select jsonb_agg(l || jsonb_build_object('targetLineId', (
        select m ->> 'targetLineId' from jsonb_array_elements(coalesce(v_result -> 'lines', '[]'::jsonb)) m where m ->> 'sourceLineId' = l ->> 'sourceLineId' limit 1)))
      from jsonb_array_elements(v_lines) l));
  return jsonb_build_object('targetType', copy_document.target_type, 'targetId', v_target, 'links', v_links);
end;
$$;
revoke execute on function "better_supabase"."copy_document"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."copy_document"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Hands the quantities a target document took back to its sources, as when
-- the target is cancelled outside a status the module watches.
create or replace function "better_supabase"."release_document_links"(tenant uuid, target_type text, target_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', release_document_links.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to release document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  return "better_supabase"."release_links_for"(release_document_links.tenant, release_document_links.target_type, release_document_links.target_id, release_document_links.reason);
end;
$$;
revoke execute on function "better_supabase"."release_document_links"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."release_document_links"(uuid, text, text, text) to authenticated, service_role;

-- Closes a document: no more copies, no ledger or stock effect, the copies
-- already made stay as they are. A closed document can be reopened.
create or replace function "better_supabase"."close_document"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
  v_header uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', close_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to close documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(close_document.doc_type, close_document.doc_id);
  if v_header is not null and v_header <> close_document.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  perform "better_supabase"."assert_document_openable"(close_document.tenant, close_document.doc_type, close_document.doc_id);
  insert into "better_supabase"."document_closures" ("tenant_id", "document_type", "document_id", "close_reason", "closed_by")
    values (tenant, close_document.doc_type, close_document.doc_id, nullif(trim(close_document.reason), ''), auth.uid())
    on conflict ("document_type", "document_id") do update
      set "closed_at" = now(), "closed_by" = auth.uid(), "close_reason" = excluded."close_reason",
        "reopened_at" = null, "reopened_by" = null
    returning * into v_closure;
  null;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."close_document"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."close_document"(uuid, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."reopen_document"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', reopen_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to reopen documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  update "better_supabase"."document_closures" x set "reopened_at" = now(), "reopened_by" = auth.uid()
    where x."tenant_id" = reopen_document.tenant and x."document_type" = reopen_document.doc_type
      and x."document_id" = reopen_document.doc_id and x."reopened_at" is null
    returning * into v_closure;
  if not found then
    raise exception 'this document is not closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_NOT_CLOSED';
  end if;
  null;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."reopen_document"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."reopen_document"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."get_document_closure"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_closure.tenant, 'document_links.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  select * into v_closure from "better_supabase"."document_closures" x
    where x."tenant_id" = get_document_closure.tenant and x."document_type" = get_document_closure.doc_type and x."document_id" = get_document_closure.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', get_document_closure.tenant, 'documentType', get_document_closure.doc_type,
      'documentId', get_document_closure.doc_id, 'closed', false, 'closedAt', null, 'closedBy', null, 'closeReason', null,
      'reopenedAt', null, 'reopenedBy', null);
  end if;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."get_document_closure"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."get_document_closure"(uuid, text, text) to authenticated, service_role;

-- The document types of which the caller may read none in this organization.
create or replace function "better_supabase"."hidden_document_types"(tenant uuid)
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[] := '{}';
begin
  return v_hidden;
end;
$$;
revoke execute on function "better_supabase"."hidden_document_types"(uuid) from public, anon, authenticated;

-- Whether the caller can read this document of the organization. It runs as
-- the caller, so the document's own row level security answers. A type no
-- block owns and config.recordTypes does not name is never readable here, and
-- neither is a table the caller has no select on.
create or replace function "better_supabase"."document_readable"(tenant uuid, doc_type text, doc_id text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin

  return false;
exception when insufficient_privilege then
  return false;
end;
$$;
revoke execute on function "better_supabase"."document_readable"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."document_readable"(uuid, text, text) to authenticated, service_role;

-- The documents one step from a document: what it was made from (sources) or
-- what was made from it (targets). A pair with several links is one entry,
-- released once all of them are.
create or replace function "better_supabase"."document_neighbors"(tenant uuid, doc_type text, doc_id text, direction text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[];
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', document_neighbors.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_hidden := "better_supabase"."hidden_document_types"(document_neighbors.tenant);
  return coalesce((
    select jsonb_agg(jsonb_build_object('type', n.other_type, 'id', n.other_id, 'kind', n.link_kind, 'releasedAt', n.released) order by n.first_at, n.other_type, n.other_id)
    from (
      select case when document_neighbors.direction = 'sources' then x."source_type" else x."target_type" end as other_type,
        case when document_neighbors.direction = 'sources' then x."source_id" else x."target_id" end as other_id,
        min(x."kind") as link_kind, min(x."created_at") as first_at,
        case when bool_or(x."released_at" is null) then null else max(x."released_at") end as released
      from "better_supabase"."document_links" x
      where x."tenant_id" = document_neighbors.tenant
        and ((document_neighbors.direction = 'sources' and x."target_type" = document_neighbors.doc_type and x."target_id" = document_neighbors.doc_id)
          or (document_neighbors.direction = 'targets' and x."source_type" = document_neighbors.doc_type and x."source_id" = document_neighbors.doc_id))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
      group by 1, 2
    ) n
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."document_neighbors"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."document_neighbors"(uuid, text, text, text) to authenticated, service_role;

-- The chain a document belongs to, nearest first: direction is sources (what
-- it was made from), targets (what was made from it) or both. Every document
-- in it is one the caller can read. The walk stops at a document they can't,
-- and says nothing about it or about what lies behind it. truncated says that
-- the caller can read more than the trace returned.
create or replace function "better_supabase"."trace_document"(tenant uuid, doc_type text, doc_id text, direction text default 'sources', max_depth integer default 20)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_documents jsonb := '[]'::jsonb;
  v_seen text[] := array[trace_document.doc_type || ':' || trace_document.doc_id];
  v_depth integer := least(greatest(coalesce(trace_document.max_depth, 20), 1), 50);
  v_ways text[];
  v_way text;
  v_frontier jsonb;
  v_next jsonb;
  v_from jsonb;
  v_edge jsonb;
  v_truncated boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', trace_document.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if coalesce(trace_document.direction, '') not in ('sources', 'targets', 'both') then
    raise exception 'direction is sources, targets or both' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if not coalesce("better_supabase"."document_readable"(trace_document.tenant, trace_document.doc_type, trace_document.doc_id), false) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  v_ways := case when trace_document.direction = 'both' then array['sources', 'targets'] else array[trace_document.direction] end;
  foreach v_way in array v_ways loop
    v_frontier := jsonb_build_array(jsonb_build_object('type', trace_document.doc_type, 'id', trace_document.doc_id));
    -- The step past the last one only asks whether there is more to read.
    for v_step in 1..v_depth + 1 loop
      v_next := '[]'::jsonb;
      for v_from in select e from jsonb_array_elements(v_frontier) e loop
        for v_edge in select e from jsonb_array_elements("better_supabase"."document_neighbors"(trace_document.tenant, v_from ->> 'type', v_from ->> 'id', v_way)) e loop
          continue when ((v_edge ->> 'type') || ':' || (v_edge ->> 'id')) = any (v_seen);
          v_seen := v_seen || ((v_edge ->> 'type') || ':' || (v_edge ->> 'id'));
          continue when not coalesce("better_supabase"."document_readable"(trace_document.tenant, v_edge ->> 'type', v_edge ->> 'id'), false);
          if v_step > v_depth then
            v_truncated := true;
            continue;
          end if;
          if jsonb_array_length(v_documents) >= 500 then
            return jsonb_build_object('documents', v_documents, 'truncated', true);
          end if;
          v_documents := v_documents || jsonb_build_array(v_edge || jsonb_build_object('depth', v_step,
            'direction', v_way, 'via', jsonb_build_object('type', v_from ->> 'type', 'id', v_from ->> 'id')));
          v_next := v_next || jsonb_build_array(v_edge);
        end loop;
      end loop;
      exit when jsonb_array_length(v_next) = 0;
      v_frontier := v_next;
    end loop;
  end loop;
  return jsonb_build_object('documents', v_documents, 'truncated', v_truncated);
end;
$$;
revoke execute on function "better_supabase"."trace_document"(uuid, text, text, text, integer) from public, anon;
grant execute on function "better_supabase"."trace_document"(uuid, text, text, text, integer) to authenticated, service_role;

-- Links, latest first, without those that name a kind of document the caller
-- may not read. filters is { sourceType, sourceId, targetType, targetId, kind
-- (each a value or a list), live, search, sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_document_links"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_document_links.filters, '{}'::jsonb);
  v_hidden text[] := "better_supabase"."hidden_document_types"(list_document_links.tenant);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_document_links.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('sourceType', 'targetType') then
      raise exception 'facet is one of sourceType, targetType' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'sourceType' then (x."source_type")::text when 'targetType' then (x."target_type")::text end) as v
      from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_document_links"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_document_links"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."document_links" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."document_links" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."document_links" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."document_links" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."document_closures" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."document_closures" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."document_closures" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."document_closures" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block-data document-links
-- @bsb-hash sha256:7c0ad9b4a64ab4639344e4c196aa32d0e33d054b1ce690da7d8b24845ee5e762
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-links', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block document-links@2 managed
-- @bsb-hash sha256:31ac253878f69000981ba15b111f3496f736650ab971512a36f9f2115171db30
-- Links between documents with the open quantity of every source line: copy a quote to an order, an order to a delivery or an invoice in parts, refuse a copy that takes more than a line has left, hand the quantity back when the copy is cancelled, refuse to cancel a document while a live copy of it exists, and close a document without a ledger or stock effect instead of cancelling it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Document links: which document was copied from which, line by line, with
-- the open quantity of every source line. A link that would take more than a
-- line has left is refused, cancelling a document fails while a live copy of
-- it exists, and closing a document stops further copies without touching
-- the ledger or stock.

-- A link from a source document to the document made from it, and for a line
-- the quantity it takes. It is the one store of lineage (ADR 1422). Links are append-only: a cancelled target releases
-- its links, which hands the quantity back to the source line.
create table "better_supabase"."document_links" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source_type" text not null constraint bsb_document_links_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "source_id" text not null constraint bsb_document_links_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200),
  "source_line_id" text constraint bsb_document_links_source_line_id_check check ("source_line_id" is null or length("source_line_id") >= 1 and length("source_line_id") <= 200),
  "target_type" text not null constraint bsb_document_links_target_type_check check ("target_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "target_id" text not null constraint bsb_document_links_target_id_check check (length("target_id") >= 1 and length("target_id") <= 200),
  "target_line_id" text constraint bsb_document_links_target_line_id_check check ("target_line_id" is null or length("target_line_id") >= 1 and length("target_line_id") <= 200),
  -- What the target line takes from the source line; null for a header link.
  "quantity" numeric constraint bsb_document_links_quantity_check check ("quantity" is null or "quantity" > 0),
  -- An amount in minor units, such as the share of a fee quote that was billed.
  "amount" bigint constraint bsb_document_links_amount_check check ("amount" is null or "amount" >= 0),
  -- copy: the target took the source's place or part of it, so the source can't
  -- be cancelled while the copy is live. lineage: only where it came from.
  "kind" text not null default 'copy' constraint bsb_document_links_kind_check check ("kind" in ('copy', 'lineage')),
  "created_by" uuid default auth.uid(),
  "created_at" timestamptz not null default now(),
  "released_at" timestamptz,
  "released_by" uuid,
  "release_reason" text constraint bsb_document_links_release_reason_check check ("release_reason" is null or length("release_reason") <= 2000),
  constraint bsb_document_links_check check (("source_line_id" is null) = ("quantity" is null)),
  constraint bsb_document_links_check1 check (not ("source_type" = "target_type" and "source_id" = "target_id")),
  constraint bsb_document_links_check2 check ("source_line_id" is null or "kind" = 'copy')
);
create index "document_links_source_idx" on "better_supabase"."document_links" ("tenant_id", "source_type", "source_id");
create index "document_links_target_idx" on "better_supabase"."document_links" ("tenant_id", "target_type", "target_id");
create index "document_links_line_idx" on "better_supabase"."document_links" ("source_type", "source_line_id") where "source_line_id" is not null and "released_at" is null;
alter table "better_supabase"."document_links" enable row level security;
revoke all on "better_supabase"."document_links" from public, anon, authenticated;
grant select on "better_supabase"."document_links" to authenticated;
grant all on "better_supabase"."document_links" to service_role;
create policy bsb_document_links_read on "better_supabase"."document_links"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read')))
    and ("source_type" not in ('purchase_order', 'purchase_requisition') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('inventory.read'))))
    and ("source_type" not in ('order') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('orders.read'))))
    and ("source_type" not in ('time_entry') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('time_entries.read'))))
    and ("source_type" not in ('deal') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('deals.read'))))
    and ("source_type" not in ('task') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('tasks.read'))))
    and ("source_type" not in ('quote') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('quotes.read'))))
    and ("source_type" not in ('invoice') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
    and ("source_type" not in ('application') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('hiring.read'))))
    and ("source_type" not in ('employee') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('employees.read'))))
    and ("source_type" not in ('work_order') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('dispatch.read'))))
    and ("source_type" not in ('shipment') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('shipments.read'))))
    and ("source_type" not in ('contract') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
    and ("source_type" not in ('case') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('cases.read'))))
    and ("source_type" not in ('pick_list') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('warehouse.read'))))
    and ("source_type" not in ('rfq') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
    and ("source_type" not in ('payment') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read'))))
    and ("target_type" not in ('purchase_order', 'purchase_requisition') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('inventory.read'))))
    and ("target_type" not in ('order') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('orders.read'))))
    and ("target_type" not in ('time_entry') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('time_entries.read'))))
    and ("target_type" not in ('deal') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('deals.read'))))
    and ("target_type" not in ('task') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('tasks.read'))))
    and ("target_type" not in ('quote') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('quotes.read'))))
    and ("target_type" not in ('invoice') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
    and ("target_type" not in ('application') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('hiring.read'))))
    and ("target_type" not in ('employee') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('employees.read'))))
    and ("target_type" not in ('work_order') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('dispatch.read'))))
    and ("target_type" not in ('shipment') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('shipments.read'))))
    and ("target_type" not in ('contract') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('contracts.read'))))
    and ("target_type" not in ('case') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('cases.read'))))
    and ("target_type" not in ('pick_list') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('warehouse.read'))))
    and ("target_type" not in ('rfq') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
    and ("target_type" not in ('payment') or "tenant_id" = any(array(select better_supabase.tenant_ids_with('payments.read')))));

-- A document closed without a ledger or stock effect: no more copies are made
-- from it, and the ones already made stay. It can be reopened.
create table "better_supabase"."document_closures" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_document_closures_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_document_closures_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "closed_at" timestamptz not null default now(),
  "closed_by" uuid,
  "close_reason" text constraint bsb_document_closures_close_reason_check check ("close_reason" is null or length("close_reason") <= 2000),
  "reopened_at" timestamptz,
  "reopened_by" uuid,
  unique ("document_type", "document_id")
);
create index "document_closures_tenant_idx" on "better_supabase"."document_closures" ("tenant_id", "document_type");
alter table "better_supabase"."document_closures" enable row level security;
revoke all on "better_supabase"."document_closures" from public, anon, authenticated;
grant select on "better_supabase"."document_closures" to authenticated;
grant all on "better_supabase"."document_closures" to service_role;
create policy bsb_document_closures_read on "better_supabase"."document_closures"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- The tenant of a document type's header row, when blocks.document-links.on
-- names its table. A row that isn't there reads as null.
create or replace function "better_supabase"."link_header_tenant"(doc_type text, doc_id text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if link_header_tenant.doc_type = 'purchase_order' then
    select x."tenant_id" into v_tenant from "better_supabase"."purchase_orders" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."purchase_orders")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'purchase_requisition' then
    select x."tenant_id" into v_tenant from "better_supabase"."purchase_requisitions" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."purchase_requisitions")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'order' then
    select x."tenant_id" into v_tenant from "better_supabase"."orders" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."orders")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'time_entry' then
    select x."tenant_id" into v_tenant from "better_supabase"."time_entries" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."time_entries")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'deal' then
    select x."tenant_id" into v_tenant from "better_supabase"."deals" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."deals")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'task' then
    select x."tenant_id" into v_tenant from "better_supabase"."tasks" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."tasks")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'quote' then
    select x."tenant_id" into v_tenant from "better_supabase"."quotes" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."quotes")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'invoice' then
    select x."tenant_id" into v_tenant from "better_supabase"."invoices" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."invoices")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'application' then
    select x."tenant_id" into v_tenant from "better_supabase"."applications" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."applications")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'employee' then
    select x."tenant_id" into v_tenant from "better_supabase"."employees" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."employees")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'work_order' then
    select x."tenant_id" into v_tenant from "better_supabase"."work_orders" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."work_orders")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'shipment' then
    select x."tenant_id" into v_tenant from "better_supabase"."shipments" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."shipments")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'contract' then
    select x."tenant_id" into v_tenant from "better_supabase"."contracts" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."contracts")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'case' then
    select x."tenant_id" into v_tenant from "better_supabase"."cases" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."cases")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'pick_list' then
    select x."tenant_id" into v_tenant from "better_supabase"."pick_lists" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."pick_lists")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'rfq' then
    select x."tenant_id" into v_tenant from "better_supabase"."rfqs" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."rfqs")."id");
    return v_tenant;
  end if;
  if link_header_tenant.doc_type = 'payment' then
    select x."tenant_id" into v_tenant from "better_supabase"."payments" x where x."id" = better_supabase.try_column_type(link_header_tenant.doc_id, (null::"better_supabase"."payments")."id");
    return v_tenant;
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."link_header_tenant"(text, text) from public, anon, authenticated;

-- A source line's quantity, locked for update so two copies of one line queue.
create or replace function "better_supabase"."link_line_quantity"(doc_type text, doc_id text, line_id text)
returns numeric
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
begin
  if link_line_quantity.doc_type = 'purchase_order' then
    select x."quantity_ordered"::numeric into v_quantity from "better_supabase"."purchase_order_lines" x
      where x."id" = better_supabase.try_column_type(link_line_quantity.line_id, (null::"better_supabase"."purchase_order_lines")."id") and x."purchase_order_id"::text = link_line_quantity.doc_id
      for update;
    return v_quantity;
  end if;
  if link_line_quantity.doc_type = 'order' then
    select x."quantity"::numeric into v_quantity from "better_supabase"."order_lines" x
      where x."id" = better_supabase.try_column_type(link_line_quantity.line_id, (null::"better_supabase"."order_lines")."id") and x."order_id"::text = link_line_quantity.doc_id
      for update;
    return v_quantity;
  end if;
  if link_line_quantity.doc_type = 'quote' then
    select x."quantity"::numeric into v_quantity from "better_supabase"."quote_lines" x
      where x."id" = better_supabase.try_column_type(link_line_quantity.line_id, (null::"better_supabase"."quote_lines")."id") and x."parent_id"::text = link_line_quantity.doc_id
      for update;
    return v_quantity;
  end if;
  if link_line_quantity.doc_type = 'invoice' then
    select x."quantity"::numeric into v_quantity from "better_supabase"."invoice_lines" x
      where x."id" = better_supabase.try_column_type(link_line_quantity.line_id, (null::"better_supabase"."invoice_lines")."id") and x."parent_id"::text = link_line_quantity.doc_id
      for update;
    return v_quantity;
  end if;
  raise exception 'this document type has no lines in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_LINES_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."link_line_quantity"(text, text, text) from public, anon, authenticated;

create or replace function "better_supabase"."link_tolerance"(doc_type text)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
begin

  return 0;
end;
$$;
revoke execute on function "better_supabase"."link_tolerance"(text) from public, anon, authenticated;

-- Calls the app's function that creates a draft of the target type, as the
-- caller: the app's own checks and row level security decide what it may make.
-- copy_document is the way in, and it checks the link permission first.
create or replace function "better_supabase"."build_target"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb, params jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin

  raise exception 'this document type has no build function in blocks.document-links.on: create the draft yourself and call link_documents' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_MISSING';
end;
$$;
revoke execute on function "better_supabase"."build_target"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."build_target"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Raises while an approval request for the document is pending.
create or replace function "better_supabase"."assert_document_not_pending"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."approval_requests" r
    where r."tenant_id" = assert_document_not_pending.tenant
      and r."subject_type" = assert_document_not_pending.doc_type
      and r."subject_id" = assert_document_not_pending.doc_id
      and r."status" = 'pending'
  ) then
    raise exception 'a document pending approval can''t be copied, closed or cancelled' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPROVAL_PENDING';
  end if;
  null;
end;
$$;
revoke execute on function "better_supabase"."assert_document_not_pending"(uuid, text, text) from public, anon, authenticated;

-- Raises unless the document may be copied from or closed: it is not closed,
-- and no approval request for it is pending.
create or replace function "better_supabase"."assert_document_openable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."document_closures" x
    where x."document_type" = assert_document_openable.doc_type and x."document_id" = assert_document_openable.doc_id and x."reopened_at" is null
  ) then
    raise exception 'this document is closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_CLOSED';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_openable.tenant, assert_document_openable.doc_type, assert_document_openable.doc_id);
end;
$$;
revoke execute on function "better_supabase"."assert_document_openable"(uuid, text, text) from public, anon, authenticated;

-- Cancel is refused while a live copy of this document exists. A lineage link
-- (a payment of an order, a task from a case) takes nothing from it and does
-- not hold it. A document pending approval can't be cancelled either.
create or replace function "better_supabase"."assert_document_cancellable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."document_links" x
    where x."tenant_id" = assert_document_cancellable.tenant and x."source_type" = assert_document_cancellable.doc_type
      and x."source_id" = assert_document_cancellable.doc_id and x."kind" = 'copy' and x."released_at" is null
  ) then
    raise exception 'a live document was copied from this one: cancel that first, or close this document' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_LIVE';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_cancellable.tenant, assert_document_cancellable.doc_type, assert_document_cancellable.doc_id);
end;
$$;
revoke execute on function "better_supabase"."assert_document_cancellable"(uuid, text, text) from public, anon, authenticated;

-- Returns the quantities a cancelled document had taken from its sources.
create or replace function "better_supabase"."release_links_for"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_count integer := 0;
begin
  for v_link in
    update "better_supabase"."document_links" x set "released_at" = now(), "released_by" = auth.uid(), "release_reason" = nullif(trim(release_links_for.reason), '')
      where x."tenant_id" = release_links_for.tenant and x."target_type" = release_links_for.doc_type
        and x."target_id" = release_links_for.doc_id and x."released_at" is null
      returning x.*
  loop
    v_count := v_count + 1;
    perform "better_supabase".emit_event(
    'document_link.released',
    jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind"),
    'document-links/' || v_link."id"::text,
    (v_link."tenant_id")::text,
    null,
    'better-supabase/document-links'
  );
  perform better_supabase.audit_event(
    event_type => 'document_link.released',
    category => 'data',
    target_type => 'document_link',
    record_id => v_link."id"::text,
    target_label => v_link."source_type" || ' to ' || v_link."target_type",
    summary => 'released a link from ' || v_link."source_type" || ' to ' || v_link."target_type",
    tenant => (v_link."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind")
  );
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."release_links_for"(uuid, text, text, text) from public, anon, authenticated;

-- Links are append-only: only a live link's release columns change, once.
create or replace function "better_supabase"."document_links_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'document links are append-only: release one instead of deleting it' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  if old."released_at" is not null
    or (to_jsonb(new) - 'released_at' - 'released_by' - 'release_reason')
      is distinct from (to_jsonb(old) - 'released_at' - 'released_by' - 'release_reason') then
    raise exception 'document links are append-only: only a live link can be released, once' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_guard"() from public, anon, authenticated;

-- A link to a source line can't take more than the line's quantity, with the
-- type's tolerance, over its live links to documents of the same type: an
-- order line is delivered in full and invoiced in full, and neither takes from
-- the other. The line is locked first, so two copies made at once queue
-- instead of both passing.
create or replace function "better_supabase"."document_links_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
  v_header uuid;
  v_used numeric;
begin
  v_header := "better_supabase"."link_header_tenant"(new."source_type", new."source_id");
  if v_header is not null and v_header is distinct from new."tenant_id" then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  if new."source_line_id" is not null and new."released_at" is null then
    v_quantity := "better_supabase"."link_line_quantity"(new."source_type", new."source_id", new."source_line_id");
    if v_quantity is null then
      raise exception 'the source line is not a line of the source document' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_LINE_NOT_FOUND';
    end if;
    select coalesce(sum(x."quantity"), 0) into v_used from "better_supabase"."document_links" x
      where x."source_type" = new."source_type" and x."source_line_id" = new."source_line_id" and x."target_type" = new."target_type" and x."released_at" is null;
    if v_used + new."quantity" > v_quantity * (1 + "better_supabase"."link_tolerance"(new."source_type")) then
      raise exception 'the line has less left than this link takes: copy no more than its open quantity' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_OVER_QUANTITY';
    end if;
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_check"() from public, anon, authenticated;

-- Row trigger on a header table: a status change to cancelled fails while a
-- live document was copied from it, and otherwise hands the quantities it
-- had taken back to its sources. Arguments: type, id, tenant and status
-- columns, a json list of cancelled statuses.
create or replace function "better_supabase"."document_links_cancel_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb := to_jsonb(old);
  v_new jsonb := to_jsonb(new);
  v_values jsonb := tg_argv[4]::jsonb;
  v_id text := v_new ->> tg_argv[1];
  v_tenant uuid := (v_new ->> tg_argv[2])::uuid;
begin
  if v_values ? (v_new ->> tg_argv[3]) and not (v_values ? (v_old ->> tg_argv[3])) then
    perform "better_supabase"."assert_document_cancellable"(v_tenant, tg_argv[0], v_id);
    perform "better_supabase"."release_links_for"(v_tenant, tg_argv[0], v_id, 'document cancelled');
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_cancel_guard"() from public, anon, authenticated;
create trigger "bsb_document_links_guard" before update or delete on "better_supabase"."document_links"
  for each row execute function "better_supabase"."document_links_guard"();
create trigger "bsb_document_links_check" before insert on "better_supabase"."document_links"
  for each row execute function "better_supabase"."document_links_check"();
create trigger "bsb_document_links_purchase_order" before update of "status" on "better_supabase"."purchase_orders"
  for each row execute function "better_supabase"."document_links_cancel_guard"('purchase_order', 'id', 'tenant_id', 'status', '["cancelled"]');
create trigger "bsb_document_links_order" before update of "status" on "better_supabase"."orders"
  for each row execute function "better_supabase"."document_links_cancel_guard"('order', 'id', 'tenant_id', 'status', '["cancelled"]');
create trigger "bsb_document_links_quote" before update of "status" on "better_supabase"."quotes"
  for each row execute function "better_supabase"."document_links_cancel_guard"('quote', 'id', 'tenant_id', 'status', '["withdrawn"]');
create trigger "bsb_document_links_invoice" before update of "status" on "better_supabase"."invoices"
  for each row execute function "better_supabase"."document_links_cancel_guard"('invoice', 'id', 'tenant_id', 'status', '["void"]');
create trigger "bsb_document_links_work_order" before update of "status" on "better_supabase"."work_orders"
  for each row execute function "better_supabase"."document_links_cancel_guard"('work_order', 'id', 'tenant_id', 'status', '["cancelled"]');
create trigger "bsb_document_links_shipment" before update of "status" on "better_supabase"."shipments"
  for each row execute function "better_supabase"."document_links_cancel_guard"('shipment', 'id', 'tenant_id', 'status', '["cancelled"]');
create trigger "bsb_document_links_payment" before update of "status" on "better_supabase"."payments"
  for each row execute function "better_supabase"."document_links_cancel_guard"('payment', 'id', 'tenant_id', 'status', '["failed","cancelled"]');

-- The lines of a document with what was copied and what is open for copies to
-- target_type. Without one, what the type that took the most has taken.

create or replace function "better_supabase"."get_document_lines"(tenant uuid, doc_type text, doc_id text, target_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_header uuid;
begin
  if not (get_document_lines.doc_type in ('purchase_order', 'purchase_requisition', 'order', 'time_entry', 'deal', 'task', 'quote', 'invoice', 'application', 'employee', 'work_order', 'shipment', 'contract', 'case', 'pick_list', 'rfq', 'payment')) then
    raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(get_document_lines.doc_type, get_document_lines.doc_id);
  if v_header is distinct from get_document_lines.tenant or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_lines.tenant, 'document_links.read'), false))
    or get_document_lines.doc_type = any ("better_supabase"."hidden_document_types"(get_document_lines.tenant)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  if get_document_lines.doc_type = 'purchase_order' then
    return coalesce((
      select jsonb_agg(jsonb_build_object(
          'sourceLineId', x."id"::text,
          'quantity', x."quantity_ordered"::text,
          'linked', coalesce(k.linked, 0)::text,
          'open', greatest(x."quantity_ordered"::numeric - coalesce(k.linked, 0), 0)::text,
          'status', case when coalesce(k.linked, 0) = 0 then 'open'
            when coalesce(k.linked, 0) >= x."quantity_ordered"::numeric then 'done' else 'partly' end)
        order by x."id")
      from "better_supabase"."purchase_order_lines" x
      left join lateral (
        select max(t.taken) as linked from (
          select sum(y."quantity") as taken from "better_supabase"."document_links" y
          where y."tenant_id" = get_document_lines.tenant and y."source_type" = get_document_lines.doc_type
            and y."source_line_id" = x."id"::text and y."released_at" is null
            and (get_document_lines.target_type is null or y."target_type" = get_document_lines.target_type)
          group by y."target_type"
        ) t
      ) k on true
      where x."purchase_order_id" = better_supabase.try_column_type(get_document_lines.doc_id, (null::"better_supabase"."purchase_order_lines")."purchase_order_id")
    ), '[]'::jsonb);
  end if;
  if get_document_lines.doc_type = 'purchase_requisition' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'order' then
    return coalesce((
      select jsonb_agg(jsonb_build_object(
          'sourceLineId', x."id"::text,
          'quantity', x."quantity"::text,
          'linked', coalesce(k.linked, 0)::text,
          'open', greatest(x."quantity"::numeric - coalesce(k.linked, 0), 0)::text,
          'status', case when coalesce(k.linked, 0) = 0 then 'open'
            when coalesce(k.linked, 0) >= x."quantity"::numeric then 'done' else 'partly' end)
        order by x."id")
      from "better_supabase"."order_lines" x
      left join lateral (
        select max(t.taken) as linked from (
          select sum(y."quantity") as taken from "better_supabase"."document_links" y
          where y."tenant_id" = get_document_lines.tenant and y."source_type" = get_document_lines.doc_type
            and y."source_line_id" = x."id"::text and y."released_at" is null
            and (get_document_lines.target_type is null or y."target_type" = get_document_lines.target_type)
          group by y."target_type"
        ) t
      ) k on true
      where x."order_id" = better_supabase.try_column_type(get_document_lines.doc_id, (null::"better_supabase"."order_lines")."order_id")
    ), '[]'::jsonb);
  end if;
  if get_document_lines.doc_type = 'time_entry' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'deal' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'task' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'quote' then
    return coalesce((
      select jsonb_agg(jsonb_build_object(
          'sourceLineId', x."id"::text,
          'quantity', x."quantity"::text,
          'linked', coalesce(k.linked, 0)::text,
          'open', greatest(x."quantity"::numeric - coalesce(k.linked, 0), 0)::text,
          'status', case when coalesce(k.linked, 0) = 0 then 'open'
            when coalesce(k.linked, 0) >= x."quantity"::numeric then 'done' else 'partly' end)
        order by x."id")
      from "better_supabase"."quote_lines" x
      left join lateral (
        select max(t.taken) as linked from (
          select sum(y."quantity") as taken from "better_supabase"."document_links" y
          where y."tenant_id" = get_document_lines.tenant and y."source_type" = get_document_lines.doc_type
            and y."source_line_id" = x."id"::text and y."released_at" is null
            and (get_document_lines.target_type is null or y."target_type" = get_document_lines.target_type)
          group by y."target_type"
        ) t
      ) k on true
      where x."parent_id" = better_supabase.try_column_type(get_document_lines.doc_id, (null::"better_supabase"."quote_lines")."parent_id")
    ), '[]'::jsonb);
  end if;
  if get_document_lines.doc_type = 'invoice' then
    return coalesce((
      select jsonb_agg(jsonb_build_object(
          'sourceLineId', x."id"::text,
          'quantity', x."quantity"::text,
          'linked', coalesce(k.linked, 0)::text,
          'open', greatest(x."quantity"::numeric - coalesce(k.linked, 0), 0)::text,
          'status', case when coalesce(k.linked, 0) = 0 then 'open'
            when coalesce(k.linked, 0) >= x."quantity"::numeric then 'done' else 'partly' end)
        order by x."id")
      from "better_supabase"."invoice_lines" x
      left join lateral (
        select max(t.taken) as linked from (
          select sum(y."quantity") as taken from "better_supabase"."document_links" y
          where y."tenant_id" = get_document_lines.tenant and y."source_type" = get_document_lines.doc_type
            and y."source_line_id" = x."id"::text and y."released_at" is null
            and (get_document_lines.target_type is null or y."target_type" = get_document_lines.target_type)
          group by y."target_type"
        ) t
      ) k on true
      where x."parent_id" = better_supabase.try_column_type(get_document_lines.doc_id, (null::"better_supabase"."invoice_lines")."parent_id")
    ), '[]'::jsonb);
  end if;
  if get_document_lines.doc_type = 'application' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'employee' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'work_order' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'shipment' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'contract' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'case' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'pick_list' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'rfq' then
    return '[]'::jsonb;
  end if;
  if get_document_lines.doc_type = 'payment' then
    return '[]'::jsonb;
  end if;
  raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."get_document_lines"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."get_document_lines"(uuid, text, text, text) to authenticated, service_role;

-- Records that a document was made from another: the lines it took with their
-- quantities, or the two headers. Every conversion of the installed blocks
-- calls it in its own transaction, after its own permission check, and so does
-- link_documents. kind copy holds the source: it must be open, and it can't be
-- cancelled while the copy is live. kind lineage only remembers where the
-- document came from, and adds nothing to a pair that is linked already. A pair
-- of headers is linked once.
create or replace function "better_supabase"."record_document_flow"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy', amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_line jsonb;
  v_made jsonb := '[]'::jsonb;
begin
  if record_document_flow.kind = 'copy' then
    perform "better_supabase"."assert_document_openable"(record_document_flow.tenant, record_document_flow.source_type, record_document_flow.source_id);
  end if;
  if record_document_flow.lines is null or jsonb_array_length(record_document_flow.lines) = 0 then
    select * into v_link from "better_supabase"."document_links" x
    where x."tenant_id" = record_document_flow.tenant and x."source_type" = record_document_flow.source_type and x."source_id" = record_document_flow.source_id
      and x."target_type" = record_document_flow.target_type and x."target_id" = record_document_flow.target_id
      and x."released_at" is null
      and (record_document_flow.kind = 'lineage' or (x."source_line_id" is null and x."kind" = 'copy'))
    limit 1;
    if found then
      return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
    end if;
    insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, null, record_document_flow.target_type, record_document_flow.target_id, null, null, record_document_flow.amount, record_document_flow.kind)
      returning * into v_link;
    perform "better_supabase".emit_event(
    'document_link.created',
    jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind"),
    'document-links/' || v_link."id"::text,
    (v_link."tenant_id")::text,
    null,
    'better-supabase/document-links'
  );
  perform better_supabase.audit_event(
    event_type => 'document_link.created',
    category => 'data',
    target_type => 'document_link',
    record_id => v_link."id"::text,
    target_label => v_link."source_type" || ' to ' || v_link."target_type",
    summary => 'created a link from ' || v_link."source_type" || ' to ' || v_link."target_type",
    tenant => (v_link."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind")
  );
    return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
  end if;
  for v_line in select e from jsonb_array_elements(record_document_flow.lines) e loop
    insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, nullif(v_line ->> 'sourceLineId', ''), record_document_flow.target_type, record_document_flow.target_id, nullif(v_line ->> 'targetLineId', ''),
        nullif(v_line ->> 'quantity', '')::numeric, nullif(v_line ->> 'amount', '')::bigint, record_document_flow.kind)
      returning * into v_link;
    perform "better_supabase".emit_event(
    'document_link.created',
    jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind"),
    'document-links/' || v_link."id"::text,
    (v_link."tenant_id")::text,
    null,
    'better-supabase/document-links'
  );
  perform better_supabase.audit_event(
    event_type => 'document_link.created',
    category => 'data',
    target_type => 'document_link',
    record_id => v_link."id"::text,
    target_label => v_link."source_type" || ' to ' || v_link."target_type",
    summary => 'created a link from ' || v_link."source_type" || ' to ' || v_link."target_type",
    tenant => (v_link."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_link."tenant_id", 'id', v_link."id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id", 'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id", 'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind")
  );
    v_made := v_made || jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason");
  end loop;
  return v_made;
end;
$$;
revoke execute on function "better_supabase"."record_document_flow"(uuid, text, text, text, text, jsonb, text, bigint) from public, anon, authenticated;

-- Links existing documents: header to header, or line to line with the
-- quantity each line takes. Each line is { sourceLineId, targetLineId?,
-- quantity, amount? }; without lines the link is between the headers. kind
-- lineage only records where the target came from and takes no lines.

create or replace function "better_supabase"."link_documents"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_header uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', link_documents.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to link documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if link_documents.lines is not null and jsonb_typeof(link_documents.lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if coalesce(link_documents.kind, '') not in ('copy', 'lineage') or (link_documents.kind = 'lineage' and link_documents.lines is not null) then
    raise exception 'kind is copy or lineage, and lineage takes no lines' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_header := "better_supabase"."link_header_tenant"(link_documents.source_type, link_documents.source_id);
  if v_header is not null and v_header <> link_documents.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  return "better_supabase"."record_document_flow"(link_documents.tenant, link_documents.source_type, link_documents.source_id, link_documents.target_type, link_documents.target_id, link_documents.lines, link_documents.kind);
end;
$$;
revoke execute on function "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) to authenticated, service_role;

-- Copy to: makes a draft of the target type with the chosen quantities, by
-- the build function of blocks.document-links.on, and writes the links in the
-- same transaction. Without lines it copies every line's open quantity. It
-- runs as the caller, so the build function creates the draft under the
-- caller's own row level security; the links go through link_documents.
create or replace function "better_supabase"."copy_document"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb default null, params jsonb default '{}')
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_lines jsonb;
  v_result jsonb;
  v_target text;
  v_links jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', copy_document.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to copy documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_lines := copy_document.lines;
  if v_lines is null then
    select coalesce(jsonb_agg(jsonb_build_object('sourceLineId', e ->> 'sourceLineId', 'quantity', e ->> 'open')), '[]'::jsonb) into v_lines
      from jsonb_array_elements("better_supabase"."get_document_lines"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type)) e
      where (e ->> 'open')::numeric > 0;
  elsif jsonb_typeof(v_lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_result := "better_supabase"."build_target"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_lines, coalesce(copy_document.params, '{}'::jsonb));
  v_target := v_result ->> 'id';
  if v_target is null then
    raise exception 'the build function returns { id, lines: [{ sourceLineId, targetLineId }] }' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_INVALID';
  end if;
  v_links := "better_supabase"."link_documents"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_target,
    (select jsonb_agg(l || jsonb_build_object('targetLineId', (
        select m ->> 'targetLineId' from jsonb_array_elements(coalesce(v_result -> 'lines', '[]'::jsonb)) m where m ->> 'sourceLineId' = l ->> 'sourceLineId' limit 1)))
      from jsonb_array_elements(v_lines) l));
  return jsonb_build_object('targetType', copy_document.target_type, 'targetId', v_target, 'links', v_links);
end;
$$;
revoke execute on function "better_supabase"."copy_document"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."copy_document"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Hands the quantities a target document took back to its sources, as when
-- the target is cancelled outside a status the module watches.
create or replace function "better_supabase"."release_document_links"(tenant uuid, target_type text, target_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', release_document_links.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to release document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  return "better_supabase"."release_links_for"(release_document_links.tenant, release_document_links.target_type, release_document_links.target_id, release_document_links.reason);
end;
$$;
revoke execute on function "better_supabase"."release_document_links"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."release_document_links"(uuid, text, text, text) to authenticated, service_role;

-- Closes a document: no more copies, no ledger or stock effect, the copies
-- already made stay as they are. A closed document can be reopened.
create or replace function "better_supabase"."close_document"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
  v_header uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', close_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to close documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(close_document.doc_type, close_document.doc_id);
  if v_header is not null and v_header <> close_document.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  perform "better_supabase"."assert_document_openable"(close_document.tenant, close_document.doc_type, close_document.doc_id);
  insert into "better_supabase"."document_closures" ("tenant_id", "document_type", "document_id", "close_reason", "closed_by")
    values (tenant, close_document.doc_type, close_document.doc_id, nullif(trim(close_document.reason), ''), auth.uid())
    on conflict ("document_type", "document_id") do update
      set "closed_at" = now(), "closed_by" = auth.uid(), "close_reason" = excluded."close_reason",
        "reopened_at" = null, "reopened_by" = null
    returning * into v_closure;
  perform "better_supabase".emit_event(
    'document_closure.closed',
    jsonb_build_object('organizationId', v_closure."tenant_id", 'id', v_closure."id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id", 'reason', v_closure."close_reason"),
    'document-closures/' || v_closure."id"::text,
    (v_closure."tenant_id")::text,
    null,
    'better-supabase/document-links'
  );
  perform better_supabase.audit_event(
    event_type => 'document_closure.closed',
    category => 'data',
    target_type => 'document_closure',
    record_id => v_closure."id"::text,
    target_label => v_closure."document_type",
    summary => 'closed ' || v_closure."document_type",
    tenant => (v_closure."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_closure."tenant_id", 'id', v_closure."id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id", 'reason', v_closure."close_reason")
  );
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."close_document"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."close_document"(uuid, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."reopen_document"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', reopen_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to reopen documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  update "better_supabase"."document_closures" x set "reopened_at" = now(), "reopened_by" = auth.uid()
    where x."tenant_id" = reopen_document.tenant and x."document_type" = reopen_document.doc_type
      and x."document_id" = reopen_document.doc_id and x."reopened_at" is null
    returning * into v_closure;
  if not found then
    raise exception 'this document is not closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_NOT_CLOSED';
  end if;
  perform "better_supabase".emit_event(
    'document_closure.reopened',
    jsonb_build_object('organizationId', v_closure."tenant_id", 'id', v_closure."id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id", 'reason', v_closure."close_reason"),
    'document-closures/' || v_closure."id"::text,
    (v_closure."tenant_id")::text,
    null,
    'better-supabase/document-links'
  );
  perform better_supabase.audit_event(
    event_type => 'document_closure.reopened',
    category => 'data',
    target_type => 'document_closure',
    record_id => v_closure."id"::text,
    target_label => v_closure."document_type",
    summary => 'reopened ' || v_closure."document_type",
    tenant => (v_closure."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_closure."tenant_id", 'id', v_closure."id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id", 'reason', v_closure."close_reason")
  );
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."reopen_document"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."reopen_document"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."get_document_closure"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_closure.tenant, 'document_links.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  select * into v_closure from "better_supabase"."document_closures" x
    where x."tenant_id" = get_document_closure.tenant and x."document_type" = get_document_closure.doc_type and x."document_id" = get_document_closure.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', get_document_closure.tenant, 'documentType', get_document_closure.doc_type,
      'documentId', get_document_closure.doc_id, 'closed', false, 'closedAt', null, 'closedBy', null, 'closeReason', null,
      'reopenedAt', null, 'reopenedBy', null);
  end if;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."get_document_closure"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."get_document_closure"(uuid, text, text) to authenticated, service_role;

-- The document types of which the caller may read none in this organization.
create or replace function "better_supabase"."hidden_document_types"(tenant uuid)
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[] := '{}';
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'inventory.read'), false)) then
    v_hidden := v_hidden || array['purchase_order', 'purchase_requisition'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'orders.read'), false)) then
    v_hidden := v_hidden || array['order'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'time_entries.read'), false)) then
    v_hidden := v_hidden || array['time_entry'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'deals.read'), false)) then
    v_hidden := v_hidden || array['deal'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'tasks.read'), false)) then
    v_hidden := v_hidden || array['task'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'quotes.read'), false)) then
    v_hidden := v_hidden || array['quote'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'invoices.read'), false)) then
    v_hidden := v_hidden || array['invoice'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'hiring.read'), false)) then
    v_hidden := v_hidden || array['application'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'employees.read'), false)) then
    v_hidden := v_hidden || array['employee'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'dispatch.read'), false)) then
    v_hidden := v_hidden || array['work_order'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'shipments.read'), false)) then
    v_hidden := v_hidden || array['shipment'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'contracts.read'), false)) then
    v_hidden := v_hidden || array['contract'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'cases.read'), false)) then
    v_hidden := v_hidden || array['case'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'warehouse.read'), false)) then
    v_hidden := v_hidden || array['pick_list'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'rfqs.read'), false)) then
    v_hidden := v_hidden || array['rfq'];
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', hidden_document_types.tenant, 'payments.read'), false)) then
    v_hidden := v_hidden || array['payment'];
  end if;
  return v_hidden;
end;
$$;
revoke execute on function "better_supabase"."hidden_document_types"(uuid) from public, anon, authenticated;

-- Whether the caller can read this document of the organization. It runs as
-- the caller, so the document's own row level security answers. A type no
-- block owns and config.recordTypes does not name is never readable here, and
-- neither is a table the caller has no select on.
create or replace function "better_supabase"."document_readable"(tenant uuid, doc_type text, doc_id text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if document_readable.doc_type = 'purchase_order' then
    return exists (select 1 from "better_supabase"."purchase_orders" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."purchase_orders")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'purchase_requisition' then
    return exists (select 1 from "better_supabase"."purchase_requisitions" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."purchase_requisitions")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'order' then
    return exists (select 1 from "better_supabase"."orders" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."orders")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'time_entry' then
    return exists (select 1 from "better_supabase"."time_entries" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."time_entries")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'deal' then
    return exists (select 1 from "better_supabase"."deals" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."deals")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'task' then
    return exists (select 1 from "better_supabase"."tasks" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."tasks")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'quote' then
    return exists (select 1 from "better_supabase"."quotes" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."quotes")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'invoice' then
    return exists (select 1 from "better_supabase"."invoices" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."invoices")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'application' then
    return exists (select 1 from "better_supabase"."applications" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."applications")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'employee' then
    return exists (select 1 from "better_supabase"."employees" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."employees")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'work_order' then
    return exists (select 1 from "better_supabase"."work_orders" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."work_orders")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'shipment' then
    return exists (select 1 from "better_supabase"."shipments" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."shipments")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'contract' then
    return exists (select 1 from "better_supabase"."contracts" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."contracts")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'case' then
    return exists (select 1 from "better_supabase"."cases" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."cases")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'pick_list' then
    return exists (select 1 from "better_supabase"."pick_lists" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."pick_lists")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'rfq' then
    return exists (select 1 from "better_supabase"."rfqs" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."rfqs")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  if document_readable.doc_type = 'payment' then
    return exists (select 1 from "better_supabase"."payments" x where x."id" = better_supabase.try_column_type(document_readable.doc_id, (null::"better_supabase"."payments")."id") and x."tenant_id" = document_readable.tenant);
  end if;
  return false;
exception when insufficient_privilege then
  return false;
end;
$$;
revoke execute on function "better_supabase"."document_readable"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."document_readable"(uuid, text, text) to authenticated, service_role;

-- The documents one step from a document: what it was made from (sources) or
-- what was made from it (targets). A pair with several links is one entry,
-- released once all of them are.
create or replace function "better_supabase"."document_neighbors"(tenant uuid, doc_type text, doc_id text, direction text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[];
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', document_neighbors.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_hidden := "better_supabase"."hidden_document_types"(document_neighbors.tenant);
  return coalesce((
    select jsonb_agg(jsonb_build_object('type', n.other_type, 'id', n.other_id, 'kind', n.link_kind, 'releasedAt', n.released) order by n.first_at, n.other_type, n.other_id)
    from (
      select case when document_neighbors.direction = 'sources' then x."source_type" else x."target_type" end as other_type,
        case when document_neighbors.direction = 'sources' then x."source_id" else x."target_id" end as other_id,
        min(x."kind") as link_kind, min(x."created_at") as first_at,
        case when bool_or(x."released_at" is null) then null else max(x."released_at") end as released
      from "better_supabase"."document_links" x
      where x."tenant_id" = document_neighbors.tenant
        and ((document_neighbors.direction = 'sources' and x."target_type" = document_neighbors.doc_type and x."target_id" = document_neighbors.doc_id)
          or (document_neighbors.direction = 'targets' and x."source_type" = document_neighbors.doc_type and x."source_id" = document_neighbors.doc_id))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
      group by 1, 2
    ) n
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."document_neighbors"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."document_neighbors"(uuid, text, text, text) to authenticated, service_role;

-- The chain a document belongs to, nearest first: direction is sources (what
-- it was made from), targets (what was made from it) or both. Every document
-- in it is one the caller can read. The walk stops at a document they can't,
-- and says nothing about it or about what lies behind it. truncated says that
-- the caller can read more than the trace returned.
create or replace function "better_supabase"."trace_document"(tenant uuid, doc_type text, doc_id text, direction text default 'sources', max_depth integer default 20)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_documents jsonb := '[]'::jsonb;
  v_seen text[] := array[trace_document.doc_type || ':' || trace_document.doc_id];
  v_depth integer := least(greatest(coalesce(trace_document.max_depth, 20), 1), 50);
  v_ways text[];
  v_way text;
  v_frontier jsonb;
  v_next jsonb;
  v_from jsonb;
  v_edge jsonb;
  v_truncated boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', trace_document.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if coalesce(trace_document.direction, '') not in ('sources', 'targets', 'both') then
    raise exception 'direction is sources, targets or both' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if not coalesce("better_supabase"."document_readable"(trace_document.tenant, trace_document.doc_type, trace_document.doc_id), false) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  v_ways := case when trace_document.direction = 'both' then array['sources', 'targets'] else array[trace_document.direction] end;
  foreach v_way in array v_ways loop
    v_frontier := jsonb_build_array(jsonb_build_object('type', trace_document.doc_type, 'id', trace_document.doc_id));
    -- The step past the last one only asks whether there is more to read.
    for v_step in 1..v_depth + 1 loop
      v_next := '[]'::jsonb;
      for v_from in select e from jsonb_array_elements(v_frontier) e loop
        for v_edge in select e from jsonb_array_elements("better_supabase"."document_neighbors"(trace_document.tenant, v_from ->> 'type', v_from ->> 'id', v_way)) e loop
          continue when ((v_edge ->> 'type') || ':' || (v_edge ->> 'id')) = any (v_seen);
          v_seen := v_seen || ((v_edge ->> 'type') || ':' || (v_edge ->> 'id'));
          continue when not coalesce("better_supabase"."document_readable"(trace_document.tenant, v_edge ->> 'type', v_edge ->> 'id'), false);
          if v_step > v_depth then
            v_truncated := true;
            continue;
          end if;
          if jsonb_array_length(v_documents) >= 500 then
            return jsonb_build_object('documents', v_documents, 'truncated', true);
          end if;
          v_documents := v_documents || jsonb_build_array(v_edge || jsonb_build_object('depth', v_step,
            'direction', v_way, 'via', jsonb_build_object('type', v_from ->> 'type', 'id', v_from ->> 'id')));
          v_next := v_next || jsonb_build_array(v_edge);
        end loop;
      end loop;
      exit when jsonb_array_length(v_next) = 0;
      v_frontier := v_next;
    end loop;
  end loop;
  return jsonb_build_object('documents', v_documents, 'truncated', v_truncated);
end;
$$;
revoke execute on function "better_supabase"."trace_document"(uuid, text, text, text, integer) from public, anon;
grant execute on function "better_supabase"."trace_document"(uuid, text, text, text, integer) to authenticated, service_role;

-- Links, latest first, without those that name a kind of document the caller
-- may not read. filters is { sourceType, sourceId, targetType, targetId, kind
-- (each a value or a list), live, search, sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_document_links"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_document_links.filters, '{}'::jsonb);
  v_hidden text[] := "better_supabase"."hidden_document_types"(list_document_links.tenant);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_document_links.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('sourceType', 'targetType') then
      raise exception 'facet is one of sourceType, targetType' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'sourceType' then (x."source_type")::text when 'targetType' then (x."target_type")::text end) as v
      from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_document_links"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_document_links"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."document_links" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."document_links" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."document_links" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."document_links" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."document_closures" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."document_closures" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."document_closures" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."document_closures" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.document_links deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"document_link","event_prefix":"document_link"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.document_closures deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"document_closure","event_prefix":"document_closure"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block-data document-links
-- @bsb-hash sha256:4294648b79ca1c7f894cc2b87ae2b2f3a44261954ff99c437364bc7daf42bcc9
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Lineage the blocks kept in their own columns and in created_from relations.
-- The quantity check is off while it is copied: what was billed before was
-- billed, even where a line has shrunk since. One block, so a failure leaves
-- the check on.
do $$
begin
  alter table "better_supabase"."document_links" disable trigger "bsb_document_links_check";
  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."origin_type", x."origin_id"::text, null::text, 'purchase_order', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."purchase_orders" x where x."origin_id" is not null and x."origin_type" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'purchase_requisition', x."id"::text, null::text, 'purchase_order', x."purchase_order_id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."purchase_requisitions" x where x."purchase_order_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."origin_type", x."origin_id"::text, null::text, 'order', x."id"::text, null::text, null::numeric, x."placed_at"
      from "better_supabase"."orders" x where x."origin_id" is not null and x."origin_type" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'quote', x."quote_id"::text, null::text, 'order', x."id"::text, null::text, null::numeric, x."placed_at"
      from "better_supabase"."orders" x where x."quote_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."origin_type", x."origin_id"::text, null::text, 'quote', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."quotes" x where x."origin_id" is not null and x."origin_type" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'order', l."order_id"::text, x."order_line_id"::text, 'invoice', x."invoice_id"::text, null::text, sum(x."quantity")::numeric, min(x."created_at")
      from "better_supabase"."invoice_line_sources" x join "better_supabase"."order_lines" l on l."id" = x."order_line_id"
      group by x."tenant_id", l."order_id", x."order_line_id", x."invoice_id"
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'shipment', x."source_id"::text, null::text, 'invoice', x."invoice_id"::text, null::text, null::numeric, min(x."created_at")
      from "better_supabase"."invoice_line_sources" x where x."source" = 'shipment' group by x."tenant_id", x."source_id", x."invoice_id"
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'time_entry', x."entry_id"::text, null::text, 'invoice', x."invoice_id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."time_invoice_entries" x
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."origin_type", x."origin_id"::text, null::text, 'invoice', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."invoices" x where x."origin_id" is not null and x."origin_type" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'invoice', x."original_id"::text, null::text, 'invoice', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."invoices" x where x."original_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'purchase_order', x."purchase_order_id"::text, null::text, 'invoice', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."invoices" x where x."purchase_order_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."origin_type", x."origin_id"::text, null::text, 'employee', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."employees" x where x."origin_id" is not null and x."origin_type" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'rfq', x."id"::text, null::text, 'purchase_order', x."purchase_order_id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."rfqs" x where x."purchase_order_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."subject_type", x."subject_id"::text, null::text, 'payment', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."payments" x where x."subject_type" is not null and x."subject_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, s.source_type as source_type, s.source_id, s.source_line,
      s.target_type as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."target_type", x."target_id"::text, null::text, x."source_type", x."source_id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."relations" x where x."kind" = 'created_from'
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );
  alter table "better_supabase"."document_links" enable trigger "bsb_document_links_check";
end;
$$;
update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."purchase_orders" d
where x."target_type" = 'purchase_order' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('cancelled');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."orders" d
where x."target_type" = 'order' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('cancelled');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."quotes" d
where x."target_type" = 'quote' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('withdrawn');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."invoices" d
where x."target_type" = 'invoice' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('void');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."work_orders" d
where x."target_type" = 'work_order' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('cancelled');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."shipments" d
where x."target_type" = 'shipment' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('cancelled');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."payments" d
where x."target_type" = 'payment' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('failed', 'cancelled');

insert into better_supabase.blocks (name, version, mode)
values ('document-links', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block document-links@2 managed
-- @bsb-hash sha256:5eee969724c1cb7e08062819ca6aa3ecc5b8761c341ad22b018b29c90c0f0e94
-- Links between documents with the open quantity of every source line: copy a quote to an order, an order to a delivery or an invoice in parts, refuse a copy that takes more than a line has left, hand the quantity back when the copy is cancelled, refuse to cancel a document while a live copy of it exists, and close a document without a ledger or stock effect instead of cancelling it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Document links: which document was copied from which, line by line, with
-- the open quantity of every source line. A link that would take more than a
-- line has left is refused, cancelling a document fails while a live copy of
-- it exists, and closing a document stops further copies without touching
-- the ledger or stock.

-- A link from a source document to the document made from it, and for a line
-- the quantity it takes. It is the one store of lineage (ADR 1422). Links are append-only: a cancelled target releases
-- its links, which hands the quantity back to the source line.
create table "app_private"."document_links" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source_type" text not null constraint bsb_document_links_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "source_id" text not null constraint bsb_document_links_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200),
  "source_line_id" text constraint bsb_document_links_source_line_id_check check ("source_line_id" is null or length("source_line_id") >= 1 and length("source_line_id") <= 200),
  "target_type" text not null constraint bsb_document_links_target_type_check check ("target_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "target_id" text not null constraint bsb_document_links_target_id_check check (length("target_id") >= 1 and length("target_id") <= 200),
  "target_line_id" text constraint bsb_document_links_target_line_id_check check ("target_line_id" is null or length("target_line_id") >= 1 and length("target_line_id") <= 200),
  -- What the target line takes from the source line; null for a header link.
  "quantity" numeric constraint bsb_document_links_quantity_check check ("quantity" is null or "quantity" > 0),
  -- An amount in minor units, such as the share of a fee quote that was billed.
  "amount" bigint constraint bsb_document_links_amount_check check ("amount" is null or "amount" >= 0),
  -- copy: the target took the source's place or part of it, so the source can't
  -- be cancelled while the copy is live. lineage: only where it came from.
  "kind" text not null default 'copy' constraint bsb_document_links_kind_check check ("kind" in ('copy', 'lineage')),
  "created_by" uuid default auth.uid(),
  "created_at" timestamptz not null default now(),
  "released_at" timestamptz,
  "released_by" uuid,
  "release_reason" text constraint bsb_document_links_release_reason_check check ("release_reason" is null or length("release_reason") <= 2000),
  constraint bsb_document_links_check check (("source_line_id" is null) = ("quantity" is null)),
  constraint bsb_document_links_check1 check (not ("source_type" = "target_type" and "source_id" = "target_id")),
  constraint bsb_document_links_check2 check ("source_line_id" is null or "kind" = 'copy')
);
create index "document_links_source_idx" on "app_private"."document_links" ("tenant_id", "source_type", "source_id");
create index "document_links_target_idx" on "app_private"."document_links" ("tenant_id", "target_type", "target_id");
create index "document_links_line_idx" on "app_private"."document_links" ("source_type", "source_line_id") where "source_line_id" is not null and "released_at" is null;
alter table "app_private"."document_links" enable row level security;
revoke all on "app_private"."document_links" from public, anon, authenticated;
grant select on "app_private"."document_links" to authenticated;
grant all on "app_private"."document_links" to service_role;
create policy bsb_document_links_read on "app_private"."document_links"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- A document closed without a ledger or stock effect: no more copies are made
-- from it, and the ones already made stay. It can be reopened.
create table "app_private"."document_closures" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_document_closures_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_document_closures_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "closed_at" timestamptz not null default now(),
  "closed_by" uuid,
  "close_reason" text constraint bsb_document_closures_close_reason_check check ("close_reason" is null or length("close_reason") <= 2000),
  "reopened_at" timestamptz,
  "reopened_by" uuid,
  unique ("document_type", "document_id")
);
create index "document_closures_tenant_idx" on "app_private"."document_closures" ("tenant_id", "document_type");
alter table "app_private"."document_closures" enable row level security;
revoke all on "app_private"."document_closures" from public, anon, authenticated;
grant select on "app_private"."document_closures" to authenticated;
grant all on "app_private"."document_closures" to service_role;
create policy bsb_document_closures_read on "app_private"."document_closures"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- The tenant of a document type's header row, when blocks.document-links.on
-- names its table. A row that isn't there reads as null.
create or replace function "app_private"."link_header_tenant"(doc_type text, doc_id text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin

  return null;
end;
$$;
revoke execute on function "app_private"."link_header_tenant"(text, text) from public, anon, authenticated;

-- A source line's quantity, locked for update so two copies of one line queue.
create or replace function "app_private"."link_line_quantity"(doc_type text, doc_id text, line_id text)
returns numeric
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
begin

  raise exception 'this document type has no lines in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_LINES_UNKNOWN';
end;
$$;
revoke execute on function "app_private"."link_line_quantity"(text, text, text) from public, anon, authenticated;

create or replace function "app_private"."link_tolerance"(doc_type text)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
begin

  return 0;
end;
$$;
revoke execute on function "app_private"."link_tolerance"(text) from public, anon, authenticated;

-- Calls the app's function that creates a draft of the target type, as the
-- caller: the app's own checks and row level security decide what it may make.
-- copy_document is the way in, and it checks the link permission first.
create or replace function "app_private"."build_target"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb, params jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin

  raise exception 'this document type has no build function in blocks.document-links.on: create the draft yourself and call link_documents' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_MISSING';
end;
$$;
revoke execute on function "app_private"."build_target"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."build_target"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Raises while an approval request for the document is pending.
create or replace function "app_private"."assert_document_not_pending"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  null;
end;
$$;
revoke execute on function "app_private"."assert_document_not_pending"(uuid, text, text) from public, anon, authenticated;

-- Raises unless the document may be copied from or closed: it is not closed,
-- and no approval request for it is pending.
create or replace function "app_private"."assert_document_openable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "app_private"."document_closures" x
    where x."document_type" = assert_document_openable.doc_type and x."document_id" = assert_document_openable.doc_id and x."reopened_at" is null
  ) then
    raise exception 'this document is closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_CLOSED';
  end if;
  perform "app_private"."assert_document_not_pending"(assert_document_openable.tenant, assert_document_openable.doc_type, assert_document_openable.doc_id);
end;
$$;
revoke execute on function "app_private"."assert_document_openable"(uuid, text, text) from public, anon, authenticated;

-- Cancel is refused while a live copy of this document exists. A lineage link
-- (a payment of an order, a task from a case) takes nothing from it and does
-- not hold it. A document pending approval can't be cancelled either.
create or replace function "app_private"."assert_document_cancellable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "app_private"."document_links" x
    where x."tenant_id" = assert_document_cancellable.tenant and x."source_type" = assert_document_cancellable.doc_type
      and x."source_id" = assert_document_cancellable.doc_id and x."kind" = 'copy' and x."released_at" is null
  ) then
    raise exception 'a live document was copied from this one: cancel that first, or close this document' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_LIVE';
  end if;
  perform "app_private"."assert_document_not_pending"(assert_document_cancellable.tenant, assert_document_cancellable.doc_type, assert_document_cancellable.doc_id);
end;
$$;
revoke execute on function "app_private"."assert_document_cancellable"(uuid, text, text) from public, anon, authenticated;

-- Returns the quantities a cancelled document had taken from its sources.
create or replace function "app_private"."release_links_for"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link "app_private"."document_links"%rowtype;
  v_count integer := 0;
begin
  for v_link in
    update "app_private"."document_links" x set "released_at" = now(), "released_by" = auth.uid(), "release_reason" = nullif(trim(release_links_for.reason), '')
      where x."tenant_id" = release_links_for.tenant and x."target_type" = release_links_for.doc_type
        and x."target_id" = release_links_for.doc_id and x."released_at" is null
      returning x.*
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "app_private"."release_links_for"(uuid, text, text, text) from public, anon, authenticated;

-- Links are append-only: only a live link's release columns change, once.
create or replace function "app_private"."document_links_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'document links are append-only: release one instead of deleting it' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  if old."released_at" is not null
    or (to_jsonb(new) - 'released_at' - 'released_by' - 'release_reason')
      is distinct from (to_jsonb(old) - 'released_at' - 'released_by' - 'release_reason') then
    raise exception 'document links are append-only: only a live link can be released, once' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  return new;
end;
$$;
revoke execute on function "app_private"."document_links_guard"() from public, anon, authenticated;

-- A link to a source line can't take more than the line's quantity, with the
-- type's tolerance, over its live links to documents of the same type: an
-- order line is delivered in full and invoiced in full, and neither takes from
-- the other. The line is locked first, so two copies made at once queue
-- instead of both passing.
create or replace function "app_private"."document_links_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
  v_header uuid;
  v_used numeric;
begin
  v_header := "app_private"."link_header_tenant"(new."source_type", new."source_id");
  if v_header is not null and v_header is distinct from new."tenant_id" then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  if new."source_line_id" is not null and new."released_at" is null then
    v_quantity := "app_private"."link_line_quantity"(new."source_type", new."source_id", new."source_line_id");
    if v_quantity is null then
      raise exception 'the source line is not a line of the source document' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_LINE_NOT_FOUND';
    end if;
    select coalesce(sum(x."quantity"), 0) into v_used from "app_private"."document_links" x
      where x."source_type" = new."source_type" and x."source_line_id" = new."source_line_id" and x."target_type" = new."target_type" and x."released_at" is null;
    if v_used + new."quantity" > v_quantity * (1 + "app_private"."link_tolerance"(new."source_type")) then
      raise exception 'the line has less left than this link takes: copy no more than its open quantity' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_OVER_QUANTITY';
    end if;
  end if;
  return new;
end;
$$;
revoke execute on function "app_private"."document_links_check"() from public, anon, authenticated;

-- Row trigger on a header table: a status change to cancelled fails while a
-- live document was copied from it, and otherwise hands the quantities it
-- had taken back to its sources. Arguments: type, id, tenant and status
-- columns, a json list of cancelled statuses.
create or replace function "app_private"."document_links_cancel_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb := to_jsonb(old);
  v_new jsonb := to_jsonb(new);
  v_values jsonb := tg_argv[4]::jsonb;
  v_id text := v_new ->> tg_argv[1];
  v_tenant uuid := (v_new ->> tg_argv[2])::uuid;
begin
  if v_values ? (v_new ->> tg_argv[3]) and not (v_values ? (v_old ->> tg_argv[3])) then
    perform "app_private"."assert_document_cancellable"(v_tenant, tg_argv[0], v_id);
    perform "app_private"."release_links_for"(v_tenant, tg_argv[0], v_id, 'document cancelled');
  end if;
  return new;
end;
$$;
revoke execute on function "app_private"."document_links_cancel_guard"() from public, anon, authenticated;
create trigger "bsb_document_links_guard" before update or delete on "app_private"."document_links"
  for each row execute function "app_private"."document_links_guard"();
create trigger "bsb_document_links_check" before insert on "app_private"."document_links"
  for each row execute function "app_private"."document_links_check"();


-- The lines of a document with what was copied and what is open for copies to
-- target_type. Without one, what the type that took the most has taken.

create or replace function "app_private"."get_document_lines"(tenant uuid, doc_type text, doc_id text, target_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_header uuid;
begin
  if not false then
    raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
  end if;
  v_header := "app_private"."link_header_tenant"(get_document_lines.doc_type, get_document_lines.doc_id);
  if v_header is distinct from get_document_lines.tenant or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_lines.tenant, 'document_links.read'), false))
    or get_document_lines.doc_type = any ("app_private"."hidden_document_types"(get_document_lines.tenant)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;

  raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "app_private"."get_document_lines"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."get_document_lines"(uuid, text, text, text) to authenticated, service_role;

-- Records that a document was made from another: the lines it took with their
-- quantities, or the two headers. Every conversion of the installed blocks
-- calls it in its own transaction, after its own permission check, and so does
-- link_documents. kind copy holds the source: it must be open, and it can't be
-- cancelled while the copy is live. kind lineage only remembers where the
-- document came from, and adds nothing to a pair that is linked already. A pair
-- of headers is linked once.
create or replace function "app_private"."record_document_flow"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy', amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_link "app_private"."document_links"%rowtype;
  v_line jsonb;
  v_made jsonb := '[]'::jsonb;
begin
  if record_document_flow.kind = 'copy' then
    perform "app_private"."assert_document_openable"(record_document_flow.tenant, record_document_flow.source_type, record_document_flow.source_id);
  end if;
  if record_document_flow.lines is null or jsonb_array_length(record_document_flow.lines) = 0 then
    select * into v_link from "app_private"."document_links" x
    where x."tenant_id" = record_document_flow.tenant and x."source_type" = record_document_flow.source_type and x."source_id" = record_document_flow.source_id
      and x."target_type" = record_document_flow.target_type and x."target_id" = record_document_flow.target_id
      and x."released_at" is null
      and (record_document_flow.kind = 'lineage' or (x."source_line_id" is null and x."kind" = 'copy'))
    limit 1;
    if found then
      return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
    end if;
    insert into "app_private"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, null, record_document_flow.target_type, record_document_flow.target_id, null, null, record_document_flow.amount, record_document_flow.kind)
      returning * into v_link;
    null;
    return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
  end if;
  for v_line in select e from jsonb_array_elements(record_document_flow.lines) e loop
    insert into "app_private"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, nullif(v_line ->> 'sourceLineId', ''), record_document_flow.target_type, record_document_flow.target_id, nullif(v_line ->> 'targetLineId', ''),
        nullif(v_line ->> 'quantity', '')::numeric, nullif(v_line ->> 'amount', '')::bigint, record_document_flow.kind)
      returning * into v_link;
    null;
    v_made := v_made || jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason");
  end loop;
  return v_made;
end;
$$;
revoke execute on function "app_private"."record_document_flow"(uuid, text, text, text, text, jsonb, text, bigint) from public, anon, authenticated;

-- Links existing documents: header to header, or line to line with the
-- quantity each line takes. Each line is { sourceLineId, targetLineId?,
-- quantity, amount? }; without lines the link is between the headers. kind
-- lineage only records where the target came from and takes no lines.

create or replace function "app_private"."link_documents"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_header uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', link_documents.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to link documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if link_documents.lines is not null and jsonb_typeof(link_documents.lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if coalesce(link_documents.kind, '') not in ('copy', 'lineage') or (link_documents.kind = 'lineage' and link_documents.lines is not null) then
    raise exception 'kind is copy or lineage, and lineage takes no lines' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_header := "app_private"."link_header_tenant"(link_documents.source_type, link_documents.source_id);
  if v_header is not null and v_header <> link_documents.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  return "app_private"."record_document_flow"(link_documents.tenant, link_documents.source_type, link_documents.source_id, link_documents.target_type, link_documents.target_id, link_documents.lines, link_documents.kind);
end;
$$;
revoke execute on function "app_private"."link_documents"(uuid, text, text, text, text, jsonb, text) from public, anon;
grant execute on function "app_private"."link_documents"(uuid, text, text, text, text, jsonb, text) to authenticated, service_role;

-- Copy to: makes a draft of the target type with the chosen quantities, by
-- the build function of blocks.document-links.on, and writes the links in the
-- same transaction. Without lines it copies every line's open quantity. It
-- runs as the caller, so the build function creates the draft under the
-- caller's own row level security; the links go through link_documents.
create or replace function "app_private"."copy_document"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb default null, params jsonb default '{}')
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_lines jsonb;
  v_result jsonb;
  v_target text;
  v_links jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', copy_document.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to copy documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_lines := copy_document.lines;
  if v_lines is null then
    select coalesce(jsonb_agg(jsonb_build_object('sourceLineId', e ->> 'sourceLineId', 'quantity', e ->> 'open')), '[]'::jsonb) into v_lines
      from jsonb_array_elements("app_private"."get_document_lines"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type)) e
      where (e ->> 'open')::numeric > 0;
  elsif jsonb_typeof(v_lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_result := "app_private"."build_target"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_lines, coalesce(copy_document.params, '{}'::jsonb));
  v_target := v_result ->> 'id';
  if v_target is null then
    raise exception 'the build function returns { id, lines: [{ sourceLineId, targetLineId }] }' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_INVALID';
  end if;
  v_links := "app_private"."link_documents"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_target,
    (select jsonb_agg(l || jsonb_build_object('targetLineId', (
        select m ->> 'targetLineId' from jsonb_array_elements(coalesce(v_result -> 'lines', '[]'::jsonb)) m where m ->> 'sourceLineId' = l ->> 'sourceLineId' limit 1)))
      from jsonb_array_elements(v_lines) l));
  return jsonb_build_object('targetType', copy_document.target_type, 'targetId', v_target, 'links', v_links);
end;
$$;
revoke execute on function "app_private"."copy_document"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."copy_document"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Hands the quantities a target document took back to its sources, as when
-- the target is cancelled outside a status the module watches.
create or replace function "app_private"."release_document_links"(tenant uuid, target_type text, target_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', release_document_links.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to release document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  return "app_private"."release_links_for"(release_document_links.tenant, release_document_links.target_type, release_document_links.target_id, release_document_links.reason);
end;
$$;
revoke execute on function "app_private"."release_document_links"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."release_document_links"(uuid, text, text, text) to authenticated, service_role;

-- Closes a document: no more copies, no ledger or stock effect, the copies
-- already made stay as they are. A closed document can be reopened.
create or replace function "app_private"."close_document"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "app_private"."document_closures"%rowtype;
  v_header uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', close_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to close documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_header := "app_private"."link_header_tenant"(close_document.doc_type, close_document.doc_id);
  if v_header is not null and v_header <> close_document.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  perform "app_private"."assert_document_openable"(close_document.tenant, close_document.doc_type, close_document.doc_id);
  insert into "app_private"."document_closures" ("tenant_id", "document_type", "document_id", "close_reason", "closed_by")
    values (tenant, close_document.doc_type, close_document.doc_id, nullif(trim(close_document.reason), ''), auth.uid())
    on conflict ("document_type", "document_id") do update
      set "closed_at" = now(), "closed_by" = auth.uid(), "close_reason" = excluded."close_reason",
        "reopened_at" = null, "reopened_by" = null
    returning * into v_closure;
  null;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "app_private"."close_document"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."close_document"(uuid, text, text, text) to authenticated, service_role;

create or replace function "app_private"."reopen_document"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "app_private"."document_closures"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', reopen_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to reopen documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  update "app_private"."document_closures" x set "reopened_at" = now(), "reopened_by" = auth.uid()
    where x."tenant_id" = reopen_document.tenant and x."document_type" = reopen_document.doc_type
      and x."document_id" = reopen_document.doc_id and x."reopened_at" is null
    returning * into v_closure;
  if not found then
    raise exception 'this document is not closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_NOT_CLOSED';
  end if;
  null;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "app_private"."reopen_document"(uuid, text, text) from public, anon;
grant execute on function "app_private"."reopen_document"(uuid, text, text) to authenticated, service_role;

create or replace function "app_private"."get_document_closure"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "app_private"."document_closures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_closure.tenant, 'document_links.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  select * into v_closure from "app_private"."document_closures" x
    where x."tenant_id" = get_document_closure.tenant and x."document_type" = get_document_closure.doc_type and x."document_id" = get_document_closure.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', get_document_closure.tenant, 'documentType', get_document_closure.doc_type,
      'documentId', get_document_closure.doc_id, 'closed', false, 'closedAt', null, 'closedBy', null, 'closeReason', null,
      'reopenedAt', null, 'reopenedBy', null);
  end if;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "app_private"."get_document_closure"(uuid, text, text) from public, anon;
grant execute on function "app_private"."get_document_closure"(uuid, text, text) to authenticated, service_role;

-- The document types of which the caller may read none in this organization.
create or replace function "app_private"."hidden_document_types"(tenant uuid)
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[] := '{}';
begin
  return v_hidden;
end;
$$;
revoke execute on function "app_private"."hidden_document_types"(uuid) from public, anon, authenticated;

-- Whether the caller can read this document of the organization. It runs as
-- the caller, so the document's own row level security answers. A type no
-- block owns and config.recordTypes does not name is never readable here, and
-- neither is a table the caller has no select on.
create or replace function "app_private"."document_readable"(tenant uuid, doc_type text, doc_id text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin

  return false;
exception when insufficient_privilege then
  return false;
end;
$$;
revoke execute on function "app_private"."document_readable"(uuid, text, text) from public, anon;
grant execute on function "app_private"."document_readable"(uuid, text, text) to authenticated, service_role;

-- The documents one step from a document: what it was made from (sources) or
-- what was made from it (targets). A pair with several links is one entry,
-- released once all of them are.
create or replace function "app_private"."document_neighbors"(tenant uuid, doc_type text, doc_id text, direction text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[];
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', document_neighbors.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_hidden := "app_private"."hidden_document_types"(document_neighbors.tenant);
  return coalesce((
    select jsonb_agg(jsonb_build_object('type', n.other_type, 'id', n.other_id, 'kind', n.link_kind, 'releasedAt', n.released) order by n.first_at, n.other_type, n.other_id)
    from (
      select case when document_neighbors.direction = 'sources' then x."source_type" else x."target_type" end as other_type,
        case when document_neighbors.direction = 'sources' then x."source_id" else x."target_id" end as other_id,
        min(x."kind") as link_kind, min(x."created_at") as first_at,
        case when bool_or(x."released_at" is null) then null else max(x."released_at") end as released
      from "app_private"."document_links" x
      where x."tenant_id" = document_neighbors.tenant
        and ((document_neighbors.direction = 'sources' and x."target_type" = document_neighbors.doc_type and x."target_id" = document_neighbors.doc_id)
          or (document_neighbors.direction = 'targets' and x."source_type" = document_neighbors.doc_type and x."source_id" = document_neighbors.doc_id))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
      group by 1, 2
    ) n
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."document_neighbors"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."document_neighbors"(uuid, text, text, text) to authenticated, service_role;

-- The chain a document belongs to, nearest first: direction is sources (what
-- it was made from), targets (what was made from it) or both. Every document
-- in it is one the caller can read. The walk stops at a document they can't,
-- and says nothing about it or about what lies behind it. truncated says that
-- the caller can read more than the trace returned.
create or replace function "app_private"."trace_document"(tenant uuid, doc_type text, doc_id text, direction text default 'sources', max_depth integer default 20)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_documents jsonb := '[]'::jsonb;
  v_seen text[] := array[trace_document.doc_type || ':' || trace_document.doc_id];
  v_depth integer := least(greatest(coalesce(trace_document.max_depth, 20), 1), 50);
  v_ways text[];
  v_way text;
  v_frontier jsonb;
  v_next jsonb;
  v_from jsonb;
  v_edge jsonb;
  v_truncated boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', trace_document.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if coalesce(trace_document.direction, '') not in ('sources', 'targets', 'both') then
    raise exception 'direction is sources, targets or both' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if not coalesce("app_private"."document_readable"(trace_document.tenant, trace_document.doc_type, trace_document.doc_id), false) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  v_ways := case when trace_document.direction = 'both' then array['sources', 'targets'] else array[trace_document.direction] end;
  foreach v_way in array v_ways loop
    v_frontier := jsonb_build_array(jsonb_build_object('type', trace_document.doc_type, 'id', trace_document.doc_id));
    -- The step past the last one only asks whether there is more to read.
    for v_step in 1..v_depth + 1 loop
      v_next := '[]'::jsonb;
      for v_from in select e from jsonb_array_elements(v_frontier) e loop
        for v_edge in select e from jsonb_array_elements("app_private"."document_neighbors"(trace_document.tenant, v_from ->> 'type', v_from ->> 'id', v_way)) e loop
          continue when ((v_edge ->> 'type') || ':' || (v_edge ->> 'id')) = any (v_seen);
          v_seen := v_seen || ((v_edge ->> 'type') || ':' || (v_edge ->> 'id'));
          continue when not coalesce("app_private"."document_readable"(trace_document.tenant, v_edge ->> 'type', v_edge ->> 'id'), false);
          if v_step > v_depth then
            v_truncated := true;
            continue;
          end if;
          if jsonb_array_length(v_documents) >= 500 then
            return jsonb_build_object('documents', v_documents, 'truncated', true);
          end if;
          v_documents := v_documents || jsonb_build_array(v_edge || jsonb_build_object('depth', v_step,
            'direction', v_way, 'via', jsonb_build_object('type', v_from ->> 'type', 'id', v_from ->> 'id')));
          v_next := v_next || jsonb_build_array(v_edge);
        end loop;
      end loop;
      exit when jsonb_array_length(v_next) = 0;
      v_frontier := v_next;
    end loop;
  end loop;
  return jsonb_build_object('documents', v_documents, 'truncated', v_truncated);
end;
$$;
revoke execute on function "app_private"."trace_document"(uuid, text, text, text, integer) from public, anon;
grant execute on function "app_private"."trace_document"(uuid, text, text, text, integer) to authenticated, service_role;

-- Links, latest first, without those that name a kind of document the caller
-- may not read. filters is { sourceType, sourceId, targetType, targetId, kind
-- (each a value or a list), live, search, sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "app_private"."list_document_links"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_document_links.filters, '{}'::jsonb);
  v_hidden text[] := "app_private"."hidden_document_types"(list_document_links.tenant);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_document_links.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('sourceType', 'targetType') then
      raise exception 'facet is one of sourceType, targetType' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'sourceType' then (x."source_type")::text when 'targetType' then (x."target_type")::text end) as v
      from "app_private"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "app_private"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "app_private"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_document_links"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_document_links"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."document_links" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."document_links" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."document_links" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."document_links" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."document_closures" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."document_closures" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."document_closures" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."document_closures" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block-data document-links
-- @bsb-hash sha256:7c0ad9b4a64ab4639344e4c196aa32d0e33d054b1ce690da7d8b24845ee5e762
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-links', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block document-links@2 managed
-- @bsb-hash sha256:03a2a0d683a1fbb8d8f6f4ff3e4fd820d9973edab828e7eb85dd58d9db584b62
-- Links between documents with the open quantity of every source line: copy a quote to an order, an order to a delivery or an invoice in parts, refuse a copy that takes more than a line has left, hand the quantity back when the copy is cancelled, refuse to cancel a document while a live copy of it exists, and close a document without a ledger or stock effect instead of cancelling it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Document links: which document was copied from which, line by line, with
-- the open quantity of every source line. A link that would take more than a
-- line has left is refused, cancelling a document fails while a live copy of
-- it exists, and closing a document stops further copies without touching
-- the ledger or stock.

-- A link from a source document to the document made from it, and for a line
-- the quantity it takes. It is the one store of lineage (ADR 1422). Links are append-only: a cancelled target releases
-- its links, which hands the quantity back to the source line.
create table "better_supabase"."document_links" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source_type" text not null constraint bsb_document_links_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "source_id" text not null constraint bsb_document_links_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200),
  "source_line_id" text constraint bsb_document_links_source_line_id_check check ("source_line_id" is null or length("source_line_id") >= 1 and length("source_line_id") <= 200),
  "target_type" text not null constraint bsb_document_links_target_type_check check ("target_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "target_id" text not null constraint bsb_document_links_target_id_check check (length("target_id") >= 1 and length("target_id") <= 200),
  "target_line_id" text constraint bsb_document_links_target_line_id_check check ("target_line_id" is null or length("target_line_id") >= 1 and length("target_line_id") <= 200),
  -- What the target line takes from the source line; null for a header link.
  "quantity" numeric constraint bsb_document_links_quantity_check check ("quantity" is null or "quantity" > 0),
  -- An amount in minor units, such as the share of a fee quote that was billed.
  "amount" bigint constraint bsb_document_links_amount_check check ("amount" is null or "amount" >= 0),
  -- copy: the target took the source's place or part of it, so the source can't
  -- be cancelled while the copy is live. lineage: only where it came from.
  "kind" text not null default 'copy' constraint bsb_document_links_kind_check check ("kind" in ('copy', 'lineage')),
  "created_by" uuid default auth.uid(),
  "created_at" timestamptz not null default now(),
  "released_at" timestamptz,
  "released_by" uuid,
  "release_reason" text constraint bsb_document_links_release_reason_check check ("release_reason" is null or length("release_reason") <= 2000),
  constraint bsb_document_links_check check (("source_line_id" is null) = ("quantity" is null)),
  constraint bsb_document_links_check1 check (not ("source_type" = "target_type" and "source_id" = "target_id")),
  constraint bsb_document_links_check2 check ("source_line_id" is null or "kind" = 'copy')
);
create index "document_links_source_idx" on "better_supabase"."document_links" ("tenant_id", "source_type", "source_id");
create index "document_links_target_idx" on "better_supabase"."document_links" ("tenant_id", "target_type", "target_id");
create index "document_links_line_idx" on "better_supabase"."document_links" ("source_type", "source_line_id") where "source_line_id" is not null and "released_at" is null;
alter table "better_supabase"."document_links" enable row level security;
revoke all on "better_supabase"."document_links" from public, anon, authenticated;
grant select on "better_supabase"."document_links" to authenticated;
grant all on "better_supabase"."document_links" to service_role;
create policy bsb_document_links_read on "better_supabase"."document_links"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- A document closed without a ledger or stock effect: no more copies are made
-- from it, and the ones already made stay. It can be reopened.
create table "better_supabase"."document_closures" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "document_type" text not null constraint bsb_document_closures_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_document_closures_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "closed_at" timestamptz not null default now(),
  "closed_by" uuid,
  "close_reason" text constraint bsb_document_closures_close_reason_check check ("close_reason" is null or length("close_reason") <= 2000),
  "reopened_at" timestamptz,
  "reopened_by" uuid,
  unique ("document_type", "document_id")
);
create index "document_closures_tenant_idx" on "better_supabase"."document_closures" ("tenant_id", "document_type");
alter table "better_supabase"."document_closures" enable row level security;
revoke all on "better_supabase"."document_closures" from public, anon, authenticated;
grant select on "better_supabase"."document_closures" to authenticated;
grant all on "better_supabase"."document_closures" to service_role;
create policy bsb_document_closures_read on "better_supabase"."document_closures"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- The tenant of a document type's header row, when blocks.document-links.on
-- names its table. A row that isn't there reads as null.
create or replace function "better_supabase"."link_header_tenant"(doc_type text, doc_id text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin

  return null;
end;
$$;
revoke execute on function "better_supabase"."link_header_tenant"(text, text) from public, anon, authenticated;

-- A source line's quantity, locked for update so two copies of one line queue.
create or replace function "better_supabase"."link_line_quantity"(doc_type text, doc_id text, line_id text)
returns numeric
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
begin

  raise exception 'this document type has no lines in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_LINES_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."link_line_quantity"(text, text, text) from public, anon, authenticated;

create or replace function "better_supabase"."link_tolerance"(doc_type text)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
begin

  return 0;
end;
$$;
revoke execute on function "better_supabase"."link_tolerance"(text) from public, anon, authenticated;

-- Calls the app's function that creates a draft of the target type, as the
-- caller: the app's own checks and row level security decide what it may make.
-- copy_document is the way in, and it checks the link permission first.
create or replace function "better_supabase"."build_target"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb, params jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin

  raise exception 'this document type has no build function in blocks.document-links.on: create the draft yourself and call link_documents' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_MISSING';
end;
$$;
revoke execute on function "better_supabase"."build_target"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."build_target"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Raises while an approval request for the document is pending.
create or replace function "better_supabase"."assert_document_not_pending"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  null;
end;
$$;
revoke execute on function "better_supabase"."assert_document_not_pending"(uuid, text, text) from public, anon, authenticated;

-- Raises unless the document may be copied from or closed: it is not closed,
-- and no approval request for it is pending.
create or replace function "better_supabase"."assert_document_openable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."document_closures" x
    where x."document_type" = assert_document_openable.doc_type and x."document_id" = assert_document_openable.doc_id and x."reopened_at" is null
  ) then
    raise exception 'this document is closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_CLOSED';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_openable.tenant, assert_document_openable.doc_type, assert_document_openable.doc_id);
end;
$$;
revoke execute on function "better_supabase"."assert_document_openable"(uuid, text, text) from public, anon, authenticated;

-- Cancel is refused while a live copy of this document exists. A lineage link
-- (a payment of an order, a task from a case) takes nothing from it and does
-- not hold it. A document pending approval can't be cancelled either.
create or replace function "better_supabase"."assert_document_cancellable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."document_links" x
    where x."tenant_id" = assert_document_cancellable.tenant and x."source_type" = assert_document_cancellable.doc_type
      and x."source_id" = assert_document_cancellable.doc_id and x."kind" = 'copy' and x."released_at" is null
  ) then
    raise exception 'a live document was copied from this one: cancel that first, or close this document' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_LIVE';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_cancellable.tenant, assert_document_cancellable.doc_type, assert_document_cancellable.doc_id);
end;
$$;
revoke execute on function "better_supabase"."assert_document_cancellable"(uuid, text, text) from public, anon, authenticated;

-- Returns the quantities a cancelled document had taken from its sources.
create or replace function "better_supabase"."release_links_for"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_count integer := 0;
begin
  for v_link in
    update "better_supabase"."document_links" x set "released_at" = now(), "released_by" = auth.uid(), "release_reason" = nullif(trim(release_links_for.reason), '')
      where x."tenant_id" = release_links_for.tenant and x."target_type" = release_links_for.doc_type
        and x."target_id" = release_links_for.doc_id and x."released_at" is null
      returning x.*
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."release_links_for"(uuid, text, text, text) from public, anon, authenticated;

-- Links are append-only: only a live link's release columns change, once.
create or replace function "better_supabase"."document_links_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'document links are append-only: release one instead of deleting it' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  if old."released_at" is not null
    or (to_jsonb(new) - 'released_at' - 'released_by' - 'release_reason')
      is distinct from (to_jsonb(old) - 'released_at' - 'released_by' - 'release_reason') then
    raise exception 'document links are append-only: only a live link can be released, once' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_guard"() from public, anon, authenticated;

-- A link to a source line can't take more than the line's quantity, with the
-- type's tolerance, over its live links to documents of the same type: an
-- order line is delivered in full and invoiced in full, and neither takes from
-- the other. The line is locked first, so two copies made at once queue
-- instead of both passing.
create or replace function "better_supabase"."document_links_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
  v_header uuid;
  v_used numeric;
begin
  v_header := "better_supabase"."link_header_tenant"(new."source_type", new."source_id");
  if v_header is not null and v_header is distinct from new."tenant_id" then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  if new."source_line_id" is not null and new."released_at" is null then
    v_quantity := "better_supabase"."link_line_quantity"(new."source_type", new."source_id", new."source_line_id");
    if v_quantity is null then
      raise exception 'the source line is not a line of the source document' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_LINE_NOT_FOUND';
    end if;
    select coalesce(sum(x."quantity"), 0) into v_used from "better_supabase"."document_links" x
      where x."source_type" = new."source_type" and x."source_line_id" = new."source_line_id" and x."target_type" = new."target_type" and x."released_at" is null;
    if v_used + new."quantity" > v_quantity * (1 + "better_supabase"."link_tolerance"(new."source_type")) then
      raise exception 'the line has less left than this link takes: copy no more than its open quantity' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_OVER_QUANTITY';
    end if;
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_check"() from public, anon, authenticated;

-- Row trigger on a header table: a status change to cancelled fails while a
-- live document was copied from it, and otherwise hands the quantities it
-- had taken back to its sources. Arguments: type, id, tenant and status
-- columns, a json list of cancelled statuses.
create or replace function "better_supabase"."document_links_cancel_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb := to_jsonb(old);
  v_new jsonb := to_jsonb(new);
  v_values jsonb := tg_argv[4]::jsonb;
  v_id text := v_new ->> tg_argv[1];
  v_tenant uuid := (v_new ->> tg_argv[2])::uuid;
begin
  if v_values ? (v_new ->> tg_argv[3]) and not (v_values ? (v_old ->> tg_argv[3])) then
    perform "better_supabase"."assert_document_cancellable"(v_tenant, tg_argv[0], v_id);
    perform "better_supabase"."release_links_for"(v_tenant, tg_argv[0], v_id, 'document cancelled');
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_cancel_guard"() from public, anon, authenticated;
create trigger "bsb_document_links_guard" before update or delete on "better_supabase"."document_links"
  for each row execute function "better_supabase"."document_links_guard"();
create trigger "bsb_document_links_check" before insert on "better_supabase"."document_links"
  for each row execute function "better_supabase"."document_links_check"();


-- The lines of a document with what was copied and what is open for copies to
-- target_type. Without one, what the type that took the most has taken.

create or replace function "better_supabase"."get_document_lines"(tenant uuid, doc_type text, doc_id text, target_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_header uuid;
begin
  if not false then
    raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(get_document_lines.doc_type, get_document_lines.doc_id);
  if v_header is distinct from get_document_lines.tenant or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_lines.tenant, 'document_links.read'), false))
    or get_document_lines.doc_type = any ("better_supabase"."hidden_document_types"(get_document_lines.tenant)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;

  raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."get_document_lines"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."get_document_lines"(uuid, text, text, text) to authenticated, service_role;

-- Records that a document was made from another: the lines it took with their
-- quantities, or the two headers. Every conversion of the installed blocks
-- calls it in its own transaction, after its own permission check, and so does
-- link_documents. kind copy holds the source: it must be open, and it can't be
-- cancelled while the copy is live. kind lineage only remembers where the
-- document came from, and adds nothing to a pair that is linked already. A pair
-- of headers is linked once.
create or replace function "better_supabase"."record_document_flow"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy', amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_line jsonb;
  v_made jsonb := '[]'::jsonb;
begin
  if record_document_flow.kind = 'copy' then
    perform "better_supabase"."assert_document_openable"(record_document_flow.tenant, record_document_flow.source_type, record_document_flow.source_id);
  end if;
  if record_document_flow.lines is null or jsonb_array_length(record_document_flow.lines) = 0 then
    select * into v_link from "better_supabase"."document_links" x
    where x."tenant_id" = record_document_flow.tenant and x."source_type" = record_document_flow.source_type and x."source_id" = record_document_flow.source_id
      and x."target_type" = record_document_flow.target_type and x."target_id" = record_document_flow.target_id
      and x."released_at" is null
      and (record_document_flow.kind = 'lineage' or (x."source_line_id" is null and x."kind" = 'copy'))
    limit 1;
    if found then
      return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
    end if;
    insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, null, record_document_flow.target_type, record_document_flow.target_id, null, null, record_document_flow.amount, record_document_flow.kind)
      returning * into v_link;
    null;
    return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
  end if;
  for v_line in select e from jsonb_array_elements(record_document_flow.lines) e loop
    insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, nullif(v_line ->> 'sourceLineId', ''), record_document_flow.target_type, record_document_flow.target_id, nullif(v_line ->> 'targetLineId', ''),
        nullif(v_line ->> 'quantity', '')::numeric, nullif(v_line ->> 'amount', '')::bigint, record_document_flow.kind)
      returning * into v_link;
    null;
    v_made := v_made || jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason");
  end loop;
  return v_made;
end;
$$;
revoke execute on function "better_supabase"."record_document_flow"(uuid, text, text, text, text, jsonb, text, bigint) from public, anon, authenticated;

-- Links existing documents: header to header, or line to line with the
-- quantity each line takes. Each line is { sourceLineId, targetLineId?,
-- quantity, amount? }; without lines the link is between the headers. kind
-- lineage only records where the target came from and takes no lines.

create or replace function "better_supabase"."link_documents"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_header uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', link_documents.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to link documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if link_documents.lines is not null and jsonb_typeof(link_documents.lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if coalesce(link_documents.kind, '') not in ('copy', 'lineage') or (link_documents.kind = 'lineage' and link_documents.lines is not null) then
    raise exception 'kind is copy or lineage, and lineage takes no lines' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_header := "better_supabase"."link_header_tenant"(link_documents.source_type, link_documents.source_id);
  if v_header is not null and v_header <> link_documents.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  return "better_supabase"."record_document_flow"(link_documents.tenant, link_documents.source_type, link_documents.source_id, link_documents.target_type, link_documents.target_id, link_documents.lines, link_documents.kind);
end;
$$;
revoke execute on function "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) to authenticated, service_role;

-- Copy to: makes a draft of the target type with the chosen quantities, by
-- the build function of blocks.document-links.on, and writes the links in the
-- same transaction. Without lines it copies every line's open quantity. It
-- runs as the caller, so the build function creates the draft under the
-- caller's own row level security; the links go through link_documents.
create or replace function "better_supabase"."copy_document"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb default null, params jsonb default '{}')
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_lines jsonb;
  v_result jsonb;
  v_target text;
  v_links jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', copy_document.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to copy documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_lines := copy_document.lines;
  if v_lines is null then
    select coalesce(jsonb_agg(jsonb_build_object('sourceLineId', e ->> 'sourceLineId', 'quantity', e ->> 'open')), '[]'::jsonb) into v_lines
      from jsonb_array_elements("better_supabase"."get_document_lines"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type)) e
      where (e ->> 'open')::numeric > 0;
  elsif jsonb_typeof(v_lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_result := "better_supabase"."build_target"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_lines, coalesce(copy_document.params, '{}'::jsonb));
  v_target := v_result ->> 'id';
  if v_target is null then
    raise exception 'the build function returns { id, lines: [{ sourceLineId, targetLineId }] }' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_INVALID';
  end if;
  v_links := "better_supabase"."link_documents"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_target,
    (select jsonb_agg(l || jsonb_build_object('targetLineId', (
        select m ->> 'targetLineId' from jsonb_array_elements(coalesce(v_result -> 'lines', '[]'::jsonb)) m where m ->> 'sourceLineId' = l ->> 'sourceLineId' limit 1)))
      from jsonb_array_elements(v_lines) l));
  return jsonb_build_object('targetType', copy_document.target_type, 'targetId', v_target, 'links', v_links);
end;
$$;
revoke execute on function "better_supabase"."copy_document"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."copy_document"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Hands the quantities a target document took back to its sources, as when
-- the target is cancelled outside a status the module watches.
create or replace function "better_supabase"."release_document_links"(tenant uuid, target_type text, target_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', release_document_links.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to release document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  return "better_supabase"."release_links_for"(release_document_links.tenant, release_document_links.target_type, release_document_links.target_id, release_document_links.reason);
end;
$$;
revoke execute on function "better_supabase"."release_document_links"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."release_document_links"(uuid, text, text, text) to authenticated, service_role;

-- Closes a document: no more copies, no ledger or stock effect, the copies
-- already made stay as they are. A closed document can be reopened.
create or replace function "better_supabase"."close_document"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
  v_header uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', close_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to close documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(close_document.doc_type, close_document.doc_id);
  if v_header is not null and v_header <> close_document.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  perform "better_supabase"."assert_document_openable"(close_document.tenant, close_document.doc_type, close_document.doc_id);
  insert into "better_supabase"."document_closures" ("tenant_id", "document_type", "document_id", "close_reason", "closed_by")
    values (tenant, close_document.doc_type, close_document.doc_id, nullif(trim(close_document.reason), ''), auth.uid())
    on conflict ("document_type", "document_id") do update
      set "closed_at" = now(), "closed_by" = auth.uid(), "close_reason" = excluded."close_reason",
        "reopened_at" = null, "reopened_by" = null
    returning * into v_closure;
  null;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."close_document"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."close_document"(uuid, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."reopen_document"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', reopen_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to reopen documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  update "better_supabase"."document_closures" x set "reopened_at" = now(), "reopened_by" = auth.uid()
    where x."tenant_id" = reopen_document.tenant and x."document_type" = reopen_document.doc_type
      and x."document_id" = reopen_document.doc_id and x."reopened_at" is null
    returning * into v_closure;
  if not found then
    raise exception 'this document is not closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_NOT_CLOSED';
  end if;
  null;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."reopen_document"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."reopen_document"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."get_document_closure"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_closure.tenant, 'document_links.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  select * into v_closure from "better_supabase"."document_closures" x
    where x."tenant_id" = get_document_closure.tenant and x."document_type" = get_document_closure.doc_type and x."document_id" = get_document_closure.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', get_document_closure.tenant, 'documentType', get_document_closure.doc_type,
      'documentId', get_document_closure.doc_id, 'closed', false, 'closedAt', null, 'closedBy', null, 'closeReason', null,
      'reopenedAt', null, 'reopenedBy', null);
  end if;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."get_document_closure"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."get_document_closure"(uuid, text, text) to authenticated, service_role;

-- The document types of which the caller may read none in this organization.
create or replace function "better_supabase"."hidden_document_types"(tenant uuid)
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[] := '{}';
begin
  return v_hidden;
end;
$$;
revoke execute on function "better_supabase"."hidden_document_types"(uuid) from public, anon, authenticated;

-- Whether the caller can read this document of the organization. It runs as
-- the caller, so the document's own row level security answers. A type no
-- block owns and config.recordTypes does not name is never readable here, and
-- neither is a table the caller has no select on.
create or replace function "better_supabase"."document_readable"(tenant uuid, doc_type text, doc_id text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin

  return false;
exception when insufficient_privilege then
  return false;
end;
$$;
revoke execute on function "better_supabase"."document_readable"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."document_readable"(uuid, text, text) to authenticated, service_role;

-- The documents one step from a document: what it was made from (sources) or
-- what was made from it (targets). A pair with several links is one entry,
-- released once all of them are.
create or replace function "better_supabase"."document_neighbors"(tenant uuid, doc_type text, doc_id text, direction text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[];
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', document_neighbors.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_hidden := "better_supabase"."hidden_document_types"(document_neighbors.tenant);
  return coalesce((
    select jsonb_agg(jsonb_build_object('type', n.other_type, 'id', n.other_id, 'kind', n.link_kind, 'releasedAt', n.released) order by n.first_at, n.other_type, n.other_id)
    from (
      select case when document_neighbors.direction = 'sources' then x."source_type" else x."target_type" end as other_type,
        case when document_neighbors.direction = 'sources' then x."source_id" else x."target_id" end as other_id,
        min(x."kind") as link_kind, min(x."created_at") as first_at,
        case when bool_or(x."released_at" is null) then null else max(x."released_at") end as released
      from "better_supabase"."document_links" x
      where x."tenant_id" = document_neighbors.tenant
        and ((document_neighbors.direction = 'sources' and x."target_type" = document_neighbors.doc_type and x."target_id" = document_neighbors.doc_id)
          or (document_neighbors.direction = 'targets' and x."source_type" = document_neighbors.doc_type and x."source_id" = document_neighbors.doc_id))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
      group by 1, 2
    ) n
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."document_neighbors"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."document_neighbors"(uuid, text, text, text) to authenticated, service_role;

-- The chain a document belongs to, nearest first: direction is sources (what
-- it was made from), targets (what was made from it) or both. Every document
-- in it is one the caller can read. The walk stops at a document they can't,
-- and says nothing about it or about what lies behind it. truncated says that
-- the caller can read more than the trace returned.
create or replace function "better_supabase"."trace_document"(tenant uuid, doc_type text, doc_id text, direction text default 'sources', max_depth integer default 20)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_documents jsonb := '[]'::jsonb;
  v_seen text[] := array[trace_document.doc_type || ':' || trace_document.doc_id];
  v_depth integer := least(greatest(coalesce(trace_document.max_depth, 20), 1), 50);
  v_ways text[];
  v_way text;
  v_frontier jsonb;
  v_next jsonb;
  v_from jsonb;
  v_edge jsonb;
  v_truncated boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', trace_document.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if coalesce(trace_document.direction, '') not in ('sources', 'targets', 'both') then
    raise exception 'direction is sources, targets or both' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if not coalesce("better_supabase"."document_readable"(trace_document.tenant, trace_document.doc_type, trace_document.doc_id), false) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  v_ways := case when trace_document.direction = 'both' then array['sources', 'targets'] else array[trace_document.direction] end;
  foreach v_way in array v_ways loop
    v_frontier := jsonb_build_array(jsonb_build_object('type', trace_document.doc_type, 'id', trace_document.doc_id));
    -- The step past the last one only asks whether there is more to read.
    for v_step in 1..v_depth + 1 loop
      v_next := '[]'::jsonb;
      for v_from in select e from jsonb_array_elements(v_frontier) e loop
        for v_edge in select e from jsonb_array_elements("better_supabase"."document_neighbors"(trace_document.tenant, v_from ->> 'type', v_from ->> 'id', v_way)) e loop
          continue when ((v_edge ->> 'type') || ':' || (v_edge ->> 'id')) = any (v_seen);
          v_seen := v_seen || ((v_edge ->> 'type') || ':' || (v_edge ->> 'id'));
          continue when not coalesce("better_supabase"."document_readable"(trace_document.tenant, v_edge ->> 'type', v_edge ->> 'id'), false);
          if v_step > v_depth then
            v_truncated := true;
            continue;
          end if;
          if jsonb_array_length(v_documents) >= 500 then
            return jsonb_build_object('documents', v_documents, 'truncated', true);
          end if;
          v_documents := v_documents || jsonb_build_array(v_edge || jsonb_build_object('depth', v_step,
            'direction', v_way, 'via', jsonb_build_object('type', v_from ->> 'type', 'id', v_from ->> 'id')));
          v_next := v_next || jsonb_build_array(v_edge);
        end loop;
      end loop;
      exit when jsonb_array_length(v_next) = 0;
      v_frontier := v_next;
    end loop;
  end loop;
  return jsonb_build_object('documents', v_documents, 'truncated', v_truncated);
end;
$$;
revoke execute on function "better_supabase"."trace_document"(uuid, text, text, text, integer) from public, anon;
grant execute on function "better_supabase"."trace_document"(uuid, text, text, text, integer) to authenticated, service_role;

-- Links, latest first, without those that name a kind of document the caller
-- may not read. filters is { sourceType, sourceId, targetType, targetId, kind
-- (each a value or a list), live, search, sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_document_links"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_document_links.filters, '{}'::jsonb);
  v_hidden text[] := "better_supabase"."hidden_document_types"(list_document_links.tenant);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_document_links.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('sourceType', 'targetType') then
      raise exception 'facet is one of sourceType, targetType' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'sourceType' then (x."source_type")::text when 'targetType' then (x."target_type")::text end) as v
      from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_document_links"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_document_links"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."document_links" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."document_links" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."document_links" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."document_links" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."document_closures" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."document_closures" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."document_closures" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."document_closures" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- blocks.document-links.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."build_target"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb, params jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."build_target"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."build_target"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "api"."build_target"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."get_document_lines"(tenant uuid, doc_type text, doc_id text, target_type text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_document_lines"($1, $2, $3, $4) $$;
revoke execute on function "api"."get_document_lines"(uuid, text, text, text) from public, anon;
grant execute on function "api"."get_document_lines"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."link_documents"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."link_documents"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."link_documents"(uuid, text, text, text, text, jsonb, text) from public, anon;
grant execute on function "api"."link_documents"(uuid, text, text, text, text, jsonb, text) to authenticated, service_role;

create or replace function "api"."copy_document"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb default null, params jsonb default '{}')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."copy_document"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."copy_document"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "api"."copy_document"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."release_document_links"(tenant uuid, target_type text, target_id text, reason text default null)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."release_document_links"($1, $2, $3, $4) $$;
revoke execute on function "api"."release_document_links"(uuid, text, text, text) from public, anon;
grant execute on function "api"."release_document_links"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."close_document"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."close_document"($1, $2, $3, $4) $$;
revoke execute on function "api"."close_document"(uuid, text, text, text) from public, anon;
grant execute on function "api"."close_document"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."reopen_document"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reopen_document"($1, $2, $3) $$;
revoke execute on function "api"."reopen_document"(uuid, text, text) from public, anon;
grant execute on function "api"."reopen_document"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."get_document_closure"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_document_closure"($1, $2, $3) $$;
revoke execute on function "api"."get_document_closure"(uuid, text, text) from public, anon;
grant execute on function "api"."get_document_closure"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."trace_document"(tenant uuid, doc_type text, doc_id text, direction text default 'sources', max_depth integer default 20)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."trace_document"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."trace_document"(uuid, text, text, text, integer) from public, anon;
grant execute on function "api"."trace_document"(uuid, text, text, text, integer) to authenticated, service_role;

create or replace function "api"."list_document_links"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_document_links"($1, $2) $$;
revoke execute on function "api"."list_document_links"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_document_links"(uuid, jsonb) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block-data document-links
-- @bsb-hash sha256:7c0ad9b4a64ab4639344e4c196aa32d0e33d054b1ce690da7d8b24845ee5e762
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-links', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block document-links@2 managed
-- @bsb-hash sha256:8693e21044b47e334d5966af945c5dbc0ab6730726eaaf3261215e4b823d9607
-- Links between documents with the open quantity of every source line: copy a quote to an order, an order to a delivery or an invoice in parts, refuse a copy that takes more than a line has left, hand the quantity back when the copy is cancelled, refuse to cancel a document while a live copy of it exists, and close a document without a ledger or stock effect instead of cancelling it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Document links: which document was copied from which, line by line, with
-- the open quantity of every source line. A link that would take more than a
-- line has left is refused, cancelling a document fails while a live copy of
-- it exists, and closing a document stops further copies without touching
-- the ledger or stock.

-- A link from a source document to the document made from it, and for a line
-- the quantity it takes. It is the one store of lineage (ADR 1422). Links are append-only: a cancelled target releases
-- its links, which hands the quantity back to the source line.
-- better_supabase.document_links is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."document_links" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."document_links" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."document_links" add column if not exists "source_type" text constraint bsb_document_links_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."document_links" add column if not exists "source_id" text constraint bsb_document_links_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200);
alter table "better_supabase"."document_links" add column if not exists "source_line_id" text constraint bsb_document_links_source_line_id_check check ("source_line_id" is null or length("source_line_id") >= 1 and length("source_line_id") <= 200);
alter table "better_supabase"."document_links" add column if not exists "target_type" text constraint bsb_document_links_target_type_check check ("target_type" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."document_links" add column if not exists "target_id" text constraint bsb_document_links_target_id_check check (length("target_id") >= 1 and length("target_id") <= 200);
alter table "better_supabase"."document_links" add column if not exists "target_line_id" text constraint bsb_document_links_target_line_id_check check ("target_line_id" is null or length("target_line_id") >= 1 and length("target_line_id") <= 200);
alter table "better_supabase"."document_links" add column if not exists "quantity" numeric constraint bsb_document_links_quantity_check check ("quantity" is null or "quantity" > 0);
alter table "better_supabase"."document_links" add column if not exists "amount" bigint constraint bsb_document_links_amount_check check ("amount" is null or "amount" >= 0);
alter table "better_supabase"."document_links" add column if not exists "kind" text not null default 'copy' constraint bsb_document_links_kind_check check ("kind" in ('copy', 'lineage'));
alter table "better_supabase"."document_links" add column if not exists "created_by" uuid default auth.uid();
alter table "better_supabase"."document_links" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."document_links" add column if not exists "released_at" timestamptz;
alter table "better_supabase"."document_links" add column if not exists "released_by" uuid;
alter table "better_supabase"."document_links" add column if not exists "release_reason" text constraint bsb_document_links_release_reason_check check ("release_reason" is null or length("release_reason") <= 2000);
create index if not exists "document_links_id_idx" on "better_supabase"."document_links" ("id");
create index if not exists "document_links_source_idx" on "better_supabase"."document_links" ("tenant_id", "source_type", "source_id");
create index if not exists "document_links_target_idx" on "better_supabase"."document_links" ("tenant_id", "target_type", "target_id");
create index if not exists "document_links_line_idx" on "better_supabase"."document_links" ("source_type", "source_line_id") where "source_line_id" is not null and "released_at" is null;
alter table "better_supabase"."document_links" enable row level security;
grant select on "better_supabase"."document_links" to authenticated;
grant all on "better_supabase"."document_links" to service_role;
create policy bsb_document_links_select on "better_supabase"."document_links"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- A document closed without a ledger or stock effect: no more copies are made
-- from it, and the ones already made stay. It can be reopened.
-- better_supabase.document_closures is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."document_closures" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."document_closures" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."document_closures" add column if not exists "document_type" text constraint bsb_document_closures_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$');
alter table "better_supabase"."document_closures" add column if not exists "document_id" text constraint bsb_document_closures_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200);
alter table "better_supabase"."document_closures" add column if not exists "closed_at" timestamptz not null default now();
alter table "better_supabase"."document_closures" add column if not exists "closed_by" uuid;
alter table "better_supabase"."document_closures" add column if not exists "close_reason" text constraint bsb_document_closures_close_reason_check check ("close_reason" is null or length("close_reason") <= 2000);
alter table "better_supabase"."document_closures" add column if not exists "reopened_at" timestamptz;
alter table "better_supabase"."document_closures" add column if not exists "reopened_by" uuid;
create index if not exists "document_closures_id_idx" on "better_supabase"."document_closures" ("id");
create unique index if not exists "bsb_document_closures_document_key" on "better_supabase"."document_closures" ("document_type", "document_id");
create index if not exists "document_closures_tenant_idx" on "better_supabase"."document_closures" ("tenant_id", "document_type");
alter table "better_supabase"."document_closures" enable row level security;
grant select on "better_supabase"."document_closures" to authenticated;
grant all on "better_supabase"."document_closures" to service_role;
create policy bsb_document_closures_select on "better_supabase"."document_closures"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- The tenant of a document type's header row, when blocks.document-links.on
-- names its table. A row that isn't there reads as null.
create or replace function "better_supabase"."link_header_tenant"(doc_type text, doc_id text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin

  return null;
end;
$$;
revoke execute on function "better_supabase"."link_header_tenant"(text, text) from public, anon, authenticated;

-- A source line's quantity, locked for update so two copies of one line queue.
create or replace function "better_supabase"."link_line_quantity"(doc_type text, doc_id text, line_id text)
returns numeric
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
begin

  raise exception 'this document type has no lines in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_LINES_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."link_line_quantity"(text, text, text) from public, anon, authenticated;

create or replace function "better_supabase"."link_tolerance"(doc_type text)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
begin

  return 0;
end;
$$;
revoke execute on function "better_supabase"."link_tolerance"(text) from public, anon, authenticated;

-- Calls the app's function that creates a draft of the target type, as the
-- caller: the app's own checks and row level security decide what it may make.
-- copy_document is the way in, and it checks the link permission first.
create or replace function "better_supabase"."build_target"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb, params jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin

  raise exception 'this document type has no build function in blocks.document-links.on: create the draft yourself and call link_documents' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_MISSING';
end;
$$;
revoke execute on function "better_supabase"."build_target"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."build_target"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Raises while an approval request for the document is pending.
create or replace function "better_supabase"."assert_document_not_pending"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  null;
end;
$$;
revoke execute on function "better_supabase"."assert_document_not_pending"(uuid, text, text) from public, anon, authenticated;

-- Raises unless the document may be copied from or closed: it is not closed,
-- and no approval request for it is pending.
create or replace function "better_supabase"."assert_document_openable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."document_closures" x
    where x."document_type" = assert_document_openable.doc_type and x."document_id" = assert_document_openable.doc_id and x."reopened_at" is null
  ) then
    raise exception 'this document is closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_CLOSED';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_openable.tenant, assert_document_openable.doc_type, assert_document_openable.doc_id);
end;
$$;
revoke execute on function "better_supabase"."assert_document_openable"(uuid, text, text) from public, anon, authenticated;

-- Cancel is refused while a live copy of this document exists. A lineage link
-- (a payment of an order, a task from a case) takes nothing from it and does
-- not hold it. A document pending approval can't be cancelled either.
create or replace function "better_supabase"."assert_document_cancellable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."document_links" x
    where x."tenant_id" = assert_document_cancellable.tenant and x."source_type" = assert_document_cancellable.doc_type
      and x."source_id" = assert_document_cancellable.doc_id and x."kind" = 'copy' and x."released_at" is null
  ) then
    raise exception 'a live document was copied from this one: cancel that first, or close this document' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_LIVE';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_cancellable.tenant, assert_document_cancellable.doc_type, assert_document_cancellable.doc_id);
end;
$$;
revoke execute on function "better_supabase"."assert_document_cancellable"(uuid, text, text) from public, anon, authenticated;

-- Returns the quantities a cancelled document had taken from its sources.
create or replace function "better_supabase"."release_links_for"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_count integer := 0;
begin
  for v_link in
    update "better_supabase"."document_links" x set "released_at" = now(), "released_by" = auth.uid(), "release_reason" = nullif(trim(release_links_for.reason), '')
      where x."tenant_id" = release_links_for.tenant and x."target_type" = release_links_for.doc_type
        and x."target_id" = release_links_for.doc_id and x."released_at" is null
      returning x.*
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."release_links_for"(uuid, text, text, text) from public, anon, authenticated;

-- Links are append-only: only a live link's release columns change, once.
create or replace function "better_supabase"."document_links_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'document links are append-only: release one instead of deleting it' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  if old."released_at" is not null
    or (to_jsonb(new) - 'released_at' - 'released_by' - 'release_reason')
      is distinct from (to_jsonb(old) - 'released_at' - 'released_by' - 'release_reason') then
    raise exception 'document links are append-only: only a live link can be released, once' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_guard"() from public, anon, authenticated;

-- A link to a source line can't take more than the line's quantity, with the
-- type's tolerance, over its live links to documents of the same type: an
-- order line is delivered in full and invoiced in full, and neither takes from
-- the other. The line is locked first, so two copies made at once queue
-- instead of both passing.
create or replace function "better_supabase"."document_links_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
  v_header uuid;
  v_used numeric;
begin
  v_header := "better_supabase"."link_header_tenant"(new."source_type", new."source_id");
  if v_header is not null and v_header is distinct from new."tenant_id" then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  if new."source_line_id" is not null and new."released_at" is null then
    v_quantity := "better_supabase"."link_line_quantity"(new."source_type", new."source_id", new."source_line_id");
    if v_quantity is null then
      raise exception 'the source line is not a line of the source document' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_LINE_NOT_FOUND';
    end if;
    select coalesce(sum(x."quantity"), 0) into v_used from "better_supabase"."document_links" x
      where x."source_type" = new."source_type" and x."source_line_id" = new."source_line_id" and x."target_type" = new."target_type" and x."released_at" is null;
    if v_used + new."quantity" > v_quantity * (1 + "better_supabase"."link_tolerance"(new."source_type")) then
      raise exception 'the line has less left than this link takes: copy no more than its open quantity' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_OVER_QUANTITY';
    end if;
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_check"() from public, anon, authenticated;

-- Row trigger on a header table: a status change to cancelled fails while a
-- live document was copied from it, and otherwise hands the quantities it
-- had taken back to its sources. Arguments: type, id, tenant and status
-- columns, a json list of cancelled statuses.
create or replace function "better_supabase"."document_links_cancel_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb := to_jsonb(old);
  v_new jsonb := to_jsonb(new);
  v_values jsonb := tg_argv[4]::jsonb;
  v_id text := v_new ->> tg_argv[1];
  v_tenant uuid := (v_new ->> tg_argv[2])::uuid;
begin
  if v_values ? (v_new ->> tg_argv[3]) and not (v_values ? (v_old ->> tg_argv[3])) then
    perform "better_supabase"."assert_document_cancellable"(v_tenant, tg_argv[0], v_id);
    perform "better_supabase"."release_links_for"(v_tenant, tg_argv[0], v_id, 'document cancelled');
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_cancel_guard"() from public, anon, authenticated;
create trigger "bsb_document_links_guard" before update or delete on "better_supabase"."document_links"
  for each row execute function "better_supabase"."document_links_guard"();
create trigger "bsb_document_links_check" before insert on "better_supabase"."document_links"
  for each row execute function "better_supabase"."document_links_check"();


-- The lines of a document with what was copied and what is open for copies to
-- target_type. Without one, what the type that took the most has taken.

create or replace function "better_supabase"."get_document_lines"(tenant uuid, doc_type text, doc_id text, target_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_header uuid;
begin
  if not false then
    raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(get_document_lines.doc_type, get_document_lines.doc_id);
  if v_header is distinct from get_document_lines.tenant or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_lines.tenant, 'document_links.read'), false))
    or get_document_lines.doc_type = any ("better_supabase"."hidden_document_types"(get_document_lines.tenant)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;

  raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."get_document_lines"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."get_document_lines"(uuid, text, text, text) to authenticated, service_role;

-- Records that a document was made from another: the lines it took with their
-- quantities, or the two headers. Every conversion of the installed blocks
-- calls it in its own transaction, after its own permission check, and so does
-- link_documents. kind copy holds the source: it must be open, and it can't be
-- cancelled while the copy is live. kind lineage only remembers where the
-- document came from, and adds nothing to a pair that is linked already. A pair
-- of headers is linked once.
create or replace function "better_supabase"."record_document_flow"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy', amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_line jsonb;
  v_made jsonb := '[]'::jsonb;
begin
  if record_document_flow.kind = 'copy' then
    perform "better_supabase"."assert_document_openable"(record_document_flow.tenant, record_document_flow.source_type, record_document_flow.source_id);
  end if;
  if record_document_flow.lines is null or jsonb_array_length(record_document_flow.lines) = 0 then
    select * into v_link from "better_supabase"."document_links" x
    where x."tenant_id" = record_document_flow.tenant and x."source_type" = record_document_flow.source_type and x."source_id" = record_document_flow.source_id
      and x."target_type" = record_document_flow.target_type and x."target_id" = record_document_flow.target_id
      and x."released_at" is null
      and (record_document_flow.kind = 'lineage' or (x."source_line_id" is null and x."kind" = 'copy'))
    limit 1;
    if found then
      return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
    end if;
    insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, null, record_document_flow.target_type, record_document_flow.target_id, null, null, record_document_flow.amount, record_document_flow.kind)
      returning * into v_link;
    null;
    return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
  end if;
  for v_line in select e from jsonb_array_elements(record_document_flow.lines) e loop
    insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, nullif(v_line ->> 'sourceLineId', ''), record_document_flow.target_type, record_document_flow.target_id, nullif(v_line ->> 'targetLineId', ''),
        nullif(v_line ->> 'quantity', '')::numeric, nullif(v_line ->> 'amount', '')::bigint, record_document_flow.kind)
      returning * into v_link;
    null;
    v_made := v_made || jsonb_build_object('id', v_link."id", 'organizationId', v_link."tenant_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason");
  end loop;
  return v_made;
end;
$$;
revoke execute on function "better_supabase"."record_document_flow"(uuid, text, text, text, text, jsonb, text, bigint) from public, anon, authenticated;

-- Links existing documents: header to header, or line to line with the
-- quantity each line takes. Each line is { sourceLineId, targetLineId?,
-- quantity, amount? }; without lines the link is between the headers. kind
-- lineage only records where the target came from and takes no lines.

create or replace function "better_supabase"."link_documents"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_header uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', link_documents.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to link documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if link_documents.lines is not null and jsonb_typeof(link_documents.lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if coalesce(link_documents.kind, '') not in ('copy', 'lineage') or (link_documents.kind = 'lineage' and link_documents.lines is not null) then
    raise exception 'kind is copy or lineage, and lineage takes no lines' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_header := "better_supabase"."link_header_tenant"(link_documents.source_type, link_documents.source_id);
  if v_header is not null and v_header <> link_documents.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  return "better_supabase"."record_document_flow"(link_documents.tenant, link_documents.source_type, link_documents.source_id, link_documents.target_type, link_documents.target_id, link_documents.lines, link_documents.kind);
end;
$$;
revoke execute on function "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) to authenticated, service_role;

-- Copy to: makes a draft of the target type with the chosen quantities, by
-- the build function of blocks.document-links.on, and writes the links in the
-- same transaction. Without lines it copies every line's open quantity. It
-- runs as the caller, so the build function creates the draft under the
-- caller's own row level security; the links go through link_documents.
create or replace function "better_supabase"."copy_document"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb default null, params jsonb default '{}')
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_lines jsonb;
  v_result jsonb;
  v_target text;
  v_links jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', copy_document.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to copy documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_lines := copy_document.lines;
  if v_lines is null then
    select coalesce(jsonb_agg(jsonb_build_object('sourceLineId', e ->> 'sourceLineId', 'quantity', e ->> 'open')), '[]'::jsonb) into v_lines
      from jsonb_array_elements("better_supabase"."get_document_lines"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type)) e
      where (e ->> 'open')::numeric > 0;
  elsif jsonb_typeof(v_lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_result := "better_supabase"."build_target"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_lines, coalesce(copy_document.params, '{}'::jsonb));
  v_target := v_result ->> 'id';
  if v_target is null then
    raise exception 'the build function returns { id, lines: [{ sourceLineId, targetLineId }] }' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_INVALID';
  end if;
  v_links := "better_supabase"."link_documents"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_target,
    (select jsonb_agg(l || jsonb_build_object('targetLineId', (
        select m ->> 'targetLineId' from jsonb_array_elements(coalesce(v_result -> 'lines', '[]'::jsonb)) m where m ->> 'sourceLineId' = l ->> 'sourceLineId' limit 1)))
      from jsonb_array_elements(v_lines) l));
  return jsonb_build_object('targetType', copy_document.target_type, 'targetId', v_target, 'links', v_links);
end;
$$;
revoke execute on function "better_supabase"."copy_document"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."copy_document"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Hands the quantities a target document took back to its sources, as when
-- the target is cancelled outside a status the module watches.
create or replace function "better_supabase"."release_document_links"(tenant uuid, target_type text, target_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', release_document_links.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to release document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  return "better_supabase"."release_links_for"(release_document_links.tenant, release_document_links.target_type, release_document_links.target_id, release_document_links.reason);
end;
$$;
revoke execute on function "better_supabase"."release_document_links"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."release_document_links"(uuid, text, text, text) to authenticated, service_role;

-- Closes a document: no more copies, no ledger or stock effect, the copies
-- already made stay as they are. A closed document can be reopened.
create or replace function "better_supabase"."close_document"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
  v_header uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', close_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to close documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(close_document.doc_type, close_document.doc_id);
  if v_header is not null and v_header <> close_document.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  perform "better_supabase"."assert_document_openable"(close_document.tenant, close_document.doc_type, close_document.doc_id);
  insert into "better_supabase"."document_closures" ("tenant_id", "document_type", "document_id", "close_reason", "closed_by")
    values (tenant, close_document.doc_type, close_document.doc_id, nullif(trim(close_document.reason), ''), auth.uid())
    on conflict ("document_type", "document_id") do update
      set "closed_at" = now(), "closed_by" = auth.uid(), "close_reason" = excluded."close_reason",
        "reopened_at" = null, "reopened_by" = null
    returning * into v_closure;
  null;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."close_document"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."close_document"(uuid, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."reopen_document"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', reopen_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to reopen documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  update "better_supabase"."document_closures" x set "reopened_at" = now(), "reopened_by" = auth.uid()
    where x."tenant_id" = reopen_document.tenant and x."document_type" = reopen_document.doc_type
      and x."document_id" = reopen_document.doc_id and x."reopened_at" is null
    returning * into v_closure;
  if not found then
    raise exception 'this document is not closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_NOT_CLOSED';
  end if;
  null;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."reopen_document"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."reopen_document"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."get_document_closure"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_closure.tenant, 'document_links.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  select * into v_closure from "better_supabase"."document_closures" x
    where x."tenant_id" = get_document_closure.tenant and x."document_type" = get_document_closure.doc_type and x."document_id" = get_document_closure.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', get_document_closure.tenant, 'documentType', get_document_closure.doc_type,
      'documentId', get_document_closure.doc_id, 'closed', false, 'closedAt', null, 'closedBy', null, 'closeReason', null,
      'reopenedAt', null, 'reopenedBy', null);
  end if;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."tenant_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."get_document_closure"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."get_document_closure"(uuid, text, text) to authenticated, service_role;

-- The document types of which the caller may read none in this organization.
create or replace function "better_supabase"."hidden_document_types"(tenant uuid)
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[] := '{}';
begin
  return v_hidden;
end;
$$;
revoke execute on function "better_supabase"."hidden_document_types"(uuid) from public, anon, authenticated;

-- Whether the caller can read this document of the organization. It runs as
-- the caller, so the document's own row level security answers. A type no
-- block owns and config.recordTypes does not name is never readable here, and
-- neither is a table the caller has no select on.
create or replace function "better_supabase"."document_readable"(tenant uuid, doc_type text, doc_id text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin

  return false;
exception when insufficient_privilege then
  return false;
end;
$$;
revoke execute on function "better_supabase"."document_readable"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."document_readable"(uuid, text, text) to authenticated, service_role;

-- The documents one step from a document: what it was made from (sources) or
-- what was made from it (targets). A pair with several links is one entry,
-- released once all of them are.
create or replace function "better_supabase"."document_neighbors"(tenant uuid, doc_type text, doc_id text, direction text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[];
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', document_neighbors.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_hidden := "better_supabase"."hidden_document_types"(document_neighbors.tenant);
  return coalesce((
    select jsonb_agg(jsonb_build_object('type', n.other_type, 'id', n.other_id, 'kind', n.link_kind, 'releasedAt', n.released) order by n.first_at, n.other_type, n.other_id)
    from (
      select case when document_neighbors.direction = 'sources' then x."source_type" else x."target_type" end as other_type,
        case when document_neighbors.direction = 'sources' then x."source_id" else x."target_id" end as other_id,
        min(x."kind") as link_kind, min(x."created_at") as first_at,
        case when bool_or(x."released_at" is null) then null else max(x."released_at") end as released
      from "better_supabase"."document_links" x
      where x."tenant_id" = document_neighbors.tenant
        and ((document_neighbors.direction = 'sources' and x."target_type" = document_neighbors.doc_type and x."target_id" = document_neighbors.doc_id)
          or (document_neighbors.direction = 'targets' and x."source_type" = document_neighbors.doc_type and x."source_id" = document_neighbors.doc_id))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
      group by 1, 2
    ) n
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."document_neighbors"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."document_neighbors"(uuid, text, text, text) to authenticated, service_role;

-- The chain a document belongs to, nearest first: direction is sources (what
-- it was made from), targets (what was made from it) or both. Every document
-- in it is one the caller can read. The walk stops at a document they can't,
-- and says nothing about it or about what lies behind it. truncated says that
-- the caller can read more than the trace returned.
create or replace function "better_supabase"."trace_document"(tenant uuid, doc_type text, doc_id text, direction text default 'sources', max_depth integer default 20)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_documents jsonb := '[]'::jsonb;
  v_seen text[] := array[trace_document.doc_type || ':' || trace_document.doc_id];
  v_depth integer := least(greatest(coalesce(trace_document.max_depth, 20), 1), 50);
  v_ways text[];
  v_way text;
  v_frontier jsonb;
  v_next jsonb;
  v_from jsonb;
  v_edge jsonb;
  v_truncated boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', trace_document.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if coalesce(trace_document.direction, '') not in ('sources', 'targets', 'both') then
    raise exception 'direction is sources, targets or both' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if not coalesce("better_supabase"."document_readable"(trace_document.tenant, trace_document.doc_type, trace_document.doc_id), false) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  v_ways := case when trace_document.direction = 'both' then array['sources', 'targets'] else array[trace_document.direction] end;
  foreach v_way in array v_ways loop
    v_frontier := jsonb_build_array(jsonb_build_object('type', trace_document.doc_type, 'id', trace_document.doc_id));
    -- The step past the last one only asks whether there is more to read.
    for v_step in 1..v_depth + 1 loop
      v_next := '[]'::jsonb;
      for v_from in select e from jsonb_array_elements(v_frontier) e loop
        for v_edge in select e from jsonb_array_elements("better_supabase"."document_neighbors"(trace_document.tenant, v_from ->> 'type', v_from ->> 'id', v_way)) e loop
          continue when ((v_edge ->> 'type') || ':' || (v_edge ->> 'id')) = any (v_seen);
          v_seen := v_seen || ((v_edge ->> 'type') || ':' || (v_edge ->> 'id'));
          continue when not coalesce("better_supabase"."document_readable"(trace_document.tenant, v_edge ->> 'type', v_edge ->> 'id'), false);
          if v_step > v_depth then
            v_truncated := true;
            continue;
          end if;
          if jsonb_array_length(v_documents) >= 500 then
            return jsonb_build_object('documents', v_documents, 'truncated', true);
          end if;
          v_documents := v_documents || jsonb_build_array(v_edge || jsonb_build_object('depth', v_step,
            'direction', v_way, 'via', jsonb_build_object('type', v_from ->> 'type', 'id', v_from ->> 'id')));
          v_next := v_next || jsonb_build_array(v_edge);
        end loop;
      end loop;
      exit when jsonb_array_length(v_next) = 0;
      v_frontier := v_next;
    end loop;
  end loop;
  return jsonb_build_object('documents', v_documents, 'truncated', v_truncated);
end;
$$;
revoke execute on function "better_supabase"."trace_document"(uuid, text, text, text, integer) from public, anon;
grant execute on function "better_supabase"."trace_document"(uuid, text, text, text, integer) to authenticated, service_role;

-- Links, latest first, without those that name a kind of document the caller
-- may not read. filters is { sourceType, sourceId, targetType, targetId, kind
-- (each a value or a list), live, search, sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_document_links"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_document_links.filters, '{}'::jsonb);
  v_hidden text[] := "better_supabase"."hidden_document_types"(list_document_links.tenant);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_document_links.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('sourceType', 'targetType') then
      raise exception 'facet is one of sourceType, targetType' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'sourceType' then (x."source_type")::text when 'targetType' then (x."target_type")::text end) as v
      from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_document_links"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_document_links"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."document_links" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."document_links" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."document_links" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."document_links" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."document_closures" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."document_closures" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."document_closures" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."document_closures" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block-data document-links
-- @bsb-hash sha256:7c0ad9b4a64ab4639344e4c196aa32d0e33d054b1ce690da7d8b24845ee5e762
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-links', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block document-links@2 managed
-- @bsb-hash sha256:8424894873befc8bef611d7a60238b2672e3a5560ed9459a257b49bacc89ca27
-- Links between documents with the open quantity of every source line: copy a quote to an order, an order to a delivery or an invoice in parts, refuse a copy that takes more than a line has left, hand the quantity back when the copy is cancelled, refuse to cancel a document while a live copy of it exists, and close a document without a ledger or stock effect instead of cancelling it.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Document links: which document was copied from which, line by line, with
-- the open quantity of every source line. A link that would take more than a
-- line has left is refused, cancelling a document fails while a live copy of
-- it exists, and closing a document stops further copies without touching
-- the ledger or stock.

-- A link from a source document to the document made from it, and for a line
-- the quantity it takes. It is the one store of lineage (ADR 1422). Links are append-only: a cancelled target releases
-- its links, which hands the quantity back to the source line.
create table "better_supabase"."document_links" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "source_type" text not null constraint bsb_document_links_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "source_id" text not null constraint bsb_document_links_source_id_check check (length("source_id") >= 1 and length("source_id") <= 200),
  "source_line_id" text constraint bsb_document_links_source_line_id_check check ("source_line_id" is null or length("source_line_id") >= 1 and length("source_line_id") <= 200),
  "target_type" text not null constraint bsb_document_links_target_type_check check ("target_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "target_id" text not null constraint bsb_document_links_target_id_check check (length("target_id") >= 1 and length("target_id") <= 200),
  "target_line_id" text constraint bsb_document_links_target_line_id_check check ("target_line_id" is null or length("target_line_id") >= 1 and length("target_line_id") <= 200),
  -- What the target line takes from the source line; null for a header link.
  "quantity" numeric constraint bsb_document_links_quantity_check check ("quantity" is null or "quantity" > 0),
  -- An amount in minor units, such as the share of a fee quote that was billed.
  "amount" bigint constraint bsb_document_links_amount_check check ("amount" is null or "amount" >= 0),
  -- copy: the target took the source's place or part of it, so the source can't
  -- be cancelled while the copy is live. lineage: only where it came from.
  "kind" text not null default 'copy' constraint bsb_document_links_kind_check check ("kind" in ('copy', 'lineage')),
  "created_by" uuid default auth.uid(),
  "created_at" timestamptz not null default now(),
  "released_at" timestamptz,
  "released_by" uuid,
  "release_reason" text constraint bsb_document_links_release_reason_check check ("release_reason" is null or length("release_reason") <= 2000),
  constraint bsb_document_links_check check (("source_line_id" is null) = ("quantity" is null)),
  constraint bsb_document_links_check1 check (not ("source_type" = "target_type" and "source_id" = "target_id")),
  constraint bsb_document_links_check2 check ("source_line_id" is null or "kind" = 'copy')
);
create index "document_links_source_idx" on "better_supabase"."document_links" ("org_id", "source_type", "source_id");
create index "document_links_target_idx" on "better_supabase"."document_links" ("org_id", "target_type", "target_id");
create index "document_links_line_idx" on "better_supabase"."document_links" ("source_type", "source_line_id") where "source_line_id" is not null and "released_at" is null;
alter table "better_supabase"."document_links" enable row level security;
revoke all on "better_supabase"."document_links" from public, anon, authenticated;
grant select on "better_supabase"."document_links" to authenticated;
grant all on "better_supabase"."document_links" to service_role;
create policy bsb_document_links_read on "better_supabase"."document_links"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- A document closed without a ledger or stock effect: no more copies are made
-- from it, and the ones already made stay. It can be reopened.
create table "better_supabase"."document_closures" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "document_type" text not null constraint bsb_document_closures_document_type_check check ("document_type" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "document_id" text not null constraint bsb_document_closures_document_id_check check (length("document_id") >= 1 and length("document_id") <= 200),
  "closed_at" timestamptz not null default now(),
  "closed_by" uuid,
  "close_reason" text constraint bsb_document_closures_close_reason_check check ("close_reason" is null or length("close_reason") <= 2000),
  "reopened_at" timestamptz,
  "reopened_by" uuid,
  unique ("document_type", "document_id")
);
create index "document_closures_tenant_idx" on "better_supabase"."document_closures" ("org_id", "document_type");
alter table "better_supabase"."document_closures" enable row level security;
revoke all on "better_supabase"."document_closures" from public, anon, authenticated;
grant select on "better_supabase"."document_closures" to authenticated;
grant all on "better_supabase"."document_closures" to service_role;
create policy bsb_document_closures_read on "better_supabase"."document_closures"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))));

-- The tenant of a document type's header row, when blocks.document-links.on
-- names its table. A row that isn't there reads as null.
create or replace function "better_supabase"."link_header_tenant"(doc_type text, doc_id text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin

  return null;
end;
$$;
revoke execute on function "better_supabase"."link_header_tenant"(text, text) from public, anon, authenticated;

-- A source line's quantity, locked for update so two copies of one line queue.
create or replace function "better_supabase"."link_line_quantity"(doc_type text, doc_id text, line_id text)
returns numeric
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
begin

  raise exception 'this document type has no lines in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_LINES_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."link_line_quantity"(text, text, text) from public, anon, authenticated;

create or replace function "better_supabase"."link_tolerance"(doc_type text)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
begin

  return 0;
end;
$$;
revoke execute on function "better_supabase"."link_tolerance"(text) from public, anon, authenticated;

-- Calls the app's function that creates a draft of the target type, as the
-- caller: the app's own checks and row level security decide what it may make.
-- copy_document is the way in, and it checks the link permission first.
create or replace function "better_supabase"."build_target"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb, params jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin

  raise exception 'this document type has no build function in blocks.document-links.on: create the draft yourself and call link_documents' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_MISSING';
end;
$$;
revoke execute on function "better_supabase"."build_target"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."build_target"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Raises while an approval request for the document is pending.
create or replace function "better_supabase"."assert_document_not_pending"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  null;
end;
$$;
revoke execute on function "better_supabase"."assert_document_not_pending"(uuid, text, text) from public, anon, authenticated;

-- Raises unless the document may be copied from or closed: it is not closed,
-- and no approval request for it is pending.
create or replace function "better_supabase"."assert_document_openable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."document_closures" x
    where x."document_type" = assert_document_openable.doc_type and x."document_id" = assert_document_openable.doc_id and x."reopened_at" is null
  ) then
    raise exception 'this document is closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_CLOSED';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_openable.tenant, assert_document_openable.doc_type, assert_document_openable.doc_id);
end;
$$;
revoke execute on function "better_supabase"."assert_document_openable"(uuid, text, text) from public, anon, authenticated;

-- Cancel is refused while a live copy of this document exists. A lineage link
-- (a payment of an order, a task from a case) takes nothing from it and does
-- not hold it. A document pending approval can't be cancelled either.
create or replace function "better_supabase"."assert_document_cancellable"(tenant uuid, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from "better_supabase"."document_links" x
    where x."org_id" = assert_document_cancellable.tenant and x."source_type" = assert_document_cancellable.doc_type
      and x."source_id" = assert_document_cancellable.doc_id and x."kind" = 'copy' and x."released_at" is null
  ) then
    raise exception 'a live document was copied from this one: cancel that first, or close this document' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_LIVE';
  end if;
  perform "better_supabase"."assert_document_not_pending"(assert_document_cancellable.tenant, assert_document_cancellable.doc_type, assert_document_cancellable.doc_id);
end;
$$;
revoke execute on function "better_supabase"."assert_document_cancellable"(uuid, text, text) from public, anon, authenticated;

-- Returns the quantities a cancelled document had taken from its sources.
create or replace function "better_supabase"."release_links_for"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_count integer := 0;
begin
  for v_link in
    update "better_supabase"."document_links" x set "released_at" = now(), "released_by" = auth.uid(), "release_reason" = nullif(trim(release_links_for.reason), '')
      where x."org_id" = release_links_for.tenant and x."target_type" = release_links_for.doc_type
        and x."target_id" = release_links_for.doc_id and x."released_at" is null
      returning x.*
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."release_links_for"(uuid, text, text, text) from public, anon, authenticated;

-- Links are append-only: only a live link's release columns change, once.
create or replace function "better_supabase"."document_links_guard"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'document links are append-only: release one instead of deleting it' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  if old."released_at" is not null
    or (to_jsonb(new) - 'released_at' - 'released_by' - 'release_reason')
      is distinct from (to_jsonb(old) - 'released_at' - 'released_by' - 'release_reason') then
    raise exception 'document links are append-only: only a live link can be released, once' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_guard"() from public, anon, authenticated;

-- A link to a source line can't take more than the line's quantity, with the
-- type's tolerance, over its live links to documents of the same type: an
-- order line is delivered in full and invoiced in full, and neither takes from
-- the other. The line is locked first, so two copies made at once queue
-- instead of both passing.
create or replace function "better_supabase"."document_links_check"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
  v_header uuid;
  v_used numeric;
begin
  v_header := "better_supabase"."link_header_tenant"(new."source_type", new."source_id");
  if v_header is not null and v_header is distinct from new."org_id" then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  if new."source_line_id" is not null and new."released_at" is null then
    v_quantity := "better_supabase"."link_line_quantity"(new."source_type", new."source_id", new."source_line_id");
    if v_quantity is null then
      raise exception 'the source line is not a line of the source document' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_LINE_NOT_FOUND';
    end if;
    select coalesce(sum(x."quantity"), 0) into v_used from "better_supabase"."document_links" x
      where x."source_type" = new."source_type" and x."source_line_id" = new."source_line_id" and x."target_type" = new."target_type" and x."released_at" is null;
    if v_used + new."quantity" > v_quantity * (1 + "better_supabase"."link_tolerance"(new."source_type")) then
      raise exception 'the line has less left than this link takes: copy no more than its open quantity' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_OVER_QUANTITY';
    end if;
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_check"() from public, anon, authenticated;

-- Row trigger on a header table: a status change to cancelled fails while a
-- live document was copied from it, and otherwise hands the quantities it
-- had taken back to its sources. Arguments: type, id, tenant and status
-- columns, a json list of cancelled statuses.
create or replace function "better_supabase"."document_links_cancel_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb := to_jsonb(old);
  v_new jsonb := to_jsonb(new);
  v_values jsonb := tg_argv[4]::jsonb;
  v_id text := v_new ->> tg_argv[1];
  v_tenant uuid := (v_new ->> tg_argv[2])::uuid;
begin
  if v_values ? (v_new ->> tg_argv[3]) and not (v_values ? (v_old ->> tg_argv[3])) then
    perform "better_supabase"."assert_document_cancellable"(v_tenant, tg_argv[0], v_id);
    perform "better_supabase"."release_links_for"(v_tenant, tg_argv[0], v_id, 'document cancelled');
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."document_links_cancel_guard"() from public, anon, authenticated;
create trigger "bsb_document_links_guard" before update or delete on "better_supabase"."document_links"
  for each row execute function "better_supabase"."document_links_guard"();
create trigger "bsb_document_links_check" before insert on "better_supabase"."document_links"
  for each row execute function "better_supabase"."document_links_check"();


-- The lines of a document with what was copied and what is open for copies to
-- target_type. Without one, what the type that took the most has taken.

create or replace function "better_supabase"."get_document_lines"(tenant uuid, doc_type text, doc_id text, target_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_header uuid;
begin
  if not false then
    raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(get_document_lines.doc_type, get_document_lines.doc_id);
  if v_header is distinct from get_document_lines.tenant or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_lines.tenant, 'document_links.read'), false))
    or get_document_lines.doc_type = any ("better_supabase"."hidden_document_types"(get_document_lines.tenant)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;

  raise exception 'this document type has no settings in blocks.document-links.on' using errcode = '22023', hint = 'DOCUMENT_LINKS_TYPE_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."get_document_lines"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."get_document_lines"(uuid, text, text, text) to authenticated, service_role;

-- Records that a document was made from another: the lines it took with their
-- quantities, or the two headers. Every conversion of the installed blocks
-- calls it in its own transaction, after its own permission check, and so does
-- link_documents. kind copy holds the source: it must be open, and it can't be
-- cancelled while the copy is live. kind lineage only remembers where the
-- document came from, and adds nothing to a pair that is linked already. A pair
-- of headers is linked once.
create or replace function "better_supabase"."record_document_flow"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy', amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_link "better_supabase"."document_links"%rowtype;
  v_line jsonb;
  v_made jsonb := '[]'::jsonb;
begin
  if record_document_flow.kind = 'copy' then
    perform "better_supabase"."assert_document_openable"(record_document_flow.tenant, record_document_flow.source_type, record_document_flow.source_id);
  end if;
  if record_document_flow.lines is null or jsonb_array_length(record_document_flow.lines) = 0 then
    select * into v_link from "better_supabase"."document_links" x
    where x."org_id" = record_document_flow.tenant and x."source_type" = record_document_flow.source_type and x."source_id" = record_document_flow.source_id
      and x."target_type" = record_document_flow.target_type and x."target_id" = record_document_flow.target_id
      and x."released_at" is null
      and (record_document_flow.kind = 'lineage' or (x."source_line_id" is null and x."kind" = 'copy'))
    limit 1;
    if found then
      return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."org_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
    end if;
    insert into "better_supabase"."document_links" ("org_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, null, record_document_flow.target_type, record_document_flow.target_id, null, null, record_document_flow.amount, record_document_flow.kind)
      returning * into v_link;
    null;
    return jsonb_build_array(jsonb_build_object('id', v_link."id", 'organizationId', v_link."org_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason"));
  end if;
  for v_line in select e from jsonb_array_elements(record_document_flow.lines) e loop
    insert into "better_supabase"."document_links" ("org_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "amount", "kind")
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, nullif(v_line ->> 'sourceLineId', ''), record_document_flow.target_type, record_document_flow.target_id, nullif(v_line ->> 'targetLineId', ''),
        nullif(v_line ->> 'quantity', '')::numeric, nullif(v_line ->> 'amount', '')::bigint, record_document_flow.kind)
      returning * into v_link;
    null;
    v_made := v_made || jsonb_build_object('id', v_link."id", 'organizationId', v_link."org_id", 'sourceType', v_link."source_type", 'sourceId', v_link."source_id",
      'sourceLineId', v_link."source_line_id", 'targetType', v_link."target_type", 'targetId', v_link."target_id", 'targetLineId', v_link."target_line_id",
      'quantity', v_link."quantity"::text, 'amount', v_link."amount"::text, 'kind', v_link."kind", 'createdBy', v_link."created_by", 'createdAt', v_link."created_at",
      'releasedAt', v_link."released_at", 'releasedBy', v_link."released_by", 'releaseReason', v_link."release_reason");
  end loop;
  return v_made;
end;
$$;
revoke execute on function "better_supabase"."record_document_flow"(uuid, text, text, text, text, jsonb, text, bigint) from public, anon, authenticated;

-- Links existing documents: header to header, or line to line with the
-- quantity each line takes. Each line is { sourceLineId, targetLineId?,
-- quantity, amount? }; without lines the link is between the headers. kind
-- lineage only records where the target came from and takes no lines.

create or replace function "better_supabase"."link_documents"(tenant uuid, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_header uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', link_documents.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to link documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if link_documents.lines is not null and jsonb_typeof(link_documents.lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if coalesce(link_documents.kind, '') not in ('copy', 'lineage') or (link_documents.kind = 'lineage' and link_documents.lines is not null) then
    raise exception 'kind is copy or lineage, and lineage takes no lines' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_header := "better_supabase"."link_header_tenant"(link_documents.source_type, link_documents.source_id);
  if v_header is not null and v_header <> link_documents.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  return "better_supabase"."record_document_flow"(link_documents.tenant, link_documents.source_type, link_documents.source_id, link_documents.target_type, link_documents.target_id, link_documents.lines, link_documents.kind);
end;
$$;
revoke execute on function "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."link_documents"(uuid, text, text, text, text, jsonb, text) to authenticated, service_role;

-- Copy to: makes a draft of the target type with the chosen quantities, by
-- the build function of blocks.document-links.on, and writes the links in the
-- same transaction. Without lines it copies every line's open quantity. It
-- runs as the caller, so the build function creates the draft under the
-- caller's own row level security; the links go through link_documents.
create or replace function "better_supabase"."copy_document"(tenant uuid, source_type text, source_id text, target_type text, lines jsonb default null, params jsonb default '{}')
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_lines jsonb;
  v_result jsonb;
  v_target text;
  v_links jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', copy_document.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to copy documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_lines := copy_document.lines;
  if v_lines is null then
    select coalesce(jsonb_agg(jsonb_build_object('sourceLineId', e ->> 'sourceLineId', 'quantity', e ->> 'open')), '[]'::jsonb) into v_lines
      from jsonb_array_elements("better_supabase"."get_document_lines"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type)) e
      where (e ->> 'open')::numeric > 0;
  elsif jsonb_typeof(v_lines) <> 'array' then
    raise exception 'lines is a list of { sourceLineId, quantity }' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  v_result := "better_supabase"."build_target"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_lines, coalesce(copy_document.params, '{}'::jsonb));
  v_target := v_result ->> 'id';
  if v_target is null then
    raise exception 'the build function returns { id, lines: [{ sourceLineId, targetLineId }] }' using errcode = '22023', hint = 'DOCUMENT_LINKS_BUILDER_INVALID';
  end if;
  v_links := "better_supabase"."link_documents"(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_target,
    (select jsonb_agg(l || jsonb_build_object('targetLineId', (
        select m ->> 'targetLineId' from jsonb_array_elements(coalesce(v_result -> 'lines', '[]'::jsonb)) m where m ->> 'sourceLineId' = l ->> 'sourceLineId' limit 1)))
      from jsonb_array_elements(v_lines) l));
  return jsonb_build_object('targetType', copy_document.target_type, 'targetId', v_target, 'links', v_links);
end;
$$;
revoke execute on function "better_supabase"."copy_document"(uuid, text, text, text, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."copy_document"(uuid, text, text, text, jsonb, jsonb) to authenticated, service_role;

-- Hands the quantities a target document took back to its sources, as when
-- the target is cancelled outside a status the module watches.
create or replace function "better_supabase"."release_document_links"(tenant uuid, target_type text, target_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', release_document_links.tenant, 'document_links.link'), false)) then
    raise exception 'not allowed to release document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  return "better_supabase"."release_links_for"(release_document_links.tenant, release_document_links.target_type, release_document_links.target_id, release_document_links.reason);
end;
$$;
revoke execute on function "better_supabase"."release_document_links"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."release_document_links"(uuid, text, text, text) to authenticated, service_role;

-- Closes a document: no more copies, no ledger or stock effect, the copies
-- already made stay as they are. A closed document can be reopened.
create or replace function "better_supabase"."close_document"(tenant uuid, doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
  v_header uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', close_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to close documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_header := "better_supabase"."link_header_tenant"(close_document.doc_type, close_document.doc_id);
  if v_header is not null and v_header <> close_document.tenant then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  perform "better_supabase"."assert_document_openable"(close_document.tenant, close_document.doc_type, close_document.doc_id);
  insert into "better_supabase"."document_closures" ("org_id", "document_type", "document_id", "close_reason", "closed_by")
    values (tenant, close_document.doc_type, close_document.doc_id, nullif(trim(close_document.reason), ''), auth.uid())
    on conflict ("document_type", "document_id") do update
      set "closed_at" = now(), "closed_by" = auth.uid(), "close_reason" = excluded."close_reason",
        "reopened_at" = null, "reopened_by" = null
    returning * into v_closure;
  null;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."org_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."close_document"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."close_document"(uuid, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."reopen_document"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', reopen_document.tenant, 'document_links.close'), false)) then
    raise exception 'not allowed to reopen documents' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  update "better_supabase"."document_closures" x set "reopened_at" = now(), "reopened_by" = auth.uid()
    where x."org_id" = reopen_document.tenant and x."document_type" = reopen_document.doc_type
      and x."document_id" = reopen_document.doc_id and x."reopened_at" is null
    returning * into v_closure;
  if not found then
    raise exception 'this document is not closed' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_NOT_CLOSED';
  end if;
  null;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."org_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."reopen_document"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."reopen_document"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."get_document_closure"(tenant uuid, doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure "better_supabase"."document_closures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_document_closure.tenant, 'document_links.read'), false)) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  select * into v_closure from "better_supabase"."document_closures" x
    where x."org_id" = get_document_closure.tenant and x."document_type" = get_document_closure.doc_type and x."document_id" = get_document_closure.doc_id;
  if not found then
    return jsonb_build_object('id', null, 'organizationId', get_document_closure.tenant, 'documentType', get_document_closure.doc_type,
      'documentId', get_document_closure.doc_id, 'closed', false, 'closedAt', null, 'closedBy', null, 'closeReason', null,
      'reopenedAt', null, 'reopenedBy', null);
  end if;
  return jsonb_build_object('id', v_closure."id", 'organizationId', v_closure."org_id", 'documentType', v_closure."document_type", 'documentId', v_closure."document_id",
      'closed', v_closure."reopened_at" is null, 'closedAt', v_closure."closed_at", 'closedBy', v_closure."closed_by", 'closeReason', v_closure."close_reason",
      'reopenedAt', v_closure."reopened_at", 'reopenedBy', v_closure."reopened_by");
end;
$$;
revoke execute on function "better_supabase"."get_document_closure"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."get_document_closure"(uuid, text, text) to authenticated, service_role;

-- The document types of which the caller may read none in this organization.
create or replace function "better_supabase"."hidden_document_types"(tenant uuid)
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[] := '{}';
begin
  return v_hidden;
end;
$$;
revoke execute on function "better_supabase"."hidden_document_types"(uuid) from public, anon, authenticated;

-- Whether the caller can read this document of the organization. It runs as
-- the caller, so the document's own row level security answers. A type no
-- block owns and config.recordTypes does not name is never readable here, and
-- neither is a table the caller has no select on.
create or replace function "better_supabase"."document_readable"(tenant uuid, doc_type text, doc_id text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin

  return false;
exception when insufficient_privilege then
  return false;
end;
$$;
revoke execute on function "better_supabase"."document_readable"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."document_readable"(uuid, text, text) to authenticated, service_role;

-- The documents one step from a document: what it was made from (sources) or
-- what was made from it (targets). A pair with several links is one entry,
-- released once all of them are.
create or replace function "better_supabase"."document_neighbors"(tenant uuid, doc_type text, doc_id text, direction text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[];
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', document_neighbors.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  v_hidden := "better_supabase"."hidden_document_types"(document_neighbors.tenant);
  return coalesce((
    select jsonb_agg(jsonb_build_object('type', n.other_type, 'id', n.other_id, 'kind', n.link_kind, 'releasedAt', n.released) order by n.first_at, n.other_type, n.other_id)
    from (
      select case when document_neighbors.direction = 'sources' then x."source_type" else x."target_type" end as other_type,
        case when document_neighbors.direction = 'sources' then x."source_id" else x."target_id" end as other_id,
        min(x."kind") as link_kind, min(x."created_at") as first_at,
        case when bool_or(x."released_at" is null) then null else max(x."released_at") end as released
      from "better_supabase"."document_links" x
      where x."org_id" = document_neighbors.tenant
        and ((document_neighbors.direction = 'sources' and x."target_type" = document_neighbors.doc_type and x."target_id" = document_neighbors.doc_id)
          or (document_neighbors.direction = 'targets' and x."source_type" = document_neighbors.doc_type and x."source_id" = document_neighbors.doc_id))
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
      group by 1, 2
    ) n
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."document_neighbors"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."document_neighbors"(uuid, text, text, text) to authenticated, service_role;

-- The chain a document belongs to, nearest first: direction is sources (what
-- it was made from), targets (what was made from it) or both. Every document
-- in it is one the caller can read. The walk stops at a document they can't,
-- and says nothing about it or about what lies behind it. truncated says that
-- the caller can read more than the trace returned.
create or replace function "better_supabase"."trace_document"(tenant uuid, doc_type text, doc_id text, direction text default 'sources', max_depth integer default 20)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_documents jsonb := '[]'::jsonb;
  v_seen text[] := array[trace_document.doc_type || ':' || trace_document.doc_id];
  v_depth integer := least(greatest(coalesce(trace_document.max_depth, 20), 1), 50);
  v_ways text[];
  v_way text;
  v_frontier jsonb;
  v_next jsonb;
  v_from jsonb;
  v_edge jsonb;
  v_truncated boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', trace_document.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if coalesce(trace_document.direction, '') not in ('sources', 'targets', 'both') then
    raise exception 'direction is sources, targets or both' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if not coalesce("better_supabase"."document_readable"(trace_document.tenant, trace_document.doc_type, trace_document.doc_id), false) then
    raise exception 'no such document you can read' using errcode = 'P0002', hint = 'DOCUMENT_LINKS_NOT_FOUND';
  end if;
  v_ways := case when trace_document.direction = 'both' then array['sources', 'targets'] else array[trace_document.direction] end;
  foreach v_way in array v_ways loop
    v_frontier := jsonb_build_array(jsonb_build_object('type', trace_document.doc_type, 'id', trace_document.doc_id));
    -- The step past the last one only asks whether there is more to read.
    for v_step in 1..v_depth + 1 loop
      v_next := '[]'::jsonb;
      for v_from in select e from jsonb_array_elements(v_frontier) e loop
        for v_edge in select e from jsonb_array_elements("better_supabase"."document_neighbors"(trace_document.tenant, v_from ->> 'type', v_from ->> 'id', v_way)) e loop
          continue when ((v_edge ->> 'type') || ':' || (v_edge ->> 'id')) = any (v_seen);
          v_seen := v_seen || ((v_edge ->> 'type') || ':' || (v_edge ->> 'id'));
          continue when not coalesce("better_supabase"."document_readable"(trace_document.tenant, v_edge ->> 'type', v_edge ->> 'id'), false);
          if v_step > v_depth then
            v_truncated := true;
            continue;
          end if;
          if jsonb_array_length(v_documents) >= 500 then
            return jsonb_build_object('documents', v_documents, 'truncated', true);
          end if;
          v_documents := v_documents || jsonb_build_array(v_edge || jsonb_build_object('depth', v_step,
            'direction', v_way, 'via', jsonb_build_object('type', v_from ->> 'type', 'id', v_from ->> 'id')));
          v_next := v_next || jsonb_build_array(v_edge);
        end loop;
      end loop;
      exit when jsonb_array_length(v_next) = 0;
      v_frontier := v_next;
    end loop;
  end loop;
  return jsonb_build_object('documents', v_documents, 'truncated', v_truncated);
end;
$$;
revoke execute on function "better_supabase"."trace_document"(uuid, text, text, text, integer) from public, anon;
grant execute on function "better_supabase"."trace_document"(uuid, text, text, text, integer) to authenticated, service_role;

-- Links, latest first, without those that name a kind of document the caller
-- may not read. filters is { sourceType, sourceId, targetType, targetId, kind
-- (each a value or a list), live, search, sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_document_links"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_document_links.filters, '{}'::jsonb);
  v_hidden text[] := "better_supabase"."hidden_document_types"(list_document_links.tenant);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_document_links.tenant, 'document_links.read'), false)) then
    raise exception 'not allowed to read document links' using errcode = '42501', hint = 'DOCUMENT_LINKS_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('sourceType', 'targetType') then
      raise exception 'facet is one of sourceType, targetType' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
    end if;
    with s as (
      select (case v_facet when 'sourceType' then (x."source_type")::text when 'targetType' then (x."target_type")::text end) as v
      from "better_supabase"."document_links" x
      where x."org_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "better_supabase"."document_links" x
      where x."org_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."org_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."org_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."org_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DOCUMENT_LINKS_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'sourceType', x."source_type", 'sourceId', x."source_id",
      'sourceLineId', x."source_line_id", 'targetType', x."target_type", 'targetId', x."target_id", 'targetLineId', x."target_line_id",
      'quantity', x."quantity"::text, 'amount', x."amount"::text, 'kind', x."kind", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'releasedAt', x."released_at", 'releasedBy', x."released_by", 'releaseReason', x."release_reason") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."document_links" x
      where x."org_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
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
      select 1 from "better_supabase"."document_links" x
      where x."org_id" = list_document_links.tenant
        and (
      not (
        v_filters -> 'sourceType' is not null
        and jsonb_typeof(v_filters -> 'sourceType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceType') = 'array'
          and jsonb_array_length(v_filters -> 'sourceType') = 0
        )
      )
      or (x."source_type")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceType'))
        else array[v_filters ->> 'sourceType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetType' is not null
        and jsonb_typeof(v_filters -> 'targetType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetType') = 'array'
          and jsonb_array_length(v_filters -> 'targetType') = 0
        )
      )
      or (x."target_type")::text = any((case
        when jsonb_typeof(v_filters -> 'targetType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetType'))
        else array[v_filters ->> 'targetType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'targetId' is not null
        and jsonb_typeof(v_filters -> 'targetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'targetId') = 'array'
          and jsonb_array_length(v_filters -> 'targetId') = 0
        )
      )
      or (x."target_id")::text = any((case
        when jsonb_typeof(v_filters -> 'targetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'targetId'))
        else array[v_filters ->> 'targetId']
      end)::text[])
    )
        and x."source_type" <> all (v_hidden) and x."target_type" <> all (v_hidden)
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x."released_at" is null)))
        and (v_search is null or x."source_id" ilike v_search or x."target_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_document_links"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_document_links"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."document_links" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."document_links" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."document_links" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."document_links" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."document_closures" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('document_links.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."document_closures" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."document_closures" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."document_closures" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_194_document_links.sql
-- better-supabase module: document-links
-- @bsb-block-data document-links
-- @bsb-hash sha256:7c0ad9b4a64ab4639344e4c196aa32d0e33d054b1ce690da7d8b24845ee5e762
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('document-links', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
