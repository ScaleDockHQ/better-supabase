import type { BlockSqlContext } from "../context.ts";
import type { LinkType } from "./document-links-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import {
  SERVICE_CALLER,
  conflict,
  fail,
  triggerGrant,
  userGrant,
} from "../shared.ts";
import { idMatches, traceFunctions } from "./document-links-trace.ts";
import { purgeBypass } from "./ledger.ts";
import { moduleOperations } from "./permissions-model.ts";

const typeBranches = (
  types: readonly LinkType[],
  pick: (type: LinkType) => string | undefined,
  param: string,
): string =>
  types
    .map((type) => {
      const body = pick(type);

      return body === undefined
        ? ""
        : `  if ${param} = ${sqlString(type.type)} then
${body}
  end if;`;
    })
    .filter((text) => text !== "")
    .join("\n");

/** The document-links module's functions. */
export function linkFunctions(
  ctx: BlockSqlContext,
  types: readonly LinkType[],
): string {
  const links = ctx.table("links");
  const closures = ctx.table("closures");
  const l = (column: string): string => ctx.col("links", column);
  const c = (column: string): string => ctx.col("closures", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const ops = moduleOperations("document-links");
  const read = ctx.permission("read", ops.read);
  const link = ctx.permission("link", ops.link);
  const close = ctx.permission("close", ops.close);

  const approvals = ctx.installed("approvals")
    ? ctx.of("approvals")
    : undefined;

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("DOCUMENT_LINKS_FORBIDDEN", message);

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const notFound = fail(
    "DOCUMENT_LINKS_NOT_FOUND",
    "no such document you can read",
    "P0002",
  );

  // A type outside blocks.document-links.on is a caller error, checked
  // before the document lookup so it never reads as a missing document.
  const knownType = (param: string): string =>
    types.length === 0
      ? "false"
      : `(${param} in (${types.map((type) => sqlString(type.type)).join(", ")}))`;

  const typeError = invalid(
    "DOCUMENT_LINKS_TYPE_UNKNOWN",
    "this document type has no settings in blocks.document-links.on",
  );

  const linkJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${l("id")}, 'organizationId', ${row}.${l("tenant")}, 'sourceType', ${row}.${l("sourceType")}, 'sourceId', ${row}.${l("sourceId")},
      'sourceLineId', ${row}.${l("sourceLine")}, 'targetType', ${row}.${l("targetType")}, 'targetId', ${row}.${l("targetId")}, 'targetLineId', ${row}.${l("targetLine")},
      'quantity', ${row}.${l("quantity")}::text, 'amount', ${row}.${l("amount")}::text, 'kind', ${row}.${l("kind")}, 'createdBy', ${row}.${l("createdBy")}, 'createdAt', ${row}.${l("createdAt")},
      'releasedAt', ${row}.${l("releasedAt")}, 'releasedBy', ${row}.${l("releasedBy")}, 'releaseReason', ${row}.${l("releaseReason")})`;

  const closureJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'documentType', ${row}.${c("documentType")}, 'documentId', ${row}.${c("documentId")},
      'closed', ${row}.${c("reopenedAt")} is null, 'closedAt', ${row}.${c("closedAt")}, 'closedBy', ${row}.${c("closedBy")}, 'closeReason', ${row}.${c("closeReason")},
      'reopenedAt', ${row}.${c("reopenedAt")}, 'reopenedBy', ${row}.${c("reopenedBy")})`;

  const recordLink = (type: "created" | "released", summary: string): string =>
    ctx.record({
      type: `document_link.${type}`,
      payload: `jsonb_build_object('organizationId', v_link.${l("tenant")}, 'id', v_link.${l("id")}, 'sourceType', v_link.${l("sourceType")}, 'sourceId', v_link.${l("sourceId")}, 'sourceLineId', v_link.${l("sourceLine")}, 'targetType', v_link.${l("targetType")}, 'targetId', v_link.${l("targetId")}, 'targetLineId', v_link.${l("targetLine")}, 'quantity', v_link.${l("quantity")}::text, 'amount', v_link.${l("amount")}::text, 'kind', v_link.${l("kind")})`,
      subject: `'document-links/' || v_link.${l("id")}::text`,
      tenant: `v_link.${l("tenant")}`,
      audit: {
        category: "data",
        targetType: "document_link",
        recordId: `v_link.${l("id")}::text`,
        targetLabel: `v_link.${l("sourceType")} || ' to ' || v_link.${l("targetType")}`,
        summary: `'${summary} a link from ' || v_link.${l("sourceType")} || ' to ' || v_link.${l("targetType")}`,
      },
    });

  const recordClosure = (
    type: "closed" | "reopened",
    summary: string,
  ): string =>
    ctx.record({
      type: `document_closure.${type}`,
      payload: `jsonb_build_object('organizationId', v_closure.${c("tenant")}, 'id', v_closure.${c("id")}, 'documentType', v_closure.${c("documentType")}, 'documentId', v_closure.${c("documentId")}, 'reason', v_closure.${c("closeReason")})`,
      subject: `'document-closures/' || v_closure.${c("id")}::text`,
      tenant: `v_closure.${c("tenant")}`,
      audit: {
        category: "data",
        targetType: "document_closure",
        recordId: `v_closure.${c("id")}::text`,
        targetLabel: `v_closure.${c("documentType")}`,
        summary: `'${summary} ' || v_closure.${c("documentType")}`,
      },
    });

  const headerTenant = typeBranches(
    types,
    (type) =>
      type.table === undefined
        ? undefined
        : `    select x.${sqlIdent(type.tenant)} into v_tenant from ${type.table} x where ${idMatches(type, "link_header_tenant.doc_id")};
    return v_tenant;`,
    "link_header_tenant.doc_type",
  );

  const lineQuantity = typeBranches(
    types,
    (type) =>
      type.lines === undefined
        ? undefined
        : `    select x.${sqlIdent(type.lines.quantity)}::numeric into v_quantity from ${type.lines.table} x
      where x.${sqlIdent(type.lines.id)} = better_supabase.try_column_type(link_line_quantity.line_id, (null::${type.lines.table}).${sqlIdent(type.lines.id)}) and x.${sqlIdent(type.lines.parent)}::text = link_line_quantity.doc_id
      for update;
    return v_quantity;`,
    "link_line_quantity.doc_type",
  );

  const tolerance = typeBranches(
    types,
    (type) =>
      type.tolerance === 0
        ? undefined
        : `    return ${String(type.tolerance)}::numeric;`,
    "link_tolerance.doc_type",
  );

  const lineList = typeBranches(
    types,
    (type) =>
      type.lines === undefined
        ? "    return '[]'::jsonb;"
        : `    return coalesce((
      select jsonb_agg(jsonb_build_object(
          'sourceLineId', x.${sqlIdent(type.lines.id)}::text,
          'quantity', x.${sqlIdent(type.lines.quantity)}::text,
          'linked', coalesce(k.linked, 0)::text,
          'open', greatest(x.${sqlIdent(type.lines.quantity)}::numeric - coalesce(k.linked, 0), 0)::text,
          'status', case when coalesce(k.linked, 0) = 0 then 'open'
            when coalesce(k.linked, 0) >= x.${sqlIdent(type.lines.quantity)}::numeric then 'done' else 'partly' end)
        order by x.${sqlIdent(type.lines.id)})
      from ${type.lines.table} x
      left join lateral (
        select max(t.taken) as linked from (
          select sum(y.${l("quantity")}) as taken from ${links} y
          where y.${l("tenant")} = get_document_lines.tenant and y.${l("sourceType")} = get_document_lines.doc_type
            and y.${l("sourceLine")} = x.${sqlIdent(type.lines.id)}::text and y.${l("releasedAt")} is null
            and (get_document_lines.target_type is null or y.${l("targetType")} = get_document_lines.target_type)
          group by y.${l("targetType")}
        ) t
      ) k on true
      where x.${sqlIdent(type.lines.parent)} = better_supabase.try_column_type(get_document_lines.doc_id, (null::${type.lines.table}).${sqlIdent(type.lines.parent)})
    ), '[]'::jsonb);`,
    "get_document_lines.doc_type",
  );

  const builders = typeBranches(
    types,
    (type) =>
      type.build === undefined
        ? undefined
        : `    return ${type.build}(build_target.tenant, build_target.source_type, build_target.source_id, build_target.lines, build_target.params);`,
    "build_target.target_type",
  );

  const pending =
    approvals === undefined
      ? ""
      : `
  if exists (
    select 1 from ${approvals.table("requests")} r
    where r.${approvals.col("requests", "tenant")} = assert_document_not_pending.tenant
      and r.${approvals.col("requests", "subjectType")} = assert_document_not_pending.doc_type
      and r.${approvals.col("requests", "subjectId")} = assert_document_not_pending.doc_id
      and r.${approvals.col("requests", "status")} = 'pending'
  ) then
    ${conflict("DOCUMENT_LINKS_APPROVAL_PENDING", "a document pending approval can't be copied, closed or cancelled")}
  end if;`;

  const cancelTriggers = types
    .filter((type) => type.cancel !== undefined && type.table !== undefined)
    .map((type) => {
      const name = sqlIdent(
        `bsb_document_links_${type.type.replaceAll("-", "_")}`,
      );

      const cancel = type.cancel!;

      return `drop trigger if exists ${name} on ${type.table};
create trigger ${name} before update of ${sqlIdent(cancel.column)} on ${type.table}
  for each row execute function ${fn("document_links_cancel_guard")}(${sqlString(type.type)}, ${sqlString(type.id)}, ${sqlString(type.tenant)}, ${sqlString(cancel.column)}, ${sqlString(JSON.stringify(cancel.values))});`;
    })
    .join("\n");

  const lineSpec = {
    name: "list_document_links",
    from: links,
    alias: "x",
    where: [
      `x.${l("tenant")} = list_document_links.tenant`,
      filterAny("sourceType", `x.${l("sourceType")}`),
      filterAny("sourceId", `x.${l("sourceId")}`),
      filterAny("targetType", `x.${l("targetType")}`),
      filterAny("targetId", `x.${l("targetId")}`),
      `x.${l("sourceType")} <> all (v_hidden) and x.${l("targetType")} <> all (v_hidden)`,
      filterAny("kind", `x.${l("kind")}`),
      `(not (v_filters ? 'live') or ((v_filters ->> 'live')::boolean = (x.${l("releasedAt")} is null)))`,
      `(v_search is null or x.${l("sourceId")} ilike v_search or x.${l("targetId")} ilike v_search)`,
    ],
    keys: [
      { expr: `x.${l("createdAt")}`, dir: "desc", type: "timestamptz" },
      { expr: `x.${l("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      createdAt: [
        { expr: `x.${l("createdAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${l("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: {
      sourceType: `x.${l("sourceType")}`,
      targetType: `x.${l("targetType")}`,
    },
    rowJson: linkJson("x"),
    defaultLimit: 100,
    maxLimit: 1000,
    invalid: (message: string) =>
      fail("DOCUMENT_LINKS_INVALID", message, "22023"),
  } as const;

  const linkColumns = `${l("tenant")}, ${l("sourceType")}, ${l("sourceId")}, ${l("sourceLine")}, ${l("targetType")}, ${l("targetId")}, ${l("targetLine")}, ${l("quantity")}, ${l("amount")}, ${l("kind")}`;

  return `
-- The tenant of a document type's header row, when blocks.document-links.on
-- names its table. A row that isn't there reads as null.
create or replace function ${fn("link_header_tenant")}(doc_type text, doc_id text)
returns ${idType}
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant ${idType};
begin
${headerTenant}
  return null;
end;
$$;
revoke execute on function ${fn("link_header_tenant")}(text, text) from public, anon, authenticated;

-- A source line's quantity, locked for update so two copies of one line queue.
create or replace function ${fn("link_line_quantity")}(doc_type text, doc_id text, line_id text)
returns numeric
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
begin
${lineQuantity}
  ${invalid("DOCUMENT_LINKS_LINES_UNKNOWN", "this document type has no lines in blocks.document-links.on")}
end;
$$;
revoke execute on function ${fn("link_line_quantity")}(text, text, text) from public, anon, authenticated;

create or replace function ${fn("link_tolerance")}(doc_type text)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
begin
${tolerance}
  return 0;
end;
$$;
revoke execute on function ${fn("link_tolerance")}(text) from public, anon, authenticated;

-- Calls the app's function that creates a draft of the target type, as the
-- caller: the app's own checks and row level security decide what it may make.
-- copy_document is the way in, and it checks the link permission first.
create or replace function ${fn("build_target")}(tenant ${idType}, source_type text, source_id text, target_type text, lines jsonb, params jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
${builders}
  ${invalid("DOCUMENT_LINKS_BUILDER_MISSING", "this document type has no build function in blocks.document-links.on: create the draft yourself and call link_documents")}
end;
$$;
${userGrant(`${fn("build_target")}(${idType}, text, text, text, jsonb, jsonb)`)}

-- Raises while an approval request for the document is pending.
create or replace function ${fn("assert_document_not_pending")}(tenant ${idType}, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin${pending}
  null;
end;
$$;
revoke execute on function ${fn("assert_document_not_pending")}(${idType}, text, text) from public, anon, authenticated;

-- Raises unless the document may be copied from or closed: it is not closed,
-- and no approval request for it is pending.
create or replace function ${fn("assert_document_openable")}(tenant ${idType}, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from ${closures} x
    where x.${c("documentType")} = assert_document_openable.doc_type and x.${c("documentId")} = assert_document_openable.doc_id and x.${c("reopenedAt")} is null
  ) then
    ${conflict("DOCUMENT_LINKS_CLOSED", "this document is closed")}
  end if;
  perform ${fn("assert_document_not_pending")}(assert_document_openable.tenant, assert_document_openable.doc_type, assert_document_openable.doc_id);
end;
$$;
revoke execute on function ${fn("assert_document_openable")}(${idType}, text, text) from public, anon, authenticated;

-- Cancel is refused while a live copy of this document exists. A lineage link
-- (a payment of an order, a task from a case) takes nothing from it and does
-- not hold it. A document pending approval can't be cancelled either.
create or replace function ${fn("assert_document_cancellable")}(tenant ${idType}, doc_type text, doc_id text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from ${links} x
    where x.${l("tenant")} = assert_document_cancellable.tenant and x.${l("sourceType")} = assert_document_cancellable.doc_type
      and x.${l("sourceId")} = assert_document_cancellable.doc_id and x.${l("kind")} = 'copy' and x.${l("releasedAt")} is null
  ) then
    ${conflict("DOCUMENT_LINKS_LIVE", "a live document was copied from this one: cancel that first, or close this document")}
  end if;
  perform ${fn("assert_document_not_pending")}(assert_document_cancellable.tenant, assert_document_cancellable.doc_type, assert_document_cancellable.doc_id);
end;
$$;
revoke execute on function ${fn("assert_document_cancellable")}(${idType}, text, text) from public, anon, authenticated;

-- Returns the quantities a cancelled document had taken from its sources.
create or replace function ${fn("release_links_for")}(tenant ${idType}, doc_type text, doc_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link ${links}%rowtype;
  v_count integer := 0;
begin
  for v_link in
    update ${links} x set ${l("releasedAt")} = now(), ${l("releasedBy")} = auth.uid(), ${l("releaseReason")} = nullif(trim(release_links_for.reason), '')
      where x.${l("tenant")} = release_links_for.tenant and x.${l("targetType")} = release_links_for.doc_type
        and x.${l("targetId")} = release_links_for.doc_id and x.${l("releasedAt")} is null
      returning x.*
  loop
    v_count := v_count + 1;
    ${recordLink("released", "released")}
  end loop;
  return v_count;
end;
$$;
revoke execute on function ${fn("release_links_for")}(${idType}, text, text, text) from public, anon, authenticated;

-- Links are append-only: only a live link's release columns change, once.
create or replace function ${fn("document_links_guard")}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin${purgeBypass(ctx)}
  if tg_op = 'DELETE' then
    ${conflict("DOCUMENT_LINKS_APPEND_ONLY", "document links are append-only: release one instead of deleting it")}
  end if;
  if old.${l("releasedAt")} is not null
    or (to_jsonb(new) - '${ctx.colName("links", "releasedAt")}' - '${ctx.colName("links", "releasedBy")}' - '${ctx.colName("links", "releaseReason")}')
      is distinct from (to_jsonb(old) - '${ctx.colName("links", "releasedAt")}' - '${ctx.colName("links", "releasedBy")}' - '${ctx.colName("links", "releaseReason")}') then
    ${conflict("DOCUMENT_LINKS_APPEND_ONLY", "document links are append-only: only a live link can be released, once")}
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn("document_links_guard")}()`)}

-- A link to a source line can't take more than the line's quantity, with the
-- type's tolerance, over its live links to documents of the same type: an
-- order line is delivered in full and invoiced in full, and neither takes from
-- the other. The line is locked first, so two copies made at once queue
-- instead of both passing.
create or replace function ${fn("document_links_check")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_quantity numeric;
  v_header ${idType};
  v_used numeric;
begin
  v_header := ${fn("link_header_tenant")}(new.${l("sourceType")}, new.${l("sourceId")});
  if v_header is not null and v_header is distinct from new.${l("tenant")} then
    ${fail("DOCUMENT_LINKS_NOT_FOUND", "no such document you can read", "P0002")}
  end if;
  if new.${l("sourceLine")} is not null and new.${l("releasedAt")} is null then
    v_quantity := ${fn("link_line_quantity")}(new.${l("sourceType")}, new.${l("sourceId")}, new.${l("sourceLine")});
    if v_quantity is null then
      ${fail("DOCUMENT_LINKS_LINE_NOT_FOUND", "the source line is not a line of the source document", "P0002")}
    end if;
    select coalesce(sum(x.${l("quantity")}), 0) into v_used from ${links} x
      where x.${l("sourceType")} = new.${l("sourceType")} and x.${l("sourceLine")} = new.${l("sourceLine")} and x.${l("targetType")} = new.${l("targetType")} and x.${l("releasedAt")} is null;
    if v_used + new.${l("quantity")} > v_quantity * (1 + ${fn("link_tolerance")}(new.${l("sourceType")})) then
      ${conflict("DOCUMENT_LINKS_OVER_QUANTITY", "the line has less left than this link takes: copy no more than its open quantity")}
    end if;
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn("document_links_check")}()`)}

-- Row trigger on a header table: a status change to cancelled fails while a
-- live document was copied from it, and otherwise hands the quantities it
-- had taken back to its sources. Arguments: type, id, tenant and status
-- columns, a json list of cancelled statuses.
create or replace function ${fn("document_links_cancel_guard")}()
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
  v_tenant ${idType} := (v_new ->> tg_argv[2])::${idType};
begin
  if v_values ? (v_new ->> tg_argv[3]) and not (v_values ? (v_old ->> tg_argv[3])) then
    perform ${fn("assert_document_cancellable")}(v_tenant, tg_argv[0], v_id);
    perform ${fn("release_links_for")}(v_tenant, tg_argv[0], v_id, 'document cancelled');
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn("document_links_cancel_guard")}()`)}

drop trigger if exists ${ctx.trigger("document_links_guard")} on ${links};
create trigger ${ctx.trigger("document_links_guard")} before update or delete on ${links}
  for each row execute function ${fn("document_links_guard")}('${ctx.colName("links", "tenant")}');
drop trigger if exists ${ctx.trigger("document_links_check")} on ${links};
create trigger ${ctx.trigger("document_links_check")} before insert on ${links}
  for each row execute function ${fn("document_links_check")}();
${cancelTriggers}

-- The lines of a document with what was copied and what is open for copies to
-- target_type. Without one, what the type that took the most has taken.
drop function if exists ${fn("get_document_lines")}(${idType}, text, text);
create or replace function ${fn("get_document_lines")}(tenant ${idType}, doc_type text, doc_id text, target_type text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_header ${idType};
begin
  if not ${knownType("get_document_lines.doc_type")} then
    ${typeError}
  end if;
  v_header := ${fn("link_header_tenant")}(get_document_lines.doc_type, get_document_lines.doc_id);
  if v_header is distinct from get_document_lines.tenant or not ${can("get_document_lines.tenant", read)}
    or get_document_lines.doc_type = any (${fn("hidden_document_types")}(get_document_lines.tenant)) then
    ${notFound}
  end if;
${lineList}
  ${typeError}
end;
$$;
${userGrant(`${fn("get_document_lines")}(${idType}, text, text, text)`)}

-- Records that a document was made from another: the lines it took with their
-- quantities, or the two headers. Every conversion of the installed blocks
-- calls it in its own transaction, after its own permission check, and so does
-- link_documents. kind copy holds the source: it must be open, and it can't be
-- cancelled while the copy is live. kind lineage only remembers where the
-- document came from, and adds nothing to a pair that is linked already. A pair
-- of headers is linked once.
create or replace function ${fn("record_document_flow")}(tenant ${idType}, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy', amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_link ${links}%rowtype;
  v_line jsonb;
  v_made jsonb := '[]'::jsonb;
begin
  if record_document_flow.kind = 'copy' then
    perform ${fn("assert_document_openable")}(record_document_flow.tenant, record_document_flow.source_type, record_document_flow.source_id);
  end if;
  if record_document_flow.lines is null or jsonb_array_length(record_document_flow.lines) = 0 then
    select * into v_link from ${links} x
    where x.${l("tenant")} = record_document_flow.tenant and x.${l("sourceType")} = record_document_flow.source_type and x.${l("sourceId")} = record_document_flow.source_id
      and x.${l("targetType")} = record_document_flow.target_type and x.${l("targetId")} = record_document_flow.target_id
      and x.${l("releasedAt")} is null
      and (record_document_flow.kind = 'lineage' or (x.${l("sourceLine")} is null and x.${l("kind")} = 'copy'))
    limit 1;
    if found then
      return jsonb_build_array(${linkJson("v_link")});
    end if;
    insert into ${links} (${linkColumns})
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, null, record_document_flow.target_type, record_document_flow.target_id, null, null, record_document_flow.amount, record_document_flow.kind)
      returning * into v_link;
    ${recordLink("created", "created")}
    return jsonb_build_array(${linkJson("v_link")});
  end if;
  for v_line in select e from jsonb_array_elements(record_document_flow.lines) e loop
    insert into ${links} (${linkColumns})
      values (tenant, record_document_flow.source_type, record_document_flow.source_id, nullif(v_line ->> 'sourceLineId', ''), record_document_flow.target_type, record_document_flow.target_id, nullif(v_line ->> 'targetLineId', ''),
        nullif(v_line ->> 'quantity', '')::numeric, nullif(v_line ->> 'amount', '')::bigint, record_document_flow.kind)
      returning * into v_link;
    ${recordLink("created", "created")}
    v_made := v_made || ${linkJson("v_link")};
  end loop;
  return v_made;
end;
$$;
revoke execute on function ${fn("record_document_flow")}(${idType}, text, text, text, text, jsonb, text, bigint) from public, anon, authenticated;

-- Links existing documents: header to header, or line to line with the
-- quantity each line takes. Each line is { sourceLineId, targetLineId?,
-- quantity, amount? }; without lines the link is between the headers. kind
-- lineage only records where the target came from and takes no lines.
drop function if exists ${fn("link_documents")}(${idType}, text, text, text, text, jsonb);
create or replace function ${fn("link_documents")}(tenant ${idType}, source_type text, source_id text, target_type text, target_id text, lines jsonb default null, kind text default 'copy')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_header ${idType};
begin
  if not ${can("link_documents.tenant", link)} then
    ${forbidden("not allowed to link documents")}
  end if;
  if link_documents.lines is not null and jsonb_typeof(link_documents.lines) <> 'array' then
    ${invalid("DOCUMENT_LINKS_INVALID", "lines is a list of { sourceLineId, quantity }")}
  end if;
  if coalesce(link_documents.kind, '') not in ('copy', 'lineage') or (link_documents.kind = 'lineage' and link_documents.lines is not null) then
    ${invalid("DOCUMENT_LINKS_INVALID", "kind is copy or lineage, and lineage takes no lines")}
  end if;
  v_header := ${fn("link_header_tenant")}(link_documents.source_type, link_documents.source_id);
  if v_header is not null and v_header <> link_documents.tenant then
    ${notFound}
  end if;
  return ${fn("record_document_flow")}(link_documents.tenant, link_documents.source_type, link_documents.source_id, link_documents.target_type, link_documents.target_id, link_documents.lines, link_documents.kind);
end;
$$;
${userGrant(`${fn("link_documents")}(${idType}, text, text, text, text, jsonb, text)`)}

-- Copy to: makes a draft of the target type with the chosen quantities, by
-- the build function of blocks.document-links.on, and writes the links in the
-- same transaction. Without lines it copies every line's open quantity. It
-- runs as the caller, so the build function creates the draft under the
-- caller's own row level security; the links go through link_documents.
create or replace function ${fn("copy_document")}(tenant ${idType}, source_type text, source_id text, target_type text, lines jsonb default null, params jsonb default '{}')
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
  if not ${can("copy_document.tenant", link)} then
    ${forbidden("not allowed to copy documents")}
  end if;
  v_lines := copy_document.lines;
  if v_lines is null then
    select coalesce(jsonb_agg(jsonb_build_object('sourceLineId', e ->> 'sourceLineId', 'quantity', e ->> 'open')), '[]'::jsonb) into v_lines
      from jsonb_array_elements(${fn("get_document_lines")}(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type)) e
      where (e ->> 'open')::numeric > 0;
  elsif jsonb_typeof(v_lines) <> 'array' then
    ${invalid("DOCUMENT_LINKS_INVALID", "lines is a list of { sourceLineId, quantity }")}
  end if;
  v_result := ${fn("build_target")}(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_lines, coalesce(copy_document.params, '{}'::jsonb));
  v_target := v_result ->> 'id';
  if v_target is null then
    ${invalid("DOCUMENT_LINKS_BUILDER_INVALID", "the build function returns { id, lines: [{ sourceLineId, targetLineId }] }")}
  end if;
  v_links := ${fn("link_documents")}(copy_document.tenant, copy_document.source_type, copy_document.source_id, copy_document.target_type, v_target,
    (select jsonb_agg(l || jsonb_build_object('targetLineId', (
        select m ->> 'targetLineId' from jsonb_array_elements(coalesce(v_result -> 'lines', '[]'::jsonb)) m where m ->> 'sourceLineId' = l ->> 'sourceLineId' limit 1)))
      from jsonb_array_elements(v_lines) l));
  return jsonb_build_object('targetType', copy_document.target_type, 'targetId', v_target, 'links', v_links);
end;
$$;
${userGrant(`${fn("copy_document")}(${idType}, text, text, text, jsonb, jsonb)`)}

-- Hands the quantities a target document took back to its sources, as when
-- the target is cancelled outside a status the module watches.
create or replace function ${fn("release_document_links")}(tenant ${idType}, target_type text, target_id text, reason text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not ${can("release_document_links.tenant", link)} then
    ${forbidden("not allowed to release document links")}
  end if;
  return ${fn("release_links_for")}(release_document_links.tenant, release_document_links.target_type, release_document_links.target_id, release_document_links.reason);
end;
$$;
${userGrant(`${fn("release_document_links")}(${idType}, text, text, text)`)}

-- Closes a document: no more copies, no ledger or stock effect, the copies
-- already made stay as they are. A closed document can be reopened.
create or replace function ${fn("close_document")}(tenant ${idType}, doc_type text, doc_id text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure ${closures}%rowtype;
  v_header ${idType};
begin
  if not ${can("close_document.tenant", close)} then
    ${forbidden("not allowed to close documents")}
  end if;
  v_header := ${fn("link_header_tenant")}(close_document.doc_type, close_document.doc_id);
  if v_header is not null and v_header <> close_document.tenant then
    ${notFound}
  end if;
  perform ${fn("assert_document_openable")}(close_document.tenant, close_document.doc_type, close_document.doc_id);
  insert into ${closures} (${c("tenant")}, ${c("documentType")}, ${c("documentId")}, ${c("closeReason")}, ${c("closedBy")})
    values (tenant, close_document.doc_type, close_document.doc_id, nullif(trim(close_document.reason), ''), auth.uid())
    on conflict (${c("documentType")}, ${c("documentId")}) do update
      set ${c("closedAt")} = now(), ${c("closedBy")} = auth.uid(), ${c("closeReason")} = excluded.${c("closeReason")},
        ${c("reopenedAt")} = null, ${c("reopenedBy")} = null
    returning * into v_closure;
  ${recordClosure("closed", "closed")}
  return ${closureJson("v_closure")};
end;
$$;
${userGrant(`${fn("close_document")}(${idType}, text, text, text)`)}

create or replace function ${fn("reopen_document")}(tenant ${idType}, doc_type text, doc_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure ${closures}%rowtype;
begin
  if not ${can("reopen_document.tenant", close)} then
    ${forbidden("not allowed to reopen documents")}
  end if;
  ${requireTouched(
    `update ${closures} x set ${c("reopenedAt")} = now(), ${c("reopenedBy")} = auth.uid()
    where x.${c("tenant")} = reopen_document.tenant and x.${c("documentType")} = reopen_document.doc_type
      and x.${c("documentId")} = reopen_document.doc_id and x.${c("reopenedAt")} is null
    returning * into v_closure;`,
    conflict("DOCUMENT_LINKS_NOT_CLOSED", "this document is not closed"),
  )}
  ${recordClosure("reopened", "reopened")}
  return ${closureJson("v_closure")};
end;
$$;
${userGrant(`${fn("reopen_document")}(${idType}, text, text)`)}

create or replace function ${fn("get_document_closure")}(tenant ${idType}, doc_type text, doc_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_closure ${closures}%rowtype;
begin
  if not ${can("get_document_closure.tenant", read)} then
    ${notFound}
  end if;
  ${loadRecordUnguarded(
    `select * into v_closure from ${closures} x
    where x.${c("tenant")} = get_document_closure.tenant and x.${c("documentType")} = get_document_closure.doc_type and x.${c("documentId")} = get_document_closure.doc_id;`,
    `return jsonb_build_object('id', null, 'organizationId', get_document_closure.tenant, 'documentType', get_document_closure.doc_type,
      'documentId', get_document_closure.doc_id, 'closed', false, 'closedAt', null, 'closedBy', null, 'closeReason', null,
      'reopenedAt', null, 'reopenedBy', null);`,
    "organization argument",
  )}
  return ${closureJson("v_closure")};
end;
$$;
${userGrant(`${fn("get_document_closure")}(${idType}, text, text)`)}
${traceFunctions(ctx, types)}
-- Links, latest first, without those that name a kind of document the caller
-- may not read. filters is { sourceType, sourceId, targetType, targetId, kind
-- (each a value or a list), live, search, sort, direction, facet, count,
-- limit, after, paged, total, totalCap } (ADR 0749).
create or replace function ${fn("list_document_links")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_document_links.filters, '{}'::jsonb);
  v_hidden text[] := ${fn("hidden_document_types")}(list_document_links.tenant);
  v_search text := ${searchPattern()};
  ${listDeclare(lineSpec)}
begin
  if not ${can("list_document_links.tenant", read)} then
    ${forbidden("not allowed to read document links")}
  end if;
  ${listBody(lineSpec)}
end;
$$;
${userGrant(`${fn("list_document_links")}(${idType}, jsonb)`)}
`;
}
