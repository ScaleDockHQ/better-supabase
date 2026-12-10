import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlLayout } from "../module-types.ts";

import { sqlString } from "../../core/template.ts";
import { fail, SERVICE_CALLER, serviceGrant, userGrant } from "../shared.ts";
import { permissionHolders } from "./notifications-audience.ts";
import { roleValue } from "./organizations-roles.ts";

/** What `build` hands the policy test and the digest. */
export interface PolicyTestKit {
  readonly requests: string;
  readonly decisions: string;
  readonly c: (column: string) => string;
  readonly d: (column: string) => string;
  readonly has: (column: string) => boolean;
  /** The step column of a request row, or `0`. */
  readonly stepOf: (row: string) => string;
  /** The policy snapshot of a request row. */
  readonly policyOf: (row: string) => string;
  /** The users a request's snapshot excludes, as a jsonb expression. */
  readonly excluded: (row: string) => string;
  /** The quoted `approvals.manage` permission. */
  readonly manage: string;
  /** The quoted `approvals.read` permission. */
  readonly read: string;
  /** The user id of the requester's manager as an expression, when known. */
  readonly manager:
    | ((requester: string, tenant: string, employee: string) => string)
    | undefined;
  /** Users in a team, as a query on `team`, or `undefined` without teams. */
  readonly teamUsers: ((team: string) => string) | undefined;
  /** Whether the app's decisions table can hold a delegation. */
  readonly delegation: boolean;
  readonly notify: boolean;
}

/** The finding kinds `approvals_policy_test` reports. */
export const POLICY_FINDING_KINDS = [
  "no_eligible_approver",
  "approver_not_member",
  "approver_lacks_permission",
  "limit_inversion",
  "delegation_cycle",
  "expired_delegation",
] as const;

/**
 * `approval_step_users`: the users a step's approvers object names in a tenant,
 * as a set: listed users, members with the role, team members, holders of the
 * permission and the requester's manager. A `decider` is decided by the block
 * that files the request and is not listed here.
 */
export function stepUsersSql(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
  kit: PolicyTestKit,
): string {
  const members = ctx.of("memberships");
  const mu = members.col("memberships", "user");
  const mt = members.col("memberships", "tenant");
  const mr = members.col("memberships", "role");
  const fn = ctx.fn("approval_step_users");

  const holders = permissionHolders(
    ctx,
    layout,
    "(approval_step_users.approvers ->> 'permission')",
    "approval_step_users.tenant",
  );

  const parts = [
    `select u::uuid from jsonb_array_elements_text(coalesce(approval_step_users.approvers -> 'users', '[]'::jsonb)) u`,
    `select m.${mu} from ${members.table("memberships")} m
    where m.${mt} = approval_step_users.tenant and approval_step_users.approvers ->> 'role' is not null
      and m.${mr} = ${roleValue(ctx, "approval_step_users.approvers ->> 'role'", "approval_step_users.tenant")}`,
    ...(kit.teamUsers === undefined
      ? []
      : [
          `select t.u from (${kit.teamUsers("approval_step_users.approvers ->> 'team'")}) t(u)
    where approval_step_users.approvers ->> 'team' is not null`,
        ]),
    ...(holders === undefined
      ? []
      : [
          `select h.u from (${holders}) h(u) where approval_step_users.approvers ->> 'permission' is not null`,
        ]),
    ...(kit.manager === undefined
      ? []
      : [
          `select ${kit.manager("approval_step_users.requester", "approval_step_users.tenant", "approval_step_users.manager_of")}
    where coalesce((approval_step_users.approvers ->> 'manager')::boolean, false)`,
        ]),
  ];

  return `
-- The users one step's approvers object names in a tenant, as a set. It is the
-- shared lookup of approvals_policy_test and the overdue digest; a decider is
-- decided by the block that files the request, so it lists nobody.
create or replace function ${fn}(tenant ${ctx.idType}, approvers jsonb, requester uuid default null, manager_of text default null)
returns setof uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return query
  select distinct s.u from (
    ${parts.join("\n    union\n    ")}
  ) s(u)
  where s.u is not null;
end;
$$;
revoke execute on function ${fn}(${ctx.idType}, jsonb, uuid, text) from public, anon, authenticated;
`;
}

/**
 * `approvals_policy_test`: a dry run of the policies for one subject type and
 * action (BS-I26). It never writes. For each probe it takes the effective
 * policy (the config floor plus the tenant policies whose conditions match the
 * probe's payload) and checks every step. Probes stand for amount bands, listed
 * from the lowest to the highest.
 */
export function policyTestSql(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
  kit: PolicyTestKit,
): string {
  const members = ctx.of("memberships");
  const mu = members.col("memberships", "user");
  const mt = members.col("memberships", "tenant");
  const fn = (name: string): string => ctx.fn(name);
  const { requests, decisions, c, d, has } = kit;

  const readHolders = permissionHolders(
    ctx,
    layout,
    kit.read,
    "approvals_policy_test.tenant",
  );

  const isMember = (user: string): string =>
    `exists (select 1 from ${members.table("memberships")} m where m.${mt} = approvals_policy_test.tenant and m.${mu} = ${user})`;

  const lacksRead =
    readHolders === undefined
      ? "false"
      : `u <> all (array(select h.u from (${readHolders}) h(u)))`;

  const current = kit.stepOf("r");

  const cycles = kit.delegation
    ? `
  for v_row in
    with recursive edges as (
      select x.${d("request")} as request, x.${d("approver")} as src, x.${d("delegateTo")} as dst
      from ${decisions} x
      join ${requests} r on r.${c("id")} = x.${d("request")}
      where r.${c("tenant")} = approvals_policy_test.tenant
        and r.${c("subjectType")} = approvals_policy_test.subject_type
        and r.${c("status")} = 'pending'
        and x.${d("decision")} = 'delegated'
        and x.${d("step")} = ${current}
    ), walk as (
      select e.request, e.src as origin, e.dst as cur, array[e.src, e.dst] as path from edges e
      union all
      select w.request, w.origin, e.dst, w.path || e.dst
      from walk w
      join edges e on e.request = w.request and e.src = w.cur
      where e.dst <> w.origin and e.dst <> all(w.path)
    )
    select distinct w.request from walk w
    join edges e on e.request = w.request and e.src = w.cur and e.dst = w.origin
  loop
    v_findings := v_findings || jsonb_build_object(
      'kind', 'delegation_cycle', 'requestId', v_row.request,
      'detail', 'a delegation on the current step leads back to the delegator');
  end loop;${
    has("expiresAt")
      ? `
  for v_row in
    select distinct x.${d("request")} as request, x.${d("delegateTo")} as delegate
    from ${decisions} x
    join ${requests} r on r.${c("id")} = x.${d("request")}
    where r.${c("tenant")} = approvals_policy_test.tenant
      and r.${c("subjectType")} = approvals_policy_test.subject_type
      and r.${c("status")} = 'pending'
      and r.${c("expiresAt")} <= now()
      and x.${d("decision")} = 'delegated'
      and x.${d("step")} = ${current}
  loop
    v_findings := v_findings || jsonb_build_object(
      'kind', 'expired_delegation', 'requestId', v_row.request, 'userId', v_row.delegate,
      'detail', 'the request is past its expiry and still waits on a delegate');
  end loop;`
      : ""
  }`
    : "";

  return `
-- Dry-runs the approval policies of a subject type and action for a tenant and
-- lists what would leave a request stuck or too easy to pass (BS-I26). probes is
-- a list of { label, payload } objects, lowest band first, for example the
-- payloads { "amount": 500 } and { "amount": 20000 }; without it the empty
-- payload is tried. Findings are { kind, probe, step, slot, detail, ... }:
--   no_eligible_approver       a step nobody can decide, or its escalation
--   approver_not_member        a listed user who is not a member of the tenant
--   approver_lacks_permission  an approver who cannot read approvals
--   limit_inversion            a higher probe needs fewer steps than a lower one
--   delegation_cycle           pending delegations that lead back to the delegator
--   expired_delegation         an expired request that still waits on a delegate
-- A manager or decider step counts as satisfiable, as only the filed request
-- says who they are. Needs approvals.manage.
create or replace function ${fn("approvals_policy_test")}(tenant ${ctx.idType}, subject_type text, action text, probes jsonb default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_probes jsonb := coalesce(approvals_policy_test.probes, '[{"label": "default", "payload": {}}]'::jsonb);
  v_probe record;
  v_step record;
  v_slot record;
  v_policy jsonb;
  v_label text;
  v_users uuid[];
  v_open boolean;
  v_bad uuid[];
  v_most integer := 0;
  v_count integer;
  v_row record;
  v_findings jsonb := '[]'::jsonb;
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "approvals_policy_test.tenant", kit.manage)}) then
    ${fail("APPROVAL_FORBIDDEN", "not allowed to test approval policies")}
  end if;
  if jsonb_typeof(v_probes) <> 'array' or jsonb_array_length(v_probes) > 50
    or exists (select 1 from jsonb_array_elements(v_probes) p where jsonb_typeof(p.value) <> 'object' or jsonb_typeof(coalesce(p.value -> 'payload', '{}'::jsonb)) <> 'object') then
    ${fail("APPROVAL_POLICY_TEST_INVALID", "probes must be a list of up to 50 { label, payload } objects", "22023")}
  end if;
  for v_probe in
    select p.value as probe, p.ordinality as idx from jsonb_array_elements(v_probes) with ordinality p
  loop
    v_label := coalesce(v_probe.probe ->> 'label', 'probe ' || v_probe.idx::text);
    v_policy := ${fn("approval_effective_policy")}(approvals_policy_test.tenant, approvals_policy_test.subject_type, approvals_policy_test.action, coalesce(v_probe.probe -> 'payload', '{}'::jsonb));
    if v_policy is null then
      continue;
    end if;
    v_count := jsonb_array_length(coalesce(v_policy -> 'steps', '[]'::jsonb));
    if v_count < v_most then
      v_findings := v_findings || jsonb_build_object(
        'kind', 'limit_inversion', 'probe', v_label,
        'detail', 'this band needs ' || v_count::text || ' step(s) while a lower band needs ' || v_most::text);
    end if;
    v_most := greatest(v_most, v_count);
    for v_step in
      select s.value as step, s.ordinality - 1 as idx
      from jsonb_array_elements(coalesce(v_policy -> 'steps', '[]'::jsonb)) with ordinality s
    loop
      for v_slot in
        select a.slot, a.who from (values ('approvers', v_step.step -> 'approvers'), ('escalateTo', v_step.step -> 'escalateTo')) a(slot, who)
        where a.who is not null and jsonb_typeof(a.who) = 'object'
      loop
        v_users := array(select ${fn("approval_step_users")}(approvals_policy_test.tenant, v_slot.who));
        v_open := coalesce((v_slot.who ->> 'manager')::boolean, false) or coalesce((v_slot.who ->> 'decider')::boolean, false);
        if cardinality(v_users) = 0 and not v_open then
          v_findings := v_findings || jsonb_build_object(
            'kind', 'no_eligible_approver', 'probe', v_label, 'step', v_step.idx, 'slot', v_slot.slot,
            'detail', 'nobody can decide this step');
        end if;
        v_bad := array(
          select u::uuid from jsonb_array_elements_text(coalesce(v_slot.who -> 'users', '[]'::jsonb)) u
          where not ${isMember("u::uuid")}
        );
        if cardinality(v_bad) > 0 then
          v_findings := v_findings || jsonb_build_object(
            'kind', 'approver_not_member', 'probe', v_label, 'step', v_step.idx, 'slot', v_slot.slot,
            'userIds', to_jsonb(v_bad), 'detail', 'a listed approver is not a member of this organization');
        end if;
        v_bad := array(select u from unnest(v_users) u where ${lacksRead});
        if cardinality(v_bad) > 0 then
          v_findings := v_findings || jsonb_build_object(
            'kind', 'approver_lacks_permission', 'probe', v_label, 'step', v_step.idx, 'slot', v_slot.slot,
            'userIds', to_jsonb(v_bad), 'detail', 'an approver lacks ' || ${sqlString("approvals.read")} || ' and cannot open the request');
        end if;
      end loop;
    end loop;
  end loop;${cycles}
  return v_findings;
end;
$$;
${userGrant(`${fn("approvals_policy_test")}(${ctx.idType}, text, text, jsonb)`)}
`;
}

/**
 * The overdue digest (BS-I26): `approval_overdue_digest` lists, per approver,
 * the pending requests older than `after`, each request once;
 * `send_approval_digest` notifies each approver once a day with their list. A
 * delegate counts for the step they were delegated, and an approver who decided
 * the step is left out.
 */
export function digestSql(ctx: BlockSqlContext, kit: PolicyTestKit): string {
  const fn = (name: string): string => ctx.fn(name);
  const { requests, decisions, c, d, has } = kit;

  const approversOf = (row: string): string =>
    `(case when coalesce((${kit.policyOf(row)} -> 'steps' -> ${kit.stepOf(row)} ->> 'escalated')::boolean, false)
        then coalesce(${kit.policyOf(row)} -> 'steps' -> ${kit.stepOf(row)} -> 'escalateTo', ${kit.policyOf(row)} -> 'steps' -> ${kit.stepOf(row)} -> 'approvers')
        else ${kit.policyOf(row)} -> 'steps' -> ${kit.stepOf(row)} -> 'approvers' end)`;

  const delegates = kit.delegation
    ? `
      union
      select x.${d("delegateTo")} from ${decisions} x
      where x.${d("request")} = o.${c("id")} and x.${d("step")} = ${kit.stepOf("o")} and x.${d("decision")} = 'delegated'`
    : "";

  const pending = `select o.${c("id")} as id, o.${c("tenant")} as tenant, o.${c("subjectType")} as subject_type, o.${c("subjectId")} as subject_id,
      o.${c("action")} as action, o.${c("createdAt")} as created_at, a.u as approver
    from ${requests} o
    cross join lateral (
      select s.u from ${fn("approval_step_users")}(o.${c("tenant")}, ${approversOf("o")}, o.${c("requestedBy")}, ${has("policy") ? `${kit.policyOf("o")} ->> 'managerOf'` : "null"}) s(u)${delegates}
    ) a
    where o.${c("status")} = 'pending' and o.${c("tenant")} is not null${has("expiresAt") ? `\n      and (o.${c("expiresAt")} is null or o.${c("expiresAt")} > now())` : ""}
      and o.${c("createdAt")} <= now() - approval_overdue_digest.after
      and (a.u is distinct from o.${c("requestedBy")} or coalesce((${kit.policyOf("o")} ->> 'selfApproval')::boolean, false))
      and not (${kit.excluded("o")} ? a.u::text)
      and not exists (
        select 1 from ${decisions} x
        where x.${d("request")} = o.${c("id")} and x.${d("step")} = ${kit.stepOf("o")} and x.${d("approver")} = a.u
      )`;

  const notify = kit.notify
    ? `
  for v_row in
    select r.tenant, r.approver, count(*) as total, jsonb_agg(r.id order by r.created_at) as ids
    from (${pending.replace("approval_overdue_digest.after", "send_approval_digest.after")}) r
    group by r.tenant, r.approver
    limit greatest(coalesce(send_approval_digest.max_requests, 500), 1)
  loop
    v_note := jsonb_build_object(
      'type', 'approval.digest',
      'tenant', v_row.tenant,
      'actor', null,
      'summary', v_row.total::text || ' approval(s) waiting for you',
      'recipients', jsonb_build_array(v_row.approver),
      'permission', null,
      'exclude', '[]'::jsonb,
      'include_actor', true,
      'key', 'approval.digest:' || v_row.approver::text || ':' || v_row.tenant::text || ':' || current_date::text,
      'data', jsonb_build_object('count', v_row.total, 'requestIds', v_row.ids)
    );
    ${ctx.notify("v_note", { indent: "    " })}
    v_count := v_count + 1;
  end loop;`
    : "";

  return `
-- The overdue approvals per approver: pending requests older than after (a day
-- by default), each listed once for each approver who can decide the current
-- step, delegates included. Run by the service role; send_approval_digest sends it.
create or replace function ${fn("approval_overdue_digest")}(after interval default interval '1 day', max_requests integer default 500)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'organizationId', g.tenant,
      'approverId', g.approver,
      'requests', g.items
    ) order by g.tenant, g.approver), '[]'::jsonb)
    from (
      select r.tenant, r.approver, jsonb_agg(jsonb_build_object(
        'id', r.id, 'subjectType', r.subject_type, 'subjectId', r.subject_id, 'action', r.action, 'pendingSince', r.created_at
      ) order by r.created_at, r.id) as items
      from (select distinct * from (${pending}) p order by p.created_at limit greatest(coalesce(approval_overdue_digest.max_requests, 500), 1)) r
      group by r.tenant, r.approver
    ) g
  );
end;
$$;
${serviceGrant(`${fn("approval_overdue_digest")}(interval, integer)`)}

-- Notifies each approver once a day with how many approvals wait on them. Run it
-- nightly with the housekeeping jobs. Returns the approvers notified.
create or replace function ${fn("send_approval_digest")}(after interval default interval '1 day', max_requests integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_note jsonb;
  v_claims text;
  v_count integer := 0;
begin${notify}
  return v_count;
end;
$$;
${serviceGrant(`${fn("send_approval_digest")}(interval, integer)`)}
`;
}

/** The contract entries of the policy test. */
export const policyTestContract = [
  {
    name: "approvals_policy_test",
    args: ["{id}", "text", "text", "jsonb"],
    returns: "jsonb",
  },
] as const;
