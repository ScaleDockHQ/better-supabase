import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlTableSpec,
} from "../context.ts";

import { sqlString } from "../../core/template.ts";
import {
  filterAny,
  filterFlag,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  SERVICE_CALLER,
  fail,
  lockTable,
  userGrant,
  conflict,
} from "../shared.ts";
import { lifecycleJson } from "./data-lifecycle-app.ts";
import { eraseSql } from "./data-lifecycle-erase.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The kinds of request GDPR Arts. 15 to 18, 20 and 21 give a data subject. */
const DSAR_KINDS = [
  "access",
  "erasure",
  "rectification",
  "portability",
  "restriction",
  "objection",
] as const;

/** Where a request stands. */
const DSAR_STATUSES = ["received", "verified", "fulfilled", "refused"] as const;

/** The request table. */
export const DSAR_TABLES: Readonly<Record<string, BlockSqlTableSpec>> = {
  requests: {
    name: "data_subject_requests",
    columns: {
      id: "id",
      tenant: "tenant_id",
      kind: "kind",
      requester: "requester",
      subjectType: "subject_type",
      subjectId: "subject_id",
      details: "details",
      status: "status",
      receivedAt: "received_at",
      receivedBy: "received_by",
      dueAt: "due_at",
      extendedAt: "extended_at",
      extensionReason: "extension_reason",
      verifiedAt: "verified_at",
      verifiedBy: "verified_by",
      verificationMethod: "verification_method",
      exportId: "export_id",
      resolution: "resolution",
      closedAt: "closed_at",
      closedBy: "closed_by",
      restrictedAt: "restricted_at",
      liftedAt: "lifted_at",
      liftedBy: "lifted_by",
      notifiedAt: "subject_notified_at",
      liftReason: "lift_reason",
    },
    lifecycle: {
      tenant: "tenant",
      export: false,
      erase: { mode: "keep", retention: "audit" },
    },
    app: {},
  },
};

export const DSAR_CONTRACT: readonly BlockSqlContractFunction[] = [
  {
    name: "open_data_subject_request",
    args: ["{id}", "text", "text", "text", "text", "text"],
    returns: "jsonb",
  },
  {
    name: "verify_data_subject_request",
    args: ["uuid", "text"],
    returns: "jsonb",
  },
  {
    name: "extend_data_subject_request",
    args: ["uuid", "text"],
    returns: "jsonb",
  },
  { name: "erase_data_subject", args: ["uuid"], returns: "jsonb" },
  {
    name: "fulfil_data_subject_request",
    args: ["uuid", "text"],
    returns: "jsonb",
  },
  {
    name: "refuse_data_subject_request",
    args: ["uuid", "text"],
    returns: "jsonb",
  },
  {
    name: "lift_data_subject_restriction",
    args: ["uuid", "timestamptz", "text"],
    returns: "jsonb",
  },
  {
    name: "is_subject_restricted",
    args: ["text", "text", "text"],
    returns: "boolean",
  },
  {
    name: "list_data_subject_requests",
    args: ["{id}", "text", "boolean"],
    returns: "jsonb",
  },
  {
    name: "page_data_subject_requests",
    args: ["{id}", "jsonb"],
    returns: "jsonb",
  },
  { name: "get_data_subject_request", args: ["uuid"], returns: "jsonb" },
];

const kindList = DSAR_KINDS.map((kind) => sqlString(kind)).join(", ");
const statusList = DSAR_STATUSES.map((status) => sqlString(status)).join(", ");

/**
 * The condition that a subject has an active restriction of processing (Art. 18)
 * in a tenant: a fulfilled restriction request that was not lifted. Erasure and
 * the module's purges skip such a subject's rows.
 */
function restrictedSql(
  ctx: BlockSqlContext,
  tenant: string,
  subjectType: string,
  subjectId: string,
): string {
  return `${ctx.fn("is_subject_restricted")}(${tenant}, ${subjectType}, ${subjectId})`;
}

/**
 * The GDPR data subject request workflow: the table and the functions that
 * open, verify, extend, fulfil, refuse and lift a request. The due date is one
 * calendar month after receipt, extended once by two further months from the
 * same receipt (Art. 12(3)). A fulfilled restriction request (Art. 18) marks
 * its record restricted until it is lifted, and lifting records when the
 * subject was told (Art. 18(3)).
 */
export function dsarSql(ctx: BlockSqlContext): string {
  const id = ctx.idType;
  const t = ctx.table("requests");
  const c = (logical: string): string => ctx.col("requests", logical);
  const fn = (name: string): string => ctx.fn(name);
  const permissions = moduleOperations("data-lifecycle");
  const exportPermission = ctx.permission("export", permissions.export);

  const json = (row: string, whole?: string): string =>
    lifecycleJson(ctx, "requests", row, whole);

  const allowed = (tenant: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, exportPermission)})`;

  const event = (type: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('requestId', v_row.${c("id")}, 'organizationId', v_row.${c("tenant")}::text, 'kind', v_row.${c("kind")}::text, 'status', v_row.${c("status")}::text, 'dueAt', v_row.${c("dueAt")})`,
      subject: `'data-subject-requests/' || v_row.${c("id")}::text`,
      tenant: `v_row.${c("tenant")}`,
      audit: {
        category: "data",
        targetType: "data_subject_request",
        recordId: `v_row.${c("id")}::text`,
      },
    });

  const forbidden = fail(
    "DSAR_FORBIDDEN",
    "You may not handle data subject requests here",
  );

  const requestPage = {
    name: "page_data_subject_requests",
    from: t,
    alias: "x",
    where: [
      `x.${c("tenant")} = page_data_subject_requests.tenant`,
      filterAny("status", `x.${c("status")}::text`),
      filterAny("kind", `x.${c("kind")}::text`),
      `(not ${filterFlag("open")} or x.${c("closedAt")} is null)`,
      `(not ${filterFlag("overdue")} or (x.${c("closedAt")} is null and x.${c("dueAt")} < now()))`,
      `(v_search is null or x.${c("subjectId")} ilike v_search or x.${c("requester")}::text ilike v_search)`,
    ],
    keys: [
      { expr: `x.${c("dueAt")}`, dir: "asc", type: "timestamptz" },
      { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      dueAt: [
        { expr: `x.${c("dueAt")}`, dir: "asc", type: "timestamptz" },
        { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
      ],
      receivedAt: [
        { expr: `x.${c("receivedAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: { status: `x.${c("status")}::text`, kind: `x.${c("kind")}::text` },
    rowJson: `${json("x", "x.*")} || jsonb_build_object('overdue', x.${c("closedAt")} is null and x.${c("dueAt")} < now())`,
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("DSAR_INVALID", message, "22023"),
  } as const;

  const missing = fail("DSAR_NOT_FOUND", "request not found", "P0002");

  const closed = fail(
    "DSAR_CLOSED",
    "the request is already fulfilled or refused",
    "55000",
  );

  return `
-- One row per data subject request (GDPR Arts. 15 to 18, 20 and 21). due_at
-- is one month after receipt; extended_at records the single extension of two
-- further months. restricted_at marks a fulfilled restriction request (Art.
-- 18): erasure and purges leave the record alone until lifted_at, which needs
-- subject_notified_at, the time the subject was told (Art. 18(3)).
create table if not exists ${t} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${id} not null,
  ${c("kind")} text not null check (${c("kind")} in (${kindList})),
  ${c("requester")} text not null check (length(${c("requester")}) between 1 and 320),
  ${c("subjectType")} text,
  ${c("subjectId")} text,
  ${c("details")} text check (${c("details")} is null or length(${c("details")}) <= 5000),
  ${c("status")} text not null default 'received' check (${c("status")} in (${statusList})),
  ${c("receivedAt")} timestamptz not null default now(),
  ${c("receivedBy")} uuid,
  ${c("dueAt")} timestamptz not null,
  ${c("extendedAt")} timestamptz,
  ${c("extensionReason")} text,
  ${c("verifiedAt")} timestamptz,
  ${c("verifiedBy")} uuid,
  ${c("verificationMethod")} text,
  ${c("exportId")} uuid,
  ${c("resolution")} text,
  ${c("closedAt")} timestamptz,
  ${c("closedBy")} uuid,
  ${c("restrictedAt")} timestamptz,
  ${c("liftedAt")} timestamptz,
  ${c("liftedBy")} uuid,
  ${c("notifiedAt")} timestamptz,
  ${c("liftReason")} text check (${c("liftReason")} is null or length(${c("liftReason")}) <= 2000),
  check ((${c("subjectType")} is null) = (${c("subjectId")} is null)),
  check (${c("restrictedAt")} is null or ${c("kind")} = 'restriction'),
  check (${c("liftedAt")} is null or (${c("restrictedAt")} is not null and ${c("notifiedAt")} is not null and ${c("notifiedAt")} <= ${c("liftedAt")}))
);
create index if not exists ${ctx.naming.rename("data_subject_requests_tenant_idx")} on ${t} (${c("tenant")});
create index if not exists ${ctx.naming.rename("data_subject_requests_open_idx")} on ${t} (${c("tenant")}, ${c("dueAt")}) where ${c("closedAt")} is null;
create index if not exists ${ctx.naming.rename("data_subject_requests_restricted_idx")} on ${t} (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}) where ${c("restrictedAt")} is not null and ${c("liftedAt")} is null;
${lockTable(t)}

-- Opens a request: kind is access, erasure, rectification, portability,
-- restriction or objection; requester says who asked (an email address or a
-- name). A request about a record names it with subject_type and subject_id,
-- which an access, portability or restriction request needs to be fulfilled.
-- The due date is one calendar month after receipt (Art. 12(3)).
create or replace function ${fn("open_data_subject_request")}(tenant ${id}, kind text, requester text, subject_type text default null, subject_id text default null, details text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t};
begin
  if not ${allowed("open_data_subject_request.tenant")} then
    ${forbidden}
  end if;
  if open_data_subject_request.kind is null or open_data_subject_request.kind not in (${kindList}) then
    ${fail("DSAR_INVALID", "kind must be access, erasure, rectification, portability, restriction or objection", "22023")}
  end if;
  if open_data_subject_request.requester is null or length(trim(open_data_subject_request.requester)) = 0 then
    ${fail("DSAR_INVALID", "requester is required", "22023")}
  end if;
  if (open_data_subject_request.subject_type is null) <> (open_data_subject_request.subject_id is null) then
    ${fail("DSAR_INVALID", "subject_type and subject_id go together", "22023")}
  end if;
  insert into ${t} (${c("tenant")}, ${c("kind")}, ${c("requester")}, ${c("subjectType")}, ${c("subjectId")}, ${c("details")}, ${c("receivedBy")}, ${c("receivedAt")}, ${c("dueAt")})
  values (open_data_subject_request.tenant, open_data_subject_request.kind, trim(open_data_subject_request.requester), open_data_subject_request.subject_type, open_data_subject_request.subject_id, open_data_subject_request.details, auth.uid(), now(), now() + interval '1 month')
  returning * into v_row;
  ${event("data_subject_request.received")}
  return ${json("v_row")};
end;
$$;

-- Records that the requester's identity was checked (Art. 12(6)); method says
-- how, for example "signed in" or "ID document".
-- @bsb-human-only
create or replace function ${fn("verify_data_subject_request")}(id uuid, method text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t};
begin
  select * into v_row from ${t} x where x.${c("id")} = verify_data_subject_request.id for update;
  if v_row.${c("id")} is null then
    ${missing}
  end if;
  if not ${allowed(`v_row.${c("tenant")}`)} then
    ${missing}
  end if;
  if v_row.${c("closedAt")} is not null then
    ${closed}
  end if;
  if verify_data_subject_request.method is null or length(trim(verify_data_subject_request.method)) = 0 then
    ${fail("DSAR_INVALID", "method is required", "22023")}
  end if;
  update ${t} x set ${c("status")} = 'verified', ${c("verifiedAt")} = now(), ${c("verifiedBy")} = auth.uid(), ${c("verificationMethod")} = trim(verify_data_subject_request.method)
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${event("data_subject_request.verified")}
  return ${json("v_row")};
end;
$$;

-- Extends the due date by two further months, once, when the request is
-- complex or there are many of them (Art. 12(3)): three calendar months after
-- receipt. The reason is kept for the requester.
create or replace function ${fn("extend_data_subject_request")}(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t};
begin
  select * into v_row from ${t} x where x.${c("id")} = extend_data_subject_request.id for update;
  if v_row.${c("id")} is null then
    ${missing}
  end if;
  if not ${allowed(`v_row.${c("tenant")}`)} then
    ${missing}
  end if;
  if v_row.${c("closedAt")} is not null then
    ${closed}
  end if;
  if v_row.${c("extendedAt")} is not null then
    ${conflict("DSAR_EXTENDED", "the due date was already extended once")}
  end if;
  if extend_data_subject_request.reason is null or length(trim(extend_data_subject_request.reason)) = 0 then
    ${fail("DSAR_INVALID", "reason is required", "22023")}
  end if;
  update ${t} x set ${c("dueAt")} = x.${c("receivedAt")} + interval '3 months', ${c("extendedAt")} = now(), ${c("extensionReason")} = trim(extend_data_subject_request.reason)
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${event("data_subject_request.extended")}
  return ${json("v_row")};
end;
$$;

-- Fulfils a verified request. Access and portability start the NDJSON export
-- of the named record (request_subject_export) and keep its id; the export job
-- writes the files. Erasure refuses while a legal hold covers every kind of
-- record and otherwise records that the app deleted or anonymized the data;
-- rectification records what changed; restriction marks the named record
-- restricted until lift_data_subject_restriction; objection records whether
-- processing stopped or which compelling grounds override it (Art. 21(1)).
-- resolution is required for all four.
-- @bsb-human-only
create or replace function ${fn("fulfil_data_subject_request")}(id uuid, resolution text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t};
  v_export jsonb;
  v_export_id uuid;
begin
  select * into v_row from ${t} x where x.${c("id")} = fulfil_data_subject_request.id for update;
  if v_row.${c("id")} is null then
    ${missing}
  end if;
  if not ${allowed(`v_row.${c("tenant")}`)} then
    ${missing}
  end if;
  if v_row.${c("closedAt")} is not null then
    ${closed}
  end if;
  if v_row.${c("verifiedAt")} is null then
    ${fail("DSAR_UNVERIFIED", "verify the requester's identity first", "55000")}
  end if;
  if v_row.${c("kind")} in ('access', 'portability') then
    if v_row.${c("subjectType")} is null then
      ${fail("DSAR_INVALID", "an access or portability request names the record to export", "22023")}
    end if;
    v_export := ${fn("request_subject_export")}(v_row.${c("subjectType")}, v_row.${c("subjectId")}, 'ndjson');
    v_export_id := (v_export ->> 'id')::uuid;
  else
    if fulfil_data_subject_request.resolution is null or length(trim(fulfil_data_subject_request.resolution)) = 0 then
      ${fail("DSAR_INVALID", "resolution is required", "22023")}
    end if;
    if v_row.${c("kind")} = 'erasure' and ${fn("is_held")}('data_subject_request', v_row.${c("tenant")}::text) then
      ${fail("DSAR_HELD", "a legal hold stops the erasure; refuse the request with its reason", "55000")}
    end if;
    if v_row.${c("kind")} = 'erasure' and v_row.${c("subjectType")} is not null and ${restrictedSql(ctx, `v_row.${c("tenant")}::text`, `v_row.${c("subjectType")}`, `v_row.${c("subjectId")}`)} then
      ${conflict("DSAR_RESTRICTED", "the record's processing is restricted; lift the restriction first")}
    end if;
    if v_row.${c("kind")} = 'restriction' and v_row.${c("subjectType")} is null then
      ${fail("DSAR_INVALID", "a restriction request names the record to restrict", "22023")}
    end if;
  end if;
  update ${t} x set ${c("status")} = 'fulfilled', ${c("closedAt")} = now(), ${c("closedBy")} = auth.uid(), ${c("exportId")} = v_export_id, ${c("resolution")} = nullif(trim(fulfil_data_subject_request.resolution), ''),
    ${c("restrictedAt")} = case when x.${c("kind")} = 'restriction' then now() end
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${event("data_subject_request.fulfilled")}
  return ${json("v_row")};
end;
$$;

-- Refuses a request with its reason (Art. 12(4)): the requester gets it with
-- the right to complain to the supervisory authority.
-- @bsb-human-only
create or replace function ${fn("refuse_data_subject_request")}(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t};
begin
  select * into v_row from ${t} x where x.${c("id")} = refuse_data_subject_request.id for update;
  if v_row.${c("id")} is null then
    ${missing}
  end if;
  if not ${allowed(`v_row.${c("tenant")}`)} then
    ${missing}
  end if;
  if v_row.${c("closedAt")} is not null then
    ${closed}
  end if;
  if refuse_data_subject_request.reason is null or length(trim(refuse_data_subject_request.reason)) = 0 then
    ${fail("DSAR_INVALID", "reason is required", "22023")}
  end if;
  update ${t} x set ${c("status")} = 'refused', ${c("closedAt")} = now(), ${c("closedBy")} = auth.uid(), ${c("resolution")} = trim(refuse_data_subject_request.reason)
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${event("data_subject_request.refused")}
  return ${json("v_row")};
end;
$$;

-- Lifts the restriction a fulfilled restriction request placed (Art. 18(3)).
-- notified_at is when the subject was told that the restriction ends; it must
-- not be in the future, so the subject always hears first. The reason says
-- which ground ended (the accuracy was verified, the objection was decided).
create or replace function ${fn("lift_data_subject_restriction")}(id uuid, notified_at timestamptz, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t};
begin
  select * into v_row from ${t} x where x.${c("id")} = lift_data_subject_restriction.id for update;
  if v_row.${c("id")} is null then
    ${missing}
  end if;
  if not ${allowed(`v_row.${c("tenant")}`)} then
    ${missing}
  end if;
  if v_row.${c("kind")} <> 'restriction' or v_row.${c("restrictedAt")} is null then
    ${conflict("DSAR_NOT_RESTRICTED", "only a fulfilled restriction request is lifted")}
  end if;
  if v_row.${c("liftedAt")} is not null then
    ${conflict("DSAR_LIFTED", "the restriction was already lifted")}
  end if;
  if lift_data_subject_restriction.notified_at is null or lift_data_subject_restriction.notified_at > now() then
    ${fail("DSAR_NOT_NOTIFIED", "tell the subject before the restriction is lifted (Art. 18(3)) and pass when", "22023")}
  end if;
  if lift_data_subject_restriction.reason is null or length(trim(lift_data_subject_restriction.reason)) = 0 then
    ${fail("DSAR_INVALID", "reason is required", "22023")}
  end if;
  update ${t} x set ${c("liftedAt")} = now(), ${c("liftedBy")} = auth.uid(), ${c("notifiedAt")} = lift_data_subject_restriction.notified_at, ${c("liftReason")} = trim(lift_data_subject_restriction.reason)
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${event("data_subject_request.restriction_lifted")}
  return ${json("v_row")};
end;
$$;

-- Whether the subject has an active restriction of processing in the tenant:
-- a fulfilled restriction request that was not lifted. Erasure and the purges
-- of the data-lifecycle module skip the subject's rows while it holds.
create or replace function ${fn("is_subject_restricted")}(tenant text, subject_type text, subject_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from ${t} x
    where x.${c("tenant")} = better_supabase.try_column_type(is_subject_restricted.tenant, (null::${t}).${c("tenant")})
      and x.${c("subjectType")} = is_subject_restricted.subject_type
      and x.${c("subjectId")} = is_subject_restricted.subject_id
      and x.${c("restrictedAt")} is not null
      and x.${c("liftedAt")} is null
  )
$$;

-- The organization's requests, the nearest due date first. status filters by
-- status; open_only leaves out fulfilled and refused ones. overdue is true for
-- an open request past its due date.
create or replace function ${fn("list_data_subject_requests")}(tenant ${id}, status text default null, open_only boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${allowed("list_data_subject_requests.tenant")} then
    ${forbidden}
  end if;
  return coalesce((
    select jsonb_agg(${json("x", "x.*")} || jsonb_build_object('overdue', x.${c("closedAt")} is null and x.${c("dueAt")} < now()) order by x.${c("dueAt")}, x.${c("id")})
    from ${t} x
    where x.${c("tenant")} = list_data_subject_requests.tenant
      and (list_data_subject_requests.status is null or x.${c("status")} = list_data_subject_requests.status)
      and (not list_data_subject_requests.open_only or x.${c("closedAt")} is null)
  ), '[]'::jsonb);
end;
$$;

revoke execute on function ${fn("open_data_subject_request")}(${id}, text, text, text, text, text) from public, anon;
revoke execute on function ${fn("verify_data_subject_request")}(uuid, text) from public, anon;
revoke execute on function ${fn("extend_data_subject_request")}(uuid, text) from public, anon;
revoke execute on function ${fn("fulfil_data_subject_request")}(uuid, text) from public, anon;
revoke execute on function ${fn("refuse_data_subject_request")}(uuid, text) from public, anon;
revoke execute on function ${fn("lift_data_subject_restriction")}(uuid, timestamptz, text) from public, anon;
revoke execute on function ${fn("is_subject_restricted")}(text, text, text) from public, anon, authenticated;
-- The organization's data subject requests as a keyset page, the nearest due date first (ADR 1077). filters is { status, kind (each a value or a list), open (true leaves out fulfilled and refused ones), overdue (true keeps the open ones past their due date), search (subject id and requester), sort (dueAt, receivedAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function ${fn("page_data_subject_requests")}(tenant ${id}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_data_subject_requests.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(requestPage)}
begin
  if not ${allowed("page_data_subject_requests.tenant")} then
    ${forbidden}
  end if;
  ${listBody(requestPage)}
end;
$$;
${userGrant(`${fn("page_data_subject_requests")}(${id}, jsonb)`)}

-- One data subject request, or a not-found error. Needs the export permission.
create or replace function ${fn("get_data_subject_request")}(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t}%rowtype;
begin
  ${loadRecordUnguarded(`select * into v_row from ${t} x where x.${c("id")} = get_data_subject_request.request_id;`, fail("DSAR_NOT_FOUND", "data subject request not found", "P0002"), "guard in function")}
  if not ${allowed(`v_row.${c("tenant")}`)} then
    ${fail("DSAR_NOT_FOUND", "data subject request not found", "P0002")}
  end if;
  return ${json("v_row", "v_row")} || jsonb_build_object('overdue', v_row.${c("closedAt")} is null and v_row.${c("dueAt")} < now());
end;
$$;
${userGrant(`${fn("get_data_subject_request")}(uuid)`)}

revoke execute on function ${fn("list_data_subject_requests")}(${id}, text, boolean) from public, anon;
grant execute on function ${fn("open_data_subject_request")}(${id}, text, text, text, text, text) to authenticated, service_role;
grant execute on function ${fn("verify_data_subject_request")}(uuid, text) to authenticated, service_role;
grant execute on function ${fn("extend_data_subject_request")}(uuid, text) to authenticated, service_role;
grant execute on function ${fn("fulfil_data_subject_request")}(uuid, text) to authenticated, service_role;
grant execute on function ${fn("refuse_data_subject_request")}(uuid, text) to authenticated, service_role;
grant execute on function ${fn("lift_data_subject_restriction")}(uuid, timestamptz, text) to authenticated, service_role;
grant execute on function ${fn("is_subject_restricted")}(text, text, text) to service_role;
grant execute on function ${fn("list_data_subject_requests")}(${id}, text, boolean) to authenticated, service_role;
${eraseSql(ctx)}`;
}
