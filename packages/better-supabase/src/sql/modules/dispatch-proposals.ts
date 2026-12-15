import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { list } from "./dispatch-tables.ts";
import { lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The states of a route proposal. */
export const ROUTE_PROPOSAL_STATUSES = [
  "proposed",
  "approved",
  "rejected",
  "superseded",
] as const;

/**
 * Route proposals: an optimizer's plan for a day, held for a planner. The
 * routes (`technicianId`, `optimizer`, `stops`) and the work orders it could
 * not place (`unassigned`, each with a `reason`) are stored as sent. Nothing on
 * the board changes until a planner approves; approving saves every route and
 * marks it ordered by hand, so a later re-plan leaves it alone.
 */
export function proposalSql(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const proposals = ctx.table("routeProposals");
  const routes = ctx.table("routes");
  const p = (column: string): string => ctx.col("routeProposals", column);
  const r = (column: string): string => ctx.col("routes", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const keys = moduleOperations("dispatch");
  const read = ctx.permission("read", keys.read);
  const manage = ctx.permission("manage", keys.manage);

  const allowed = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const index = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("routeProposals").name}_${suffix}`);

  const json = (row: string): string => `jsonb_build_object(
    'id', ${row}.${p("id")}, 'organizationId', ${row}.${p("tenant")}::text, 'routeDate', ${row}.${p("routeDate")},
    'status', ${row}.${p("status")}, 'routes', ${row}.${p("routes")}, 'unassigned', ${row}.${p("unassigned")},
    'optimizer', ${row}.${p("optimizer")}, 'createdBy', ${row}.${p("createdBy")}, 'createdAt', ${row}.${p("createdAt")},
    'decidedBy', ${row}.${p("decidedBy")}, 'decidedAt', ${row}.${p("decidedAt")}, 'decisionNote', ${row}.${p("decisionNote")})`;

  const invalid = (message: string): string =>
    fail("DISPATCH_ROUTE_INVALID", message, "22023");

  // Checks that routes is a list of { technicianId, stops: [{ id, ... }] } and
  // unassigned a list of { workOrderId, reason }.
  const proposalChecks = (routesArg: string, unassignedArg: string): string => `
  if jsonb_typeof(${routesArg}) is distinct from 'array' or jsonb_array_length(${routesArg}) > 200
      or jsonb_typeof(${unassignedArg}) is distinct from 'array' or jsonb_array_length(${unassignedArg}) > 1000 then
    ${invalid("routes and unassigned are lists: up to 200 routes and 1000 unassigned work orders")}
  end if;
  if exists (
    select 1 from jsonb_array_elements(${routesArg}) x(item)
    where jsonb_typeof(x.item) is distinct from 'object'
      or x.item ->> 'technicianId' !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      or jsonb_typeof(x.item -> 'stops') is distinct from 'array'
      or exists (
        select 1 from jsonb_array_elements(x.item -> 'stops') s(stop)
        where jsonb_typeof(s.stop) is distinct from 'object'
          or s.stop ->> 'id' !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      )
  ) then
    ${invalid("every route needs a technicianId and a list of stops with an id")}
  end if;
  if (select count(distinct x.item ->> 'technicianId') from jsonb_array_elements(${routesArg}) x(item)) <> jsonb_array_length(${routesArg}) then
    ${invalid("a day has one route per technician")}
  end if;
  if exists (
    select 1 from jsonb_array_elements(${unassignedArg}) x(item)
    where jsonb_typeof(x.item) is distinct from 'object'
      or x.item ->> 'workOrderId' !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      or char_length(coalesce(x.item ->> 'reason', '')) not between 1 and 100
  ) then
    ${invalid("every unassigned work order needs a workOrderId and a reason")}
  end if;`;

  return `
-- A route proposal for a day: what an optimizer planned, and the work orders
-- it left out, until a planner approves or rejects it.
create table if not exists ${proposals} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${idType} not null,
  ${p("routeDate")} date not null,
  ${p("status")} text not null default 'proposed' check (${p("status")} in (${list(ROUTE_PROPOSAL_STATUSES)})),
  ${p("routes")} jsonb not null default '[]'::jsonb check (jsonb_typeof(${p("routes")}) = 'array'),
  ${p("unassigned")} jsonb not null default '[]'::jsonb check (jsonb_typeof(${p("unassigned")}) = 'array'),
  ${p("optimizer")} text check (${p("optimizer")} is null or char_length(${p("optimizer")}) between 1 and 100),
  ${p("createdBy")} uuid,
  ${p("createdAt")} timestamptz not null default now(),
  ${p("decidedBy")} uuid,
  ${p("decidedAt")} timestamptz,
  ${p("decisionNote")} text check (${p("decisionNote")} is null or char_length(${p("decisionNote")}) <= 2000),
  check ((${p("status")} in ('approved', 'rejected')) = (${p("decidedAt")} is not null))
);
create index if not exists ${index("day_idx")} on ${proposals} (${p("tenant")}, ${p("routeDate")}, ${p("createdAt")} desc);
${lockModuleTable(ctx, "routeProposals", { read: true })}
drop policy if exists ${index("read")} on ${proposals};
${renderPolicy(makePolicy({ table: proposals, name: index("read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(p("tenant"), read) }), { target: proposals })}

-- Saves a proposal for a day. routes is a list of { technicianId, optimizer,
-- stops: [{ id, travelSeconds, travelMeters, arriveAt }] } with one route per
-- technician, and unassigned a list of { workOrderId, reason }. An earlier
-- proposal of the same day that is still open becomes superseded. Needs
-- dispatch.manage. Changes no route.
create or replace function ${fn("save_route_proposal")}(tenant ${idType}, route_date date, routes jsonb, unassigned jsonb default '[]', optimizer text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_routes jsonb := coalesce(save_route_proposal.routes, '[]'::jsonb);
  v_unassigned jsonb := coalesce(save_route_proposal.unassigned, '[]'::jsonb);
  v_row ${proposals};
begin
  if not ${allowed("save_route_proposal.tenant", manage)} then
    ${fail("DISPATCH_FORBIDDEN", "not allowed to propose routes")}
  end if;
  if save_route_proposal.route_date is null then
    ${invalid("a proposal is for a day")}
  end if;
${proposalChecks("v_routes", "v_unassigned")}
  update ${proposals} x set ${p("status")} = 'superseded'
  where x.${p("tenant")} = save_route_proposal.tenant and x.${p("routeDate")} = save_route_proposal.route_date and x.${p("status")} = 'proposed';
  begin
    insert into ${proposals} (${p("tenant")}, ${p("routeDate")}, ${p("routes")}, ${p("unassigned")}, ${p("optimizer")}, ${p("createdBy")})
    values (save_route_proposal.tenant, save_route_proposal.route_date, v_routes, v_unassigned, nullif(btrim(save_route_proposal.optimizer), ''), auth.uid())
    returning * into v_row;
  exception when check_violation then
    ${invalid("the optimizer name is 1 to 100 characters")}
  end;
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("save_route_proposal")}(${idType}, date, jsonb, jsonb, text)`)}

-- One proposal, or null when there is none the caller can read.
create or replace function ${fn("get_route_proposal")}(proposal_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${proposals};
begin
  select * into v_row from ${proposals} x where x.${p("id")} = get_route_proposal.proposal_id;
  if not found or not ${allowed(`v_row.${p("tenant")}`, read)} then
    return null;
  end if;
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("get_route_proposal")}(uuid)`)}

-- The proposals of an organization, newest first, at most 100. filters may
-- hold status and routeDate. Needs dispatch.read.
create or replace function ${fn("list_route_proposals")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_route_proposals.filters, '{}'::jsonb);
begin
  if not ${allowed("list_route_proposals.tenant", read)} then
    ${fail("DISPATCH_FORBIDDEN", "not allowed to read route proposals")}
  end if;
  begin
    return coalesce((
      select jsonb_agg(${json("t")} order by t.${p("createdAt")} desc, t.${p("id")})
      from (
        select * from ${proposals} x
        where x.${p("tenant")} = list_route_proposals.tenant
          and (v_filters ->> 'status' is null or x.${p("status")} = v_filters ->> 'status')
          and (v_filters ->> 'routeDate' is null or x.${p("routeDate")} = (v_filters ->> 'routeDate')::date)
        order by x.${p("createdAt")} desc, x.${p("id")}
        limit 100
      ) t
    ), '[]'::jsonb);
  exception when invalid_datetime_format or datetime_field_overflow then
    ${invalid("routeDate is a date, YYYY-MM-DD")}
  end;
end;
$$;
${userGrant(`${fn("list_route_proposals")}(${idType}, jsonb)`)}

-- A planner's decision on an open proposal. Rejecting keeps the board as it
-- is. Approving saves every route (with the travel and arrival of each stop)
-- and marks it ordered by hand, so a re-plan leaves it alone; routes may hold
-- the planner's edited list, which then replaces the proposed one. A route
-- fails the whole approval when a stop isn't a live work order of its
-- technician. Needs dispatch.manage.
create or replace function ${fn("decide_route_proposal")}(proposal_id uuid, approve boolean, note text default null, routes jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${proposals};
  v_routes jsonb;
  v_route jsonb;
begin
  select * into v_row from ${proposals} x where x.${p("id")} = decide_route_proposal.proposal_id for update;
  if not found or not ${allowed(`v_row.${p("tenant")}`, manage)} then
    ${fail("DISPATCH_NOT_FOUND", "route proposal not found", "P0002")}
  end if;
  if v_row.${p("status")} <> 'proposed' then
    ${fail("DISPATCH_PROPOSAL_DECIDED", "the proposal is no longer open", "55000")}
  end if;
  if approve is null then
    ${invalid("approve is true or false")}
  end if;
  if decide_route_proposal.approve then
    v_routes := coalesce(decide_route_proposal.routes, v_row.${p("routes")});
${proposalChecks("v_routes", "'[]'::jsonb")}
    for v_route in select item from jsonb_array_elements(v_routes) e(item) loop
      perform ${fn("optimize_dispatch_route")}(v_row.${p("tenant")}, (v_route ->> 'technicianId')::uuid, v_row.${p("routeDate")},
        v_route -> 'stops', coalesce(v_route ->> 'optimizer', v_row.${p("optimizer")}), false);
      update ${routes} rt set ${r("source")} = 'manual', ${r("updatedAt")} = now()
      where rt.${r("tenant")} = v_row.${p("tenant")} and rt.${r("technician")} = (v_route ->> 'technicianId')::uuid
        and rt.${r("routeDate")} = v_row.${p("routeDate")};
    end loop;
    update ${proposals} x set ${p("routes")} = v_routes where x.${p("id")} = v_row.${p("id")};
  end if;
  update ${proposals} x set
    ${p("status")} = case when decide_route_proposal.approve then 'approved' else 'rejected' end,
    ${p("decidedBy")} = auth.uid(), ${p("decidedAt")} = now(),
    ${p("decisionNote")} = nullif(btrim(decide_route_proposal.note), '')
  where x.${p("id")} = v_row.${p("id")}
  returning * into v_row;
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("decide_route_proposal")}(uuid, boolean, text, jsonb)`)}
`;
}
