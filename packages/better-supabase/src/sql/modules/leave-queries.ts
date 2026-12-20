import type { BlockSqlContext } from "../context.ts";
import type { RecordOwner } from "./record-owner.ts";

import { sqlFunction } from "../builders.ts";
import {
  filterAny,
  filterFirst,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { fail, pageSize, SERVICE_CALLER } from "../shared.ts";
import {
  leaveConfidential,
  leaveConfidentialFilter,
  leaveConfidentialReader,
} from "./leave-owner.ts";

export interface LeaveQueriesOptions {
  readonly ctx: BlockSqlContext;
  readonly owner: RecordOwner;
  readonly types: string;
  readonly requests: string;
  readonly ty: (column: string) => string;
  readonly q: (column: string) => string;
  readonly fn: (name: string) => string;
  readonly request: string;
  readonly read: string;
  readonly idType: string;
  readonly listBase: string;
  readonly approvalVar: string;
  readonly approvalRow: string;
  readonly loadApproval: string;
  readonly joinApproval: (alias: string, approval: string) => string;
  readonly status: (row: string, approval: string) => string;
  readonly requestJson: (
    row: string,
    approval: string,
    statusExpr?: string,
  ) => string;
  readonly mineRow: (row: string) => string;
  readonly noteReader: (row: string) => string;
  readonly forbidden: (message: string) => string;
  readonly invalid: (message: string) => string;
}

/** Emits `list_leave_requests`, `page_leave_requests` and `get_leave_request`. */
export function leaveQueryFunctionsSql(options: LeaveQueriesOptions): {
  readonly listSql: string;
  readonly pageSql: string;
} {
  const {
    ctx,
    owner,
    types,
    requests,
    ty,
    q,
    fn,
    request,
    read,
    idType,
    listBase,
    approvalVar,
    approvalRow,
    loadApproval,
    joinApproval,
    status,
    requestJson,
    mineRow,
    noteReader,
    forbidden,
    invalid,
  } = options;

  const startKeys = [
    { expr: `x.${q("startsOn")}`, dir: "asc", type: "date" },
    { expr: `x.${q("createdAt")}`, dir: "asc", type: "timestamptz" },
    { expr: `x.${q("id")}`, dir: "asc", type: "uuid" },
  ] as const;

  const pageList = {
    name: "page_leave_requests",
    from: `(select r.*, ${status("r", "p")} as leave_status from ${requests} r${joinApproval("r", "p")})`,
    alias: "x",
    where: [
      `x.${q("tenant")} = page_leave_requests.tenant`,
      owner.employee
        ? `(v_everyone or x.${q("employee")} = v_owner)`
        : `(case when v_everyone then true when v_user_arg is not null then x.${q("user")} = v_user_arg else x.${q("user")} = auth.uid() end)`,
      filterAny("status", "x.leave_status"),
      filterAny("typeId", `x.${q("type")}::text`),
      `(v_from is null or x.${q("endsOn")} >= v_from)`,
      `(v_to is null or x.${q("startsOn")} <= v_to)`,
      `(v_search is null${ctx.has("requests", "note") ? ` or (x.${q("note")} ilike v_search and ${noteReader("x")})` : ""} or exists (select 1 from ${types} st where st.${ty("id")} = better_supabase.try_column_type(x.${q("type")}::text, (null::${types}).${ty("id")}) and st.${ty("name")} ilike v_search))`,
      ...(leaveConfidential(ctx)
        ? [
            `(v_confidential or ${owner.employee ? `${ctx.fn("leave_is_mine")}(x.${q("tenant")}, x.${q("employee")})` : `x.${q("user")} = auth.uid()`} or not exists (select 1 from ${types} lc where lc.${ty("id")} = better_supabase.try_column_type(x.${q("type")}::text, (null::${types}).${ty("id")}) and lc.${ctx.col("types", "confidential")}))`,
          ]
        : []),
    ],
    keys: startKeys,
    sorts: {
      startsOn: startKeys,
      endsOn: [
        { expr: `x.${q("endsOn")}`, dir: "desc", type: "date" },
        { expr: `x.${q("id")}`, dir: "asc", type: "uuid" },
      ],
      createdAt: [
        { expr: `x.${q("createdAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${q("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: { status: "x.leave_status", typeId: `x.${q("type")}::text` },
    rowJson: requestJson("x", "p", "x.leave_status"),
    defaultLimit: 100,
    maxLimit: 500,
    invalid,
  } as const;

  const pageFunction = sqlFunction({
    comment: `-- The requests that overlap a date range as a keyset page, soonest first (ADR
-- 1077): the caller's, or everyone's with the read permission. filters is
-- { everyone, userId, employeeId, from, to (dates), status, typeId (each a value
-- or a list), search (note, type name), sort (startsOn, endsOn, createdAt),
-- direction, facet, count, limit, after, paged, total, totalCap }.`,
    name: fn("page_leave_requests"),
    args: `tenant ${idType}, filters jsonb default '{}'`,
    returns: "jsonb",
    language: "plpgsql",
    volatility: "stable",
    security: "definer",
    body: `#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_leave_requests.filters, '{}'::jsonb);
  v_reader boolean := ${SERVICE_CALLER} or ${ctx.can("tenant", "page_leave_requests.tenant", read)};${
    leaveConfidential(ctx)
      ? `
  v_confidential boolean := ${leaveConfidentialReader(ctx, "page_leave_requests.tenant")};`
      : ""
  }
  v_everyone boolean := coalesce(${filterFirst("everyone")}::boolean, false);
  v_user_arg uuid := ${filterFirst("userId")}::uuid;
  v_employee_arg uuid := ${filterFirst("employeeId")}::uuid;
  v_from date := ${filterFirst("from")}::date;
  v_to date := ${filterFirst("to")}::date;
  v_search text := ${searchPattern()};${owner.declare}
  ${listDeclare(pageList)}
begin
${
  owner.employee
    ? `  ${owner.resolve("page_leave_requests.tenant", "v_user_arg", "v_employee_arg")}
  if not v_reader and (v_everyone
    or not ((coalesce(v_user = auth.uid(), false) and ${ctx.can("tenant", "page_leave_requests.tenant", request)}) or ${owner.manages("page_leave_requests.tenant", "v_owner")})) then
    ${forbidden("not allowed to read this employee's leave")}
  end if;`
    : `  if not (v_reader or ${ctx.can("tenant", "page_leave_requests.tenant", request)}) then
    ${forbidden("not allowed to list leave requests")}
  end if;
  if not v_reader and (v_everyone or (v_user_arg is not null and v_user_arg is distinct from auth.uid())) then
    ${forbidden("not allowed to read another member's leave")}
  end if;`
}
  ${listBody(pageList)}
end;`,
    access: {
      kind: "user",
      signature: `${fn("page_leave_requests")}(${idType}, jsonb)`,
    },
  });

  const getFunction = sqlFunction({
    comment: `-- One request by id, when the caller may read it: their own, or any with the
-- read permission. It reads the table as its owner, so an app that revokes
-- the note column from authenticated still gets it here.`,
    name: fn("get_leave_request"),
    args: "request_id uuid",
    returns: "jsonb",
    language: "plpgsql",
    volatility: "stable",
    security: "definer",
    body: `#variable_conflict use_column
declare
  v_row ${requests}%rowtype;${approvalVar}
begin
  select * into v_row from ${requests} x where x.${q("id")} = get_leave_request.request_id;
  if not found or not (${SERVICE_CALLER} or coalesce(${mineRow("v_row")}, false) or (${ctx.can("tenant", `v_row.${q("tenant")}`, read)}${leaveConfidentialFilter(ctx, `v_row.${q("type")}`, leaveConfidentialReader(ctx, `v_row.${q("tenant")}`))})) then
    ${fail("LEAVE_REQUEST_NOT_FOUND", "leave request not found", "P0002")}
  end if;${loadApproval}
  return ${requestJson("v_row", approvalRow)};
end;`,
    access: { kind: "user", signature: `${fn("get_leave_request")}(uuid)` },
  });

  const listSql = sqlFunction({
    comment: `-- Requests that overlap a date range, earliest first: the caller's, or
-- everyone's with the read permission.`,
    drops: owner.employee
      ? [`drop function if exists ${fn("list_leave_requests")}(${listBase});`]
      : [],
    name: fn("list_leave_requests"),
    args: `tenant ${idType}, user_id uuid default null, status text default null, starts date default null, ends date default null, everyone boolean default false, page_size integer default 100${owner.employee ? ", employee_id uuid default null" : ""}`,
    returns: "jsonb",
    language: "plpgsql",
    volatility: "stable",
    security: "definer",
    body: `#variable_conflict use_column
declare
  v_reader boolean := ${SERVICE_CALLER} or ${ctx.can("tenant", "list_leave_requests.tenant", read)};${
    leaveConfidential(ctx)
      ? `
  v_confidential boolean := ${leaveConfidentialReader(ctx, "list_leave_requests.tenant")};`
      : ""
  }
  v_rows jsonb;${owner.declare}
begin
${
  owner.employee
    ? `  ${owner.resolve("list_leave_requests.tenant", "list_leave_requests.user_id", "list_leave_requests.employee_id")}
  if not v_reader and (coalesce(list_leave_requests.everyone, false)
    or not ((coalesce(v_user = auth.uid(), false) and ${ctx.can("tenant", "list_leave_requests.tenant", request)}) or ${owner.manages("list_leave_requests.tenant", "v_owner")})) then
    ${forbidden("not allowed to read this employee's leave")}
  end if;`
    : `  if not (v_reader or ${ctx.can("tenant", "list_leave_requests.tenant", request)}) then
    ${forbidden("not allowed to list leave requests")}
  end if;
  if not v_reader and (coalesce(list_leave_requests.everyone, false) or (list_leave_requests.user_id is not null and list_leave_requests.user_id is distinct from auth.uid())) then
    ${forbidden("not allowed to read another member's leave")}
  end if;`
}
  select coalesce(jsonb_agg(z.item order by z.starts, z.created), '[]'::jsonb) into v_rows
  from (
    select ${requestJson("r", "p")} as item, r.${q("startsOn")} as starts, r.${q("createdAt")} as created
    from ${requests} r${joinApproval("r", "p")}
    where r.${q("tenant")} = list_leave_requests.tenant
      and ${
        owner.employee
          ? `(coalesce(list_leave_requests.everyone, false) or r.${q("employee")} = v_owner)`
          : `(case
        when coalesce(list_leave_requests.everyone, false) then true
        when list_leave_requests.user_id is not null then r.${q("user")} = list_leave_requests.user_id
        else r.${q("user")} = auth.uid()
      end)`
      }
      and (list_leave_requests.status is null or ${status("r", "p")} = list_leave_requests.status)${leaveConfidentialFilter(ctx, `r.${q("type")}`, `(v_confidential or ${owner.employee ? `${ctx.fn("leave_is_mine")}(r.${q("tenant")}, r.${q("employee")})` : `r.${q("user")} = auth.uid()`})`)}
      and (list_leave_requests.starts is null or r.${q("endsOn")} >= list_leave_requests.starts)
      and (list_leave_requests.ends is null or r.${q("startsOn")} <= list_leave_requests.ends)
    order by r.${q("startsOn")}, r.${q("createdAt")}
    limit ${pageSize("list_leave_requests.page_size", 100, 500)}
  ) z;
  return v_rows;
end;`,
    access: {
      kind: "user",
      signature: `${fn("list_leave_requests")}(${listBase}${owner.employee ? ", uuid" : ""})`,
    },
  });

  return { listSql, pageSql: `\n${pageFunction}\n\n${getFunction}\n` };
}
