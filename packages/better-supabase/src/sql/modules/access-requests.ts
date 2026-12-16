import type { AccessRequestsEvents } from "../../blocks/access-requests/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  filterAny,
  filterFirst,
  filterFlag,
  filterSet,
  listBody,
  listDeclare,
} from "../list-template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { branchOnFound, loadRecordUnguarded } from "../record-guard.ts";
import {
  extraFieldsArg,
  extraFieldsJson,
  fail,
  lockTable,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import {
  endRecordSql,
  grantRecordSql,
  RECORD_COLUMNS,
  recordAccessSql,
  recordsEnabled,
} from "./access-requests-records.ts";
import { DURATION, policyOf, policySnapshot } from "./approvals-policies.ts";
import { roleNameOf } from "./memberships.ts";
import { roleValue } from "./organizations-roles.ts";
import { accessModel, OPERATIONS, roleNames } from "./permissions-model.ts";

/** Requests this block files with approvals; their subject is its row. */
const ACCESS_REQUEST_SUBJECT = "access_request";

const WHERE = "blocks.access-requests.options";

const PAYLOAD = [
  "organizationId",
  "userId",
  "role",
  "id",
  "approvalId",
  "expiresAt",
] as const;

const RECORD_PAYLOAD = [
  ...PAYLOAD,
  "target",
  "subjectType",
  "subjectId",
  "action",
] as const;

const EVENTS: BlockSqlEvents<AccessRequestsEvents> = {
  "access_request.requested": {
    subject: "access-requests",
    payload: RECORD_PAYLOAD,
  },
  "access_request.approved": {
    subject: "access-requests",
    payload: RECORD_PAYLOAD,
  },
  "access_request.ended": {
    subject: "access-requests",
    payload: [...RECORD_PAYLOAD, "reason"],
  },
  "access_request.emergency_opened": {
    subject: "access-requests",
    payload: [...RECORD_PAYLOAD, "reason"],
  },
  "access_request.emergency_reviewed": {
    subject: "access-requests",
    payload: [...RECORD_PAYLOAD, "verdict"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    access_request: {
      table: "requests",
      singular: "access_request",
      primary: true,
    },
  },
  events: EVENTS,
  hooks: [
    "before_access_request",
    "after_access_request",
    "before_access_grant",
    "after_access_grant",
  ],
  options: ["roles", "policy", "maxDuration", "join", "emergency"],
  tables: {
    requests: {
      name: "access_requests",
      lifecycle: { tenant: "tenant", user: "user", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        user: "user_id",
        role: "role",
        target: "target",
        subjectType: "subject_type",
        subjectId: "subject_id",
        action: "action",
        emergency: "emergency",
        member: "member_id",
        reviewVerdict: "review_verdict",
        reviewNote: "review_note",
        reviewedBy: "reviewed_by",
        reviewedAt: "reviewed_at",
        previousRole: "previous_role",
        reason: "reason",
        duration: "duration",
        approval: "approval_id",
        grantedAt: "granted_at",
        expiresAt: "expires_at",
        endedAt: "ended_at",
        createdAt: "created_at",
      },
      app: {},
      optional: ["reason", ...RECORD_COLUMNS],
    },
  },
};

/** The keys a request read returns, which no extra column may shadow. */
const REQUEST_KEYS: readonly string[] = [
  "id",
  "target",
  "role",
  "subjectType",
  "subjectId",
  "action",
  "emergency",
  "review",
  "reason",
  "duration",
  "status",
  "fields",
];

/** `options.roles`, or every role but `owner` when the model names them. */
function requestableRoles(ctx: BlockSqlContext): readonly string[] {
  const raw = ctx.option("roles");

  if (raw === undefined) {
    return roleNames(ctx).filter((role) => role !== "owner");
  }

  if (
    !Array.isArray(raw) ||
    raw.length === 0 ||
    !raw.every((role) => typeof role === "string" && role.length > 0)
  ) {
    throw new TypeError(`${WHERE}.roles must be a non-empty list of roles`);
  }

  return raw.filter((role): role is string => typeof role === "string");
}

/** `options.policy` as an approvals policy; defaults to one approver step. */
function accessPolicy(ctx: BlockSqlContext): string {
  const raw = ctx.option("policy") ?? {
    steps: [
      {
        approvers: {
          permission: ctx.permissionKey("approve", "members.update_role"),
        },
      },
    ],
  };

  const policy = policyOf(
    ACCESS_REQUEST_SUBJECT,
    "grant",
    raw,
    `${WHERE}.policy`,
  );

  if (policy.run !== undefined) {
    throw new TypeError(
      `${WHERE}.policy.run is not allowed; the final approval grants the role`,
    );
  }

  return policySnapshot(policy);
}

function maxDuration(ctx: BlockSqlContext): string | undefined {
  const raw = ctx.option("maxDuration");

  if (raw === undefined) {
    return undefined;
  }

  if (typeof raw !== "string" || !DURATION.test(raw)) {
    throw new TypeError(
      `${WHERE}.maxDuration must be an ISO 8601 duration such as P7D`,
    );
  }

  return raw;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const requests = ctx.table("requests");
  const c = (column: string): string => ctx.col("requests", column);
  const fn = (name: string): string => ctx.fn(name);
  const approvals = ctx.of("approvals");
  const ar = approvals.table("requests");
  const a = (column: string): string => approvals.col("requests", column);
  const members = ctx.of("memberships");
  const m = members.table("memberships");
  const mu = members.col("memberships", "user");
  const mt = members.col("memberships", "tenant");
  const mr = members.col("memberships", "role");
  const read = ctx.permission("read", OPERATIONS["access-requests.read"]);
  const create = ctx.permission("create", OPERATIONS["access-requests.create"]);
  const manage = ctx.permission("manage", OPERATIONS["access-requests.manage"]);
  const extras = ctx.extraColumns("requests", REQUEST_KEYS);
  const roles = requestableRoles(ctx);
  const policy = accessPolicy(ctx);
  const max = maxDuration(ctx);
  const join = ctx.flag("join", false);
  const provider = accessModel(ctx) === "provider";
  const hasReason = ctx.has("requests", "reason");
  const records = recordsEnabled(ctx);

  const reasonOf = (row: string): string =>
    hasReason ? `${row}.${c("reason")}` : "null::text";

  const roleCheck =
    roles.length === 0
      ? `request_access.role = 'owner'`
      : `not (request_access.role = any (array[${roles.map(sqlString).join(", ")}]::text[]))`;

  const status = (row: string, approval: string): string =>
    `case when ${row}.${c("endedAt")} is not null then 'ended' when ${row}.${c("grantedAt")} is not null then 'granted' else coalesce(${approval}.${a("status")}, 'pending') end`;

  const recordJson = (row: string): string =>
    records
      ? `, 'target', ${row}.${c("target")}, 'subjectType', ${row}.${c("subjectType")}, 'subjectId', ${row}.${c("subjectId")}, 'action', ${row}.${c("action")}, 'emergency', ${row}.${c("emergency")}, 'review', case when ${row}.${c("reviewedAt")} is null then null else jsonb_build_object('verdict', ${row}.${c("reviewVerdict")}, 'note', ${row}.${c("reviewNote")}, 'reviewedBy', ${row}.${c("reviewedBy")}, 'reviewedAt', ${row}.${c("reviewedAt")}) end`
      : "";

  const json = (row: string, state: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'userId', ${row}.${c("user")}, 'role', ${row}.${c("role")}${recordJson(row)}, 'previousRole', ${row}.${c("previousRole")}, 'reason', ${reasonOf(row)}, 'duration', ${row}.${c("duration")}::text, 'status', ${state}, 'approvalId', ${row}.${c("approval")}, 'grantedAt', ${row}.${c("grantedAt")}, 'expiresAt', ${row}.${c("expiresAt")}, 'endedAt', ${row}.${c("endedAt")}, 'createdAt', ${row}.${c("createdAt")}${extraFieldsJson(row, extras)})`;

  // The requests with their derived status, so a filter and a facet read it
  // as a column.
  const list = {
    name: "list_access_requests",
    from: `(select q.*, ${status("q", "x")} as bs_status from ${requests} q left join ${ar} x on x.${a("id")} = q.${c("approval")})`,
    alias: "r",
    where: [
      `r.${c("tenant")} = list_access_requests.tenant`,
      `(r.${c("user")} = auth.uid() or (not ${filterFlag("mine")} and (${SERVICE_CALLER} or ${ctx.can("tenant", "list_access_requests.tenant", read)})))`,
      filterAny("status", "r.bs_status"),
      filterAny("role", `r.${c("role")}::text`),
      `(not ${filterSet("before")} or r.${c("createdAt")} < (${filterFirst("before")})::timestamptz)`,
    ],
    keys: [
      { expr: `r.${c("createdAt")}`, dir: "desc", type: "timestamptz" },
      { expr: `r.${c("id")}`, dir: "desc", type: "uuid" },
    ],
    sorts: {
      createdAt: [
        { expr: `r.${c("createdAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `r.${c("id")}`, dir: "desc", type: "uuid" },
      ],
    },
    facets: { status: "r.bs_status", role: `r.${c("role")}` },
    rowJson: json("r", "r.bs_status"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string): string =>
      fail("ACCESS_REQUEST_INVALID", message, "22023"),
  } as const;

  const recordPayload = (row: string): string =>
    records
      ? `, 'target', ${row}.${c("target")}, 'subjectType', ${row}.${c("subjectType")}, 'subjectId', ${row}.${c("subjectId")}, 'action', ${row}.${c("action")}`
      : `, 'target', 'role', 'subjectType', null::text, 'subjectId', null::text, 'action', null::text`;

  const record = (
    event: string,
    row: string,
    extra = "",
    summary = "",
  ): string =>
    ctx.record({
      type: event,
      payload: `jsonb_build_object('organizationId', ${row}.${c("tenant")}::text, 'userId', ${row}.${c("user")}, 'role', ${row}.${c("role")}, 'id', ${row}.${c("id")}, 'approvalId', ${row}.${c("approval")}, 'expiresAt', ${row}.${c("expiresAt")}${recordPayload(row)}${extra})`,
      subject: `'access-requests/' || ${row}.${c("id")}::text`,
      tenant: `${row}.${c("tenant")}`,
      audit: {
        category: "membership",
        targetType: "user",
        recordId: `${row}.${c("user")}::text`,
        ...(summary === "" ? {} : { summary }),
      },
    });

  const durationCheck =
    max === undefined
      ? `
  v_duration := request_access.duration;`
      : `
  v_duration := coalesce(request_access.duration, ${sqlString(max)}::interval);
  if v_duration > ${sqlString(max)}::interval then
    ${fail("ACCESS_DURATION_INVALID", `access can last at most ${max}`, "22023")}
  end if;`;

  const grantRole = provider
    ? `
  -- The authorization provider's adapter grants the role from the event.
  null;`
    : `
  select ${roleNameOf(members, "m")} into v_previous from ${m} m
  where m.${mt} = v_row.${c("tenant")} and m.${mu} = v_row.${c("user")}
  for update;
  if found then
    update ${m} set ${mr} = ${roleValue(ctx, `v_row.${c("role")}`, `v_row.${c("tenant")}`)}
    where ${mt} = v_row.${c("tenant")} and ${mu} = v_row.${c("user")};
  else
    insert into ${m} (${mt}, ${mu}, ${mr})
    values (v_row.${c("tenant")}, v_row.${c("user")}, ${roleValue(ctx, `v_row.${c("role")}`, `v_row.${c("tenant")}`)});
  end if;`;

  const revertRole = provider
    ? ""
    : `
  -- Only a role that is still the granted one goes back; a later change wins.
  if exists (
    select 1 from ${m} m
    where m.${mt} = v_row.${c("tenant")} and m.${mu} = v_row.${c("user")}
      and ${roleNameOf(members, "m")} = v_row.${c("role")}
  ) then
    if v_row.${c("previousRole")} is null then
      delete from ${m} where ${mt} = v_row.${c("tenant")} and ${mu} = v_row.${c("user")};
    else
      update ${m} set ${mr} = ${roleValue(ctx, `v_row.${c("previousRole")}`, `v_row.${c("tenant")}`)}
      where ${mt} = v_row.${c("tenant")} and ${mu} = v_row.${c("user")};
    end if;
  end if;`;

  const recordColumnsDdl = (
    before: string,
    prefix: string,
    after = ",",
  ): string =>
    [
      `${c("target")} text not null default 'role' check (${c("target")} in ('role', 'record'))`,
      `${c("subjectType")} text check (length(${c("subjectType")}) between 1 and 200)`,
      `${c("subjectId")} text check (length(${c("subjectId")}) between 1 and 200)`,
      `${c("action")} text check (length(${c("action")}) between 1 and 200)`,
      `${c("emergency")} boolean not null default false`,
      `${c("member")} uuid`,
      `${c("reviewVerdict")} text check (${c("reviewVerdict")} in ('justified', 'unjustified'))`,
      `${c("reviewNote")} text check (length(${c("reviewNote")}) <= 2000)`,
      `${c("reviewedBy")} uuid`,
      `${c("reviewedAt")} timestamptz`,
    ]
      .map((column) => `${before}${prefix}${column}${after}`)
      .join("");

  const membership = (tenant: string): string =>
    `exists (select 1 from ${m} m where m.${mt} = ${tenant} and m.${mu} = auth.uid())`;

  const kit = {
    requests,
    c,
    json,
    record,
    reasonOf,
    hasReason,
    policy,
    max,
    approvals,
    membership,
    status,
    read,
  };

  const grantBranch = records
    ? `
  if v_row.${c("target")} = 'record' then
    v_ends := now() + v_row.${c("duration")};${grantRecordSql(ctx, kit)}
    update ${requests} r
    set ${c("grantedAt")} = now(), ${c("expiresAt")} = v_ends, ${c("member")} = v_member
    where r.${c("id")} = v_row.${c("id")}
    returning * into v_row;
    if not v_row.${c("emergency")} then
      ${record("access_request.approved", "v_row")}
    end if;
    ${ctx.hook("after_access_grant", [["uuid", `v_row.${c("id")}`]])}
    return;
  end if;`
    : "";

  const endBranch = (revert: string): string =>
    records
      ? `
  if v_row.${c("target")} = 'record' then${endRecordSql(ctx, kit)}
  else${revert.replaceAll("\n", "\n  ")}
  end if;`
      : revert;

  const expireBranch = records
    ? `
    if v_row.${c("target")} = 'role' then${revertRole.replaceAll("\n", "\n    ")}
    end if;`
    : revertRole;

  const tables = ctx.manages
    ? `create table if not exists ${requests} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("user")} uuid not null,
  ${c("role")} text${records ? "" : " not null"} check (length(${c("role")}) between 1 and 200),${records ? recordColumnsDdl("\n  ", "") : ""}
  ${c("previousRole")} text,
${hasReason ? `  ${c("reason")} text check (${c("reason")} is null or length(${c("reason")}) <= 2000),\n` : ""}  ${c("duration")} interval check (${c("duration")} is null or ${c("duration")} > interval '0'),
  ${c("approval")} uuid references ${ar} (${a("id")}) on delete cascade,
  ${c("grantedAt")} timestamptz,
  ${c("expiresAt")} timestamptz,
  ${c("endedAt")} timestamptz,
  ${c("createdAt")} timestamptz not null default now()
);
create index if not exists ${sqlIdent(`${ctx.tableName("requests").name}_tenant_idx`)} on ${requests} (${c("tenant")}, ${c("createdAt")} desc, ${c("id")} desc);
create index if not exists ${sqlIdent(`${ctx.tableName("requests").name}_approval_idx`)} on ${requests} (${c("approval")}) where ${c("approval")} is not null;
create index if not exists ${sqlIdent(`${ctx.tableName("requests").name}_expiry_idx`)} on ${requests} (${c("expiresAt")}) where ${c("grantedAt")} is not null and ${c("endedAt")} is null;
${
  records
    ? `alter table ${requests} alter column ${c("role")} drop not null;${recordColumnsDdl("\n", `alter table ${requests} add column if not exists `, ";")}
create index if not exists ${sqlIdent(`${ctx.tableName("requests").name}_subject_idx`)} on ${requests} (${c("subjectType")}, ${c("subjectId")}, ${c("user")}) where ${c("subjectType")} is not null;
create index if not exists ${sqlIdent(`${ctx.tableName("requests").name}_emergency_idx`)} on ${requests} (${c("tenant")}, ${c("createdAt")} desc, ${c("id")} desc) where ${c("emergency")};
`
    : ""
}${lockTable(requests, { read: true })}
${renderPolicy(makePolicy({ table: requests, name: ctx.naming.rename("access_requests_read"), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(c("tenant"), read)} or ${c("user")} = (select auth.uid())` }), { target: requests })}
`
    : "";

  return `${schemaPreamble(ctx)}
${tables}
-- Asks for a role in an organization. Approvers come from options.policy;
-- the final approval calls grant_access_request.
${extraFieldsArg(extras).drop(fn("request_access"), `${ctx.idType}, text, text, interval`)}
create or replace function ${fn("request_access")}(tenant ${ctx.idType}, role text, reason text default null, duration interval default null${extraFieldsArg(extras).param})
returns jsonb
language plpgsql
security definer
set search_path = ''
set intervalstyle = 'iso_8601'
as $$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_current text;
  v_duration interval;
  v_row ${requests}%rowtype;
  v_approval jsonb;
begin
  if v_me is null then
    ${fail("ACCESS_SIGN_IN", "sign in to request access")}
  end if;
  ${branchOnFound(
    `select ${roleNameOf(members, "m")} into v_current from ${m} m
  where m.${mt} = request_access.tenant and m.${mu} = v_me;`,
    join
      ? "null;"
      : fail("ACCESS_REQUEST_FORBIDDEN", "only members can request a role"),
    `  elsif not ${ctx.can("tenant", "request_access.tenant", create)} then
    ${fail("ACCESS_REQUEST_FORBIDDEN", "not allowed to request a role here")}
  end if;`,
  )}
  if ${roleCheck} then
    ${fail("ACCESS_ROLE_INVALID", "this role can't be requested", "22023")}
  end if;
  if v_current = request_access.role then
    ${fail("ACCESS_ROLE_HELD", "you already hold this role", "22023")}
  end if;
  if v_current = 'owner' then
    ${fail("ACCESS_ROLE_INVALID", "an owner can't request another role", "22023")}
  end if;${durationCheck}
  if v_duration is not null and v_duration <= interval '0' then
    ${fail("ACCESS_DURATION_INVALID", "duration must be positive", "22023")}
  end if;
  perform pg_advisory_xact_lock(hashtextextended('access_request:' || request_access.tenant::text || ':' || v_me::text, 0));
  if exists (
    select 1 from ${requests} r join ${ar} x on x.${a("id")} = r.${c("approval")}
    where r.${c("tenant")} = request_access.tenant and r.${c("user")} = v_me and x.${a("status")} = 'pending'${records ? ` and r.${c("target")} = 'role'` : ""}
  ) then
    ${fail("ACCESS_REQUEST_PENDING", "you already have a pending access request here", "23505")}
  end if;
  ${ctx.hook("before_access_request", [
    [ctx.idType, "request_access.tenant"],
    ["text", "request_access.role"],
  ])}
  insert into ${requests} (${c("tenant")}, ${c("user")}, ${c("role")}, ${hasReason ? `${c("reason")}, ` : ""}${c("duration")})
  values (request_access.tenant, v_me, request_access.role, ${hasReason ? "request_access.reason, " : ""}v_duration)
  returning * into v_row;${writeExtraColumns(requests, extras, "request_access.fields", `x.${c("id")} = v_row.${c("id")}`, "v_row")}
  v_approval := ${approvals.fn("open_approval")}(
    request_access.tenant, ${sqlString(ACCESS_REQUEST_SUBJECT)}, v_row.${c("id")}::text, 'grant',
    ${sqlString(policy)}::jsonb, request_access.reason,
    jsonb_build_object('role', request_access.role, 'userId', v_me, 'duration', v_duration::text)
  );
  update ${requests} r set ${c("approval")} = (v_approval ->> 'id')::uuid
  where r.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${record("access_request.requested", "v_row")}
  ${ctx.hook("after_access_request", [["uuid", `v_row.${c("id")}`]])}
  return ${json("v_row", "'pending'")};
end;
$$;
${userGrant(`${fn("request_access")}(${ctx.idType}, text, text, interval${extraFieldsArg(extras).type})`)}

-- Grants the role once the approval is final. Approvals calls it; it
-- isn't granted to anyone.
create or replace function ${fn("grant_access_request")}(request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${requests}%rowtype;
  v_previous text;${records ? "\n  v_ends timestamptz;\n  v_member uuid;" : ""}
begin
  select * into v_row from ${requests} r where r.${c("id")} = grant_access_request.request_id for update;
  if not found or v_row.${c("grantedAt")} is not null then
    return;
  end if;
  ${ctx.hook("before_access_grant", [["uuid", `v_row.${c("id")}`]])}${grantBranch}${grantRole}
  update ${requests} r
  set ${c("previousRole")} = v_previous,
      ${c("grantedAt")} = now(),
      ${c("expiresAt")} = case when v_row.${c("duration")} is null then null else now() + v_row.${c("duration")} end
  where r.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${record("access_request.approved", "v_row")}
  ${ctx.hook("after_access_grant", [["uuid", `v_row.${c("id")}`]])}
end;
$$;
revoke execute on function ${fn("grant_access_request")}(uuid) from public, anon, authenticated;

-- Ends a granted role early: a manager, or the holder giving it up.
create or replace function ${fn("end_access")}(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
set intervalstyle = 'iso_8601'
as $$
declare
  v_row ${requests}%rowtype;
begin
  ${loadRecordUnguarded(`select * into v_row from ${requests} r where r.${c("id")} = end_access.request_id for update;`, fail("ACCESS_REQUEST_NOT_FOUND", "access request not found", "P0002"), "guard in function")}
  -- A request the caller can't read answers as missing (access_requests_read).
  if not (${SERVICE_CALLER} or coalesce(v_row.${c("user")} = auth.uid(), false) or ${ctx.can("tenant", `v_row.${c("tenant")}`, read)}) then
    ${fail("ACCESS_REQUEST_NOT_FOUND", "access request not found", "P0002")}
  end if;
  if not (${SERVICE_CALLER} or coalesce(v_row.${c("user")} = auth.uid(), false) or ${ctx.can("tenant", `v_row.${c("tenant")}`, manage)}) then
    ${fail("ACCESS_REQUEST_FORBIDDEN", "not allowed to end this access")}
  end if;
  if v_row.${c("grantedAt")} is null or v_row.${c("endedAt")} is not null then
    ${fail("ACCESS_NOT_GRANTED", "this access isn't active", "22023")}
  end if;${endBranch(revertRole)}
  update ${requests} r set ${c("endedAt")} = now() where r.${c("id")} = v_row.${c("id")} returning * into v_row;
  ${record("access_request.ended", "v_row", ", 'reason', 'revoked'")}
  return ${json("v_row", "'ended'")};
end;
$$;
${userGrant(`${fn("end_access")}(uuid)`)}

-- Ends grants past their expiry. Schedule it with pg_cron or the jobs drain.
create or replace function ${fn("expire_access_grants")}(max_grants integer default 200)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${requests}%rowtype;
  v_count integer := 0;
begin
  for v_row in
    select * from ${requests} r
    where r.${c("grantedAt")} is not null and r.${c("endedAt")} is null and r.${c("expiresAt")} <= now()
    order by r.${c("expiresAt")}
    limit greatest(coalesce(expire_access_grants.max_grants, 200), 1)
    for update skip locked
  loop${expireBranch}
    update ${requests} r set ${c("endedAt")} = now() where r.${c("id")} = v_row.${c("id")} returning * into v_row;
    ${record("access_request.ended", "v_row", ", 'reason', 'expired'")}
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
${serviceGrant(`${fn("expire_access_grants")}(integer)`)}

create or replace function ${fn("get_access_request")}(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
set intervalstyle = 'iso_8601'
as $$
declare
  v_row ${requests}%rowtype;
  v_approval ${ar}%rowtype;
begin
  select * into v_row from ${requests} r where r.${c("id")} = get_access_request.request_id;
  if not found or not (${SERVICE_CALLER} or coalesce(v_row.${c("user")} = auth.uid(), false) or ${ctx.can("tenant", `v_row.${c("tenant")}`, read)}) then
    ${fail("ACCESS_REQUEST_NOT_FOUND", "access request not found", "P0002")}
  end if;
  select * into v_approval from ${ar} x where x.${a("id")} = v_row.${c("approval")};
  return ${json("v_row", status("v_row", "v_approval"))};
end;
$$;
${userGrant(`${fn("get_access_request")}(uuid)`)}

-- Newest first. Readers of the organization see every request; others see
-- their own. filters is { status, mine, role, before, sort, direction, facet,
-- count, limit, after, paged, total, totalCap } (ADR 0749); status and
-- role take a value or a list, mine takes true, and before is a timestamp that
-- keeps older requests.
create or replace function ${fn("list_access_requests")}(tenant ${ctx.idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
set intervalstyle = 'iso_8601'
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_access_requests.filters, '{}'::jsonb);
  ${listDeclare(list)}
begin
  ${listBody(list)}
end;
$$;
${userGrant(`${fn("list_access_requests")}(${ctx.idType}, jsonb)`)}
${records ? recordAccessSql(ctx, kit) : ""}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("requests", REQUEST_KEYS),
  ).contract;

  return [
    {
      name: "request_access",
      args: ["{id}", "text", "text", "interval", ...extra],
      returns: "jsonb",
    },
    { name: "end_access", args: ["uuid"], returns: "jsonb" },
    { name: "get_access_request", args: ["uuid"], returns: "jsonb" },
    ...(recordsEnabled(ctx)
      ? [
          {
            name: "request_record_access",
            args: ["text", "text", "text", "text", "interval"],
            returns: "jsonb",
          },
          {
            name: "open_emergency_access",
            args: ["text", "text", "text"],
            returns: "jsonb",
          },
          {
            name: "review_emergency_access",
            args: ["uuid", "text", "text"],
            returns: "jsonb",
          },
          {
            name: "list_record_access_requests",
            args: ["text", "text", "text", "integer"],
            returns: "jsonb",
          },
        ]
      : []),
  ];
}

const CONTRIBUTES: BlockContributes = {
  approvals: (own) => [
    {
      subject: ACCESS_REQUEST_SUBJECT,
      access: "declared",
      approve: ({ subjectId }) =>
        `perform ${own.fn("grant_access_request")}(${subjectId}::uuid);`,
    },
  ],
};

export const ACCESS_REQUESTS: BlockSqlDefinition = {
  contributes: CONTRIBUTES,
  name: "access-requests",
  scopes: ["tenant"],
  title: "Access requests",
  description:
    "Members ask for a role or for access to one record, for a set time if they like. The request goes through approvals; the final approval grants it, and the grant ends early on request or when it expires. Emergency access opens a record at once and waits for a review.",
  requires: ["memberships", "permissions", "approvals"],
  integrates: ["outbox", "audit", "subjects", "notifications"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
  unusedPermissions: (ctx) =>
    recordsEnabled(ctx) ? [] : ["emergency", "review"],
  permissionKeys: (ctx) =>
    ctx.option("policy") === undefined
      ? [
          {
            action: "approve",
            key: ctx.permissionKey("approve", "members.update_role"),
            scope: "tenant",
            setting: "blocks.access-requests.permissions.approve",
          },
        ]
      : [],
};
