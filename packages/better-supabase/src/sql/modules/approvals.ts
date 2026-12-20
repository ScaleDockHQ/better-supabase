import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type {
  ApprovalContribution,
  ApprovalRequestSql,
  BlockContributes,
} from "../contributions.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";
import type { ApprovalSqlKit } from "./approvals-steps.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { uniqueContributions } from "../contributions.ts";
import {
  filterAny,
  filterFlag,
  listBody,
  listDeclare,
} from "../list-template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  loadRecord,
  loadRecordUnguarded,
  recordGuard,
  requireTouched,
} from "../record-guard.ts";
import {
  activeMembership,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  membershipSuspended,
  pageSize,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  triggerGrant,
  userGrant,
} from "../shared.ts";
import {
  subjectCascades,
  subjectReadable,
  subjectsOption,
} from "../subjects.ts";
import {
  APPROVALS_NAMES,
  approvalsContract,
  REQUEST_KEYS,
} from "./approvals-contract.ts";
import {
  approvalItemsContract,
  itemsOf,
  itemsSql,
  itemsTableSql,
} from "./approvals-items.ts";
import {
  approvalLinksContract,
  linksSql,
  linksTableSql,
} from "./approvals-links.ts";
import {
  approvalPolicies,
  declaredPolicy,
  policyCase,
  validateApprovers,
  validateRuns,
} from "./approvals-policies.ts";
import {
  digestSql,
  policyTestContract,
  policyTestSql,
  stepUsersSql,
} from "./approvals-policy-test.ts";
import { requestColumnsSql } from "./approvals-request-columns.ts";
import {
  allHoldersSql,
  decideSql,
  escalateSql,
  settleSql,
  validateSteps,
} from "./approvals-steps.ts";
import {
  approvalsTenantContract,
  approvalsTenantSql,
  consumedCheck,
  managerMatch,
  employeesOf,
  managerOf,
  platformPoliciesOn,
  REQUEST_STATUSES,
  tenantlessTypes,
  tenantPoliciesOn,
} from "./approvals-tenant.ts";
import { approvalTests } from "./approvals-tests.ts";
import { approverCheck, approverSetCheck } from "./approver.ts";
import { driveSubjectGuard } from "./drive-kit.ts";
import { keysetBefore } from "./keyset.ts";
import { providerMembers, roleThrough } from "./memberships.ts";
import { permissionHolders } from "./notifications-audience.ts";
import { roleValue } from "./organizations-roles.ts";
import { appUniqueIndex, asText, lockModuleTable } from "./over-app.ts";
import { accessModel, OPERATIONS } from "./permissions-model.ts";
import { myWorkTenant } from "./subjects.ts";

/**
 * The policy snapshot of a request another module files and decides: one step
 * that the module's own approver check answers, never the requester.
 * `expiresIn` is a text SQL expression or `null`.
 */
export function linkedPolicy(expiresIn = "null"): string {
  return `jsonb_build_object('steps', '[{"approvers": {}, "required": 1}]'::jsonb, 'selfApproval', false, 'expiresIn', ${expiresIn}, 'run', null)`;
}

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const requests = ctx.table("requests");
  const decisions = ctx.table("decisions");
  const c = (column: string): string => ctx.col("requests", column);
  const d = (column: string): string => ctx.col("decisions", column);
  const has = (column: string): boolean => ctx.has("requests", column);
  const delegation = ctx.has("decisions", "delegateTo");
  const commented = ctx.has("decisions", "comment");

  // The column on row, or null when the app maps it away.
  const or = (table: string, row: string, logical: string): string =>
    ctx.has(table, logical) ? `${row}.${ctx.col(table, logical)}` : "null";

  // ", <column>" for an insert's column list, when the column exists.
  const also = (table: string, logical: string): string =>
    ctx.has(table, logical) ? `, ${ctx.col(table, logical)}` : "";

  // ", <value>" matching also().
  const alsoValue = (table: string, logical: string, value: string): string =>
    ctx.has(table, logical) ? `, ${value}` : "";

  // A request without a policy column follows the live policy.
  const policyOf = (row: string): string =>
    has("policy")
      ? `${row}.${c("policy")}`
      : `${ctx.fn("approval_policy")}(${row}.${c("subjectType")}, ${row}.${c("action")})`;

  // The users a request's snapshot leaves out of deciding, next to the
  // requester (open_approval callers set excludedUserIds, such as a creator).
  const excluded = (row: string): string =>
    has("policy")
      ? `coalesce(${row}.${c("policy")} -> 'excludedUserIds', '[]'::jsonb)`
      : "'[]'::jsonb";

  // A request without a step column stays on its single step 0.
  const stepOf = (row: string): string =>
    has("step") ? `${row}.${c("step")}` : "0";

  const decided = has("decidedAt") ? `, ${c("decidedAt")} = now()` : "";

  const refuse = (when: string, code: string, message: string): string => `
  if ${when} then
    ${fail(code, message, "22023")}
  end if;`;

  const stepsRefusal = fail(
    "APPROVAL_STEPS_UNSUPPORTED",
    "this approval requests table has no step column, so a policy has one step",
    "22023",
  );

  const openRefusals = [
    has("policy")
      ? ""
      : refuse(
          `open_approval.policy is distinct from ${ctx.fn("approval_policy")}(open_approval.subject_type, open_approval.action)`,
          "APPROVAL_POLICY_UNSUPPORTED",
          "this approval requests table has no policy column, so a request follows the approval policy of its subject type and action",
        ),
    has("step")
      ? ""
      : refuse(
          "coalesce(jsonb_array_length(open_approval.policy -> 'steps'), 0) > 1",
          "APPROVAL_STEPS_UNSUPPORTED",
          "this approval requests table has no step column, so a policy has one step",
        ),
    has("reason")
      ? ""
      : refuse(
          "nullif(btrim(open_approval.reason), '') is not null",
          "APPROVAL_REASON_UNSUPPORTED",
          "this approval requests table has no reason column",
        ),
    has("payload")
      ? ""
      : refuse(
          "coalesce(open_approval.payload, '{}'::jsonb) <> '{}'::jsonb",
          "APPROVAL_PAYLOAD_UNSUPPORTED",
          "this approval requests table has no payload column",
        ),
    has("expiresAt")
      ? ""
      : refuse(
          "open_approval.policy ->> 'expiresIn' is not null",
          "APPROVAL_EXPIRY_UNSUPPORTED",
          "this approval requests table has no expiry column",
        ),
  ].join("");

  const commentRefusal = (arg: string): string =>
    commented
      ? ""
      : refuse(
          `${arg} is not null`,
          "APPROVAL_COMMENT_UNSUPPORTED",
          "this approval decisions table has no comment column",
        );

  const read = ctx.permission("read", OPERATIONS["approvals.read"]);
  const request = ctx.permission("request", OPERATIONS["approvals.request"]);
  const manage = ctx.permission("manage", OPERATIONS["approvals.manage"]);
  const policies = approvalPolicies(ctx);
  validateRuns(ctx, policies);
  validateApprovers(ctx, policies, tenantPoliciesOn(ctx));

  if (tenantPoliciesOn(ctx) && !has("policy")) {
    throw new TypeError(
      "blocks.approvals.options.tenantPolicies needs a policy column on the approval requests table",
    );
  }

  const tenantless = tenantlessTypes(ctx).length > 0;
  platformPoliciesOn(ctx);

  const holders = permissionHolders(
    ctx,
    layout,
    "(e.value -> 'approvers' ->> 'permission')",
    "open_approval.tenant",
  );

  validateSteps(policies, has("policy"), holders !== undefined);

  const provider = approverCheck(ctx, layout, {
    kind: { sql: `v_req.${c("subjectType")} || '.' || v_req.${c("action")}` },
    subject: `v_req.${c("subjectId")}::text`,
    tenant: `v_req.${c("tenant")}`,
    requester: `v_req.${c("requestedBy")}`,
    approvers:
      "(coalesce(v_approvers, '{}'::jsonb) || jsonb_build_object('required', coalesce(v_step -> 'required', '1'::jsonb)))",
  });

  const subjects = subjectsOption(ctx);
  const fn = (name: string): string => ctx.fn(name);

  const contributed = uniqueContributions(
    "approvals",
    ctx.contributions("approvals"),
    (each) => each.subject,
  );

  const drive = driveSubjectGuard(ctx);

  const own = contributed.filter(
    (each) =>
      each.access === "declared" && sqlString(each.subject) !== drive?.type,
  );

  const linked = contributed.filter((each) => each.access === "linked");

  for (const policy of policies) {
    const decides = contributed.some(
      (each) =>
        each.subject === policy.subjectType && each.decides !== undefined,
    );

    if (
      !decides &&
      policy.steps.some(
        (step) =>
          step.approvers.decider === true || step.escalateTo?.decider === true,
      )
    ) {
      throw new TypeError(
        `blocks.approvals.options.policies.${policy.subjectType}: approvers.decider needs a block that decides this subject type`,
      );
    }
  }

  // The request's subject id when it is a uuid, else null, as text.
  const subjectText = (row: string): string =>
    `(case when ${row}.${c("subjectId")} ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then ${row}.${c("subjectId")} end)`;

  // A contributing block's `decides` or `selfDecides` for the request in
  // `row`, by its subject type; undefined when no block contributes one.
  const byBlock = (
    pick: (
      each: ApprovalContribution,
    ) => ((request: ApprovalRequestSql) => string) | undefined,
    row: string,
    me: string,
  ): string | undefined => {
    const whens = contributed.flatMap((each) => {
      const check = pick(each);

      return check === undefined
        ? []
        : [
            `when ${sqlString(each.subject)} then coalesce(${check({ id: `${row}.${c("id")}`, subjectId: subjectText(row), comment: "null", approver: me })}, false)`,
          ];
    });

    return whens.length === 0
      ? undefined
      : `(case ${row}.${c("subjectType")} ${whens.join(" ")} else false end)`;
  };

  const decidesBy = (row: string, me: string): string | undefined =>
    byBlock((each) => each.decides, row, me);

  const selfDecidesBy = (row: string, me: string): string | undefined =>
    byBlock((each) => each.selfDecides, row, me);

  const deciderClause = (
    approvers: string,
    row: string,
    me: string,
    decides: string | undefined = decidesBy(row, me),
  ): string =>
    decides === undefined
      ? ""
      : `\n    or (coalesce((${approvers} ->> 'decider')::boolean, false) and ${decides})`;

  const ownSubjects = own.map((each) => sqlString(each.subject)).join(", ");

  const linkedRow = (column: string): string =>
    linked.length === 0
      ? "false"
      : `${column} in (${linked.map((each) => sqlString(each.subject)).join(", ")})`;

  const subjectAccess = (
    args: {
      readonly type: string;
      readonly id: string;
      readonly tenant: string;
    },
    access: "read" | "write",
  ): string => {
    const listed = subjectReadable(ctx, subjects, args);

    return drive === undefined
      ? listed
      : drive.guard(args.type, args.id, access, listed);
  };

  const declared = (row: string): string => {
    const access = subjectAccess(
      {
        type: `${row}.${c("subjectType")}`,
        id: `${row}.${c("subjectId")}`,
        tenant: `${row}.${c("tenant")}`,
      },
      "read",
    );

    return own.length === 0
      ? `(${access})`
      : `(${row}.${c("subjectType")} ${own.length === 1 ? `= ${ownSubjects}` : `in (${ownSubjects})`} or ${access})`;
  };

  const readable = (row: string): string =>
    linked.length === 0
      ? declared(row)
      : `(not ${linkedRow(`${row}.${c("subjectType")}`)} and ${declared(row)})`;

  const extras = ctx.extraColumns("requests", REQUEST_KEYS);
  const filled = requestColumnsSql(ctx, extras);

  const json = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'subjectType', ${row}.${c("subjectType")}, 'subjectId', ${row}.${c("subjectId")}, 'action', ${row}.${c("action")}, 'status', ${row}.${c("status")}, 'step', ${stepOf(row)}, 'steps', ${policyOf(row)} -> 'steps', 'requestedBy', ${row}.${c("requestedBy")}, 'reason', ${or("requests", row, "reason")}, 'payload', ${or("requests", row, "payload")}, 'expiresAt', ${or("requests", row, "expiresAt")}, 'decidedAt', ${or("requests", row, "decidedAt")}, 'mode', coalesce(${policyOf(row)} ->> 'mode', 'authorize'), 'fingerprint', ${or("requests", row, "fingerprint")}, 'consumedAt', ${or("requests", row, "consumedAt")}, 'createdAt', ${row}.${c("createdAt")}${extraFieldsJson(row, extras)})`;

  const createdKeys = [
    { expr: `x.${c("createdAt")}`, dir: "desc", type: "timestamptz" },
    { expr: `x.${c("id")}`, dir: "desc", type: "uuid" },
  ] as const;

  const statusText = asText(ctx, "requests", `x.${c("status")}`);
  const eligible = `x.${c("id")} in (select ${fn("approval_eligible_ids")}(page_approvals.tenant))`;

  const pageList = {
    name: "page_approvals",
    from: requests,
    alias: "x",
    where: [
      `x.${c("tenant")} = page_approvals.tenant`,
      filterAny("status", statusText),
      filterAny("subjectType", `x.${c("subjectType")}`),
      filterAny("subjectId", `x.${c("subjectId")}`),
      filterAny("action", `x.${c("action")}`),
      `case when ${filterFlag("assigned")} then ${eligible}
        else x.${c("requestedBy")} = auth.uid() or (v_read and (${SERVICE_CALLER} or ${readable("x")})) or ${eligible} end`,
    ],
    keys: createdKeys,
    sorts: {
      createdAt: createdKeys,
      action: [
        { expr: `x.${c("action")}`, dir: "asc", type: "text" },
        { expr: `x.${c("id")}`, dir: "desc", type: "uuid" },
      ],
    },
    facets: { status: statusText, subjectType: `x.${c("subjectType")}` },
    rowJson: json("x"),
    invalid: (message: string): string =>
      fail("APPROVAL_INVALID", message, "22023"),
  } as const;

  // The decision that ended the request, on the events that end it.
  const outcomeOf = (event: string, row: string): string => {
    const decided = /^approval\.(approved|rejected)$/u.exec(event)?.[1];

    if (decided !== undefined) {
      return ` || coalesce((select jsonb_build_object('decidedBy', x.${d("approver")}::text, 'comment', ${or("decisions", "x", "comment")}) from ${decisions} x where x.${d("request")} = ${row}.${c("id")} and x.${d("decision")} = '${decided}' order by x.${d("createdAt")} desc, x.${d("id")} desc limit 1), jsonb_build_object('decidedBy', null, 'comment', null))`;
    }

    return event === "approval.expired" || event === "approval.cancelled"
      ? ` || jsonb_build_object('decidedBy', null, 'comment', null)`
      : "";
  };

  const record = (
    event: string,
    row: string,
    audit: boolean,
    note?: string,
  ): string =>
    ctx.record({
      type: event,
      payload: `jsonb_build_object('organizationId', ${row}.${c("tenant")}::text, 'subjectType', ${row}.${c("subjectType")}, 'subjectId', ${row}.${c("subjectId")}, 'id', ${row}.${c("id")}, 'action', ${row}.${c("action")}, 'status', ${row}.${c("status")}, 'step', ${stepOf(row)})${outcomeOf(event, row)}`,
      subject: `'approval-requests/' || ${row}.${c("id")}::text`,
      tenant: `${row}.${c("tenant")}`,
      audit: audit
        ? {
            category: "data",
            targetType: "approval_request",
            recordId: `${row}.${c("id")}::text`,
            summary: `${sqlString(event.replace("approval.", ""))} || ' ' || ${row}.${c("action")} || ' on ' || ${row}.${c("subjectType")} || ' ' || ${row}.${c("subjectId")}${note === undefined ? "" : ` || coalesce(': ' || ${note}, '')`}`,
          }
        : false,
    });

  const members = ctx.of("memberships");
  const memberTable = members.table("memberships");
  const memberUser = members.col("memberships", "user");
  const memberTenant = members.col("memberships", "tenant");
  const mu = members.col("memberships", "user");
  const mt = members.col("memberships", "tenant");
  const mr = members.col("memberships", "role");

  // A policy names an approver role by key; the catalog stores its id.
  const approverRole = roleValue(
    ctx,
    "v_approvers ->> 'role'",
    `v_req.${c("tenant")}`,
  );

  const memberIdsFor = providerMembers(ctx, layout).idsFor;

  const delegateMember =
    memberIdsFor === undefined
      ? `exists (
    select 1 from ${members.table("memberships")} m
    where m.${mt} = v_req.${c("tenant")} and m.${mu} = delegate_approval.to_user
  )`
      : `v_req.${c("tenant")}::text in (
    select t.id::text from ${memberIdsFor("delegate_approval.to_user")} as t(id)
  )`;

  const teams =
    ctx.installed("teams") && ctx.of("teams").mode !== "custom"
      ? ctx.of("teams")
      : undefined;

  // The caller is an active member of tenant: not suspended, removed or
  // disabled. A tenantless request has no membership to check.
  const activeMember = (tenant: string, user: string): string =>
    memberIdsFor === undefined
      ? `(${tenant} is not null and ${tenant} = any(array(select ${ctx.scope.members()})))`
      : `(${tenant} is not null and ${tenant}::text in (select t.id::text from ${memberIdsFor(user)} as t(id)))`;

  // A named user or a delegate decides as an active member of the request's
  // tenant; with options.externalApprovers, also as a non-member, but never
  // with a suspended membership there.
  const external = ctx.flag("externalApprovers", false);

  const suspended = (tenant: string, user: string): string =>
    membershipSuspended(ctx, tenant, user) ?? "false";

  const namedApprover = (tenant: string, user: string): string =>
    external
      ? `(${tenant} is null or not ${suspended(tenant, user)})`
      : `(${tenant} is null or ${activeMember(tenant, user)})`;

  const teamMatch = (member: string, team: string, tenant: string): string =>
    teams === undefined
      ? "false"
      : `(exists (select 1 from ${teams.table("members")} tm join ${teams.table("teams")} tt on tt.${teams.col("teams", "id")} = tm.${teams.col("members", "team")} where tm.${teams.col("members", "team")}::text = ${team} and tm.${teams.col("members", "user")} = ${member} and tt.${teams.col("teams", "tenant")} = ${tenant}) and ${activeMember(tenant, member)})`;

  const teamMembers =
    teams === undefined
      ? ""
      : `
      union
      select tm.${teams.col("members", "user")} from ${teams.table("members")} tm
      where tm.${teams.col("members", "team")}::text = v_approvers ->> 'team'`;

  const policyKit = {
    requests,
    decisions,
    c,
    d,
    has,
    stepOf,
    policyOf,
    excluded,
    manage,
    read,
    manager:
      employeesOf(ctx) === undefined
        ? undefined
        : (requester: string, tenant: string, employee: string): string =>
            managerOf(ctx, requester, tenant, employee) ?? "null",
    teamUsers:
      teams === undefined
        ? undefined
        : (team: string): string =>
            `select tm.${teams.col("members", "user")} from ${teams.table("members")} tm where tm.${teams.col("members", "team")}::text = ${team}`,
    delegation,
    notify: ctx.installed("notifications") && ctx.flag("notifications", true),
  };

  // A policy's managerOf names the employee whose manager a manager step asks.
  const managerEmployee = has("policy")
    ? `(${policyOf("v_req")} ->> 'managerOf')`
    : undefined;

  const manager = managerOf(
    ctx,
    `v_req.${c("requestedBy")}`,
    `v_req.${c("tenant")}`,
    managerEmployee,
  );

  const managerMember =
    manager === undefined
      ? ""
      : `
      union
      select ${manager} where coalesce((v_approvers ->> 'manager')::boolean, false)`;

  const factTenant = "approval_fact.tenant";
  const factValue = "approval_fact.value";

  const permissionMatch = tenantless
    ? `case when v_req.${c("tenant")} is null then ${ctx.staff("v_approvers ->> 'permission'")} else ${ctx.can("tenant", `v_req.${c("tenant")}`, "v_approvers ->> 'permission'")} end`
    : ctx.can("tenant", `v_req.${c("tenant")}`, "v_approvers ->> 'permission'");

  const roleFact = `(exists (
      select 1 from ${members.table("memberships")} m
      where m.${mt} = ${factTenant} and m.${mu} = v_me and m.${mr} = ${roleValue(ctx, factValue, factTenant)}${activeMembership(ctx, "m")}
    ) and ${activeMember(factTenant, "v_me")})`;

  const managerFact =
    manager === undefined
      ? "false"
      : managerMatch(ctx, {
          requester: "approval_fact.requester",
          tenant: factTenant,
          user: "v_me",
          ...(managerEmployee === undefined ? {} : { employee: factValue }),
        });

  const fact = (kind: string, value: string, requester = "null"): string =>
    `${fn("approval_fact")}(v_req.${c("tenant")}, ${sqlString(kind)}, ${value}, ${requester})`;

  // Whether v_me is one of the approvers in v_approvers.
  const approverMatch = `((coalesce(v_approvers -> 'users', '[]'::jsonb) ? v_me::text and ${namedApprover(`v_req.${c("tenant")}`, "v_me")})
    or (v_approvers ->> 'permission' is not null and ${permissionMatch})
    or (v_approvers ->> 'role' is not null and ${fact("role", "v_approvers ->> 'role'")})
    or (v_approvers ->> 'team' is not null and ${fact("team", "v_approvers ->> 'team'")})${
      manager === undefined
        ? ""
        : `
    or (coalesce((v_approvers ->> 'manager')::boolean, false) and ${fact("manager", managerEmployee ?? "null", `v_req.${c("requestedBy")}`)})`
    }${deciderClause("v_approvers", "v_req", "v_me")})`;

  const through = roleThrough(members);

  const rolesTable = through
    ? through.table
    : accessModel(ctx) === "catalog"
      ? ctx.of("permissions").table("roles")
      : undefined;

  const memoTables = [
    members.table("memberships"),
    ...(rolesTable === undefined ? [] : [rolesTable]),
    ...(teams === undefined ? [] : [teams.table("members")]),
  ];

  const memoTriggers = memoTables
    .map(
      (
        table,
      ) => `drop trigger if exists ${ctx.trigger("approval_memo")} on ${table};
create trigger ${ctx.trigger("approval_memo")} after insert or update or delete on ${table}
  for each statement execute function ${fn("approval_memo_bump")}();`,
    )
    .join("\n");

  const notFound = fail(
    "APPROVAL_NOT_FOUND",
    "approval request not found",
    "P0002",
  );

  // Who may see a request, as the requests read policy decides (a reader of
  // its organization unless another module decides it, or the requester),
  // plus an approver of its current step. Anyone else gets the missing
  // answer, so no call tells them the request exists.
  const seenRequest = (row: string): string => {
    const tenant = `${row}.${c("tenant")}`;

    const reads = tenantless
      ? `case when ${tenant} is null then ${ctx.staff(read)} else ${ctx.can("tenant", tenant, read)} end`
      : ctx.can("tenant", tenant, read);

    return `((coalesce(${reads}, false) and not ${linkedRow(`${row}.${c("subjectType")}`)}) or coalesce(${row}.${c("requestedBy")} = auth.uid(), false) or coalesce(${fn("approval_eligible")}(${row}), false))`;
  };

  const hideRequest = (row: string): string =>
    recordGuard({
      scope: ctx.scope,
      tenant: `${row}.${c("tenant")}`,
      read: { test: () => seenRequest(row) },
      missing: notFound,
      forbidden: notFound,
      service: SERVICE_CALLER,
    });

  const queues = [
    ...new Set(
      policies.flatMap((policy) =>
        policy.run?.kind === "queue" ? [policy.run.queue] : [],
      ),
    ),
  ];

  const queueRun =
    queues.length === 0
      ? ""
      : `
  if v_run ->> 'kind' = 'queue' then
    case v_run ->> 'queue'
${queues
  .map(
    (queue) => `      when ${sqlString(queue)} then
        ${ctx.enqueue(queue, `jsonb_build_object('requestId', v_req.${c("id")}, 'organizationId', v_req.${c("tenant")}, 'subjectType', v_req.${c("subjectType")}, 'subjectId', v_req.${c("subjectId")}, 'action', v_req.${c("action")}, 'payload', ${or("requests", "v_req", "payload")})`, `'approval:' || v_req.${c("id")}::text`)}`,
  )
  .join("\n")}
      else null;
    end case;
  end if;`;

  const transitionRun = policies.some(
    (policy) => policy.run?.kind === "transition",
  )
    ? `
  if v_run ->> 'kind' = 'transition' then
    perform set_config('better_supabase.approval', v_req.${c("id")}::text, true);
    perform ${ctx.of("state-machine").fn("transition")}(v_req.${c("subjectType")}, v_req.${c("subjectId")}, v_run ->> 'to', 'approved');
    perform set_config('better_supabase.approval', '', true);
  end if;`
    : "";

  const lastComment = commented
    ? `(select x.${d("comment")} from ${decisions} x where x.${d("request")} = v_req.${c("id")} order by x.${d("createdAt")} desc, x.${d("id")} desc limit 1)`
    : "null::text";

  const when = (subject: string, body: string, indent: string): string => `
${indent}if v_req.${c("subjectType")} = ${sqlString(subject)} then
${indent}  ${body}
${indent}end if;`;

  const subjectId = (cast: string): string => `v_req.${c("subjectId")}${cast}`;

  const lastApprover = `(select x.${d("approver")} from ${decisions} x where x.${d("request")} = v_req.${c("id")} and x.${d("decision")} = 'approved' order by x.${d("createdAt")} desc, x.${d("id")} desc limit 1)`;

  const contributedRun = contributed
    .map((each) =>
      when(
        each.subject,
        each.approve({
          id: `v_req.${c("id")}`,
          subjectId: subjectId(""),
          comment: lastComment,
          approver: lastApprover,
        }),
        "  ",
      ),
    )
    .join("");

  const linkedReject = contributed
    .flatMap((each) =>
      each.reject === undefined
        ? []
        : [
            when(
              each.subject,
              each.reject({
                id: `v_req.${c("id")}`,
                subjectId: subjectId(""),
                comment: "decide_approval.comment",
                approver: "v_actor",
              }),
              "    ",
            ),
          ],
    )
    .join("");

  const contributedCancel = contributed
    .flatMap((each) =>
      each.cancel === undefined
        ? []
        : [
            when(
              each.subject,
              each.cancel({
                id: `v_req.${c("id")}`,
                subjectId: subjectId(""),
                comment: "null",
                approver: "auth.uid()",
              }),
              "  ",
            ),
          ],
    )
    .join("");

  const contributedExpire = contributed
    .flatMap((each) =>
      each.expire === undefined
        ? []
        : [
            when(
              each.subject,
              each.expire({
                id: `v_req.${c("id")}`,
                subjectId: subjectId(""),
                comment: "null",
                approver: "null::uuid",
              }),
              "    ",
            ),
          ],
    )
    .join("");

  const linkedEligible = linked
    .flatMap((each) =>
      each.approvable === undefined
        ? []
        : [
            when(
              each.subject,
              `return ${each.approvable({ id: `v_req.${c("id")}`, subjectId: subjectId(""), comment: lastComment, approver: "v_me" })};`,
              "  ",
            ),
          ],
    )
    .join("");

  // approval_eligible_ids answers the rules of approval_eligible for every
  // pending request in one statement: the approver kinds are joins, a
  // permission is checked once per tenant and permission pair, a block's
  // decides and selfDecides run once per subject type when the block has a set
  // form, and a provider's isApprover runs once per distinct set of arguments,
  // only for the requests nothing else lets the caller decide.
  const escalates = has("policy");

  const approversIn = (set: "approvers" | "escalateTo"): string =>
    `(q.bsb_step -> '${set}')`;

  const escalatedSet = `coalesce((q.bsb_step ->> 'escalated')::boolean, false)`;

  // A block with a set form decides all of its requests whose step sets
  // decider in one call (block_decided); the others still ask per request.
  const decidesMany = contributed.filter(
    (each) => each.decides !== undefined && each.decidesMany !== undefined,
  );

  const deciderStep = `(coalesce((${approversIn("approvers")} ->> 'decider')::boolean, false)${escalates ? ` or (${escalatedSet} and coalesce((${approversIn("escalateTo")} ->> 'decider')::boolean, false))` : ""})`;

  const blockDecidedCte =
    decidesMany.length === 0
      ? ""
      : `,
  block_decided as materialized (
    ${decidesMany
      .map(
        (each) =>
          `select ${sqlString(each.subject)}::text as bsb_type, x.bsb_id from (
      select array_agg(${subjectText("q")}::uuid) as bsb_ids from q
      where q.${c("subjectType")} = ${sqlString(each.subject)} and ${deciderStep}
    ) own, lateral unnest(case when own.bsb_ids is null then '{}'::uuid[] else coalesce(${each.decidesMany?.("own.bsb_ids")}, '{}'::uuid[]) end) as x(bsb_id)`,
      )
      .join("\n    union all\n    ")}
  )`;

  const setDecidesWhens = contributed.flatMap((each) => {
    if (each.decides === undefined) {
      return [];
    }

    const check =
      each.decidesMany === undefined
        ? `coalesce(${each.decides({ id: `q.${c("id")}`, subjectId: subjectText("q"), comment: "null", approver: "q.bsb_me" })}, false)`
        : `exists (select 1 from block_decided bd where bd.bsb_type = ${sqlString(each.subject)} and bd.bsb_id = ${subjectText("q")}::uuid)`;

    return [`when ${sqlString(each.subject)} then ${check}`];
  });

  const setDecides =
    setDecidesWhens.length === 0
      ? undefined
      : `(case q.${c("subjectType")} ${setDecidesWhens.join(" ")} else false end)`;

  const setMatch = (ap: string): string => {
    const tenantOf = `q.${c("tenant")}`;
    const employee = managerEmployee?.replaceAll("v_req.", "q.");

    const managerClause =
      manager === undefined
        ? ""
        : `
    or (coalesce((${ap} ->> 'manager')::boolean, false) and ${managerMatch(ctx, { requester: `q.${c("requestedBy")}`, tenant: tenantOf, user: "q.bsb_me", ...(employee === undefined ? {} : { employee }) })})`;

    return `((coalesce(${ap} -> 'users', '[]'::jsonb) ? q.bsb_me::text and ${namedApprover(tenantOf, "q.bsb_me")})
    or (${ap} ->> 'permission' is not null and exists (select 1 from granted g where g.t is not distinct from ${tenantOf} and g.p = ${ap} ->> 'permission'))
    or (${ap} ->> 'role' is not null and exists (
      select 1 from ${members.table("memberships")} mm
      where mm.${mt} = ${tenantOf} and mm.${mu} = q.bsb_me and mm.${mr} = ${roleValue(ctx, `${ap} ->> 'role'`, tenantOf)}${activeMembership(ctx, "mm")}
    ) and ${activeMember(tenantOf, "q.bsb_me")})
    or (${ap} ->> 'team' is not null and ${teamMatch("q.bsb_me", `${ap} ->> 'team'`, tenantOf)})${managerClause}${deciderClause(ap, "q", "q.bsb_me", setDecides)})`;
  };

  const decidedHere = (row: string): string =>
    `exists (select 1 from ${decisions} x where x.${d("request")} = ${row}.${c("id")} and x.${d("step")} = ${stepOf(row)} and x.${d("approver")} = ${row}.bsb_me)`;

  const delegatedHere = delegation
    ? `\n    or exists (select 1 from ${decisions} x where x.${d("request")} = q.${c("id")} and x.${d("step")} = ${stepOf("q")} and x.${d("decision")} = 'delegated' and x.${d("delegateTo")} = q.bsb_me) and ${namedApprover(`q.${c("tenant")}`, "q.bsb_me")}`
    : "";

  const stepApprovers = escalates
    ? `case when ${escalatedSet} then ${approversIn("escalateTo")} else ${approversIn("approvers")} end`
    : approversIn("approvers");

  // The provider's isApprover depends on its arguments and the caller only, so
  // it runs once per distinct (kind, subject when the template names it,
  // tenant, requester, approvers), over the requests nothing else matched.
  const providerTemplate = layout.accessProvider?.functions.isApprover;
  const providerSubject = providerTemplate?.includes("{subject}") === true;

  const providerSet = approverCheck(ctx, layout, {
    kind: { sql: "a.bsb_kind" },
    subject: providerSubject ? "a.bsb_subject" : "null::text",
    tenant: "a.bsb_tenant",
    requester: "a.bsb_requester",
    approvers: "a.bsb_approvers",
  });

  const approversArg = `(coalesce(${stepApprovers}, '{}'::jsonb) || jsonb_build_object('required', coalesce(q.bsb_step -> 'required', '1'::jsonb)))`;

  const providerKeys = [
    `q.${c("subjectType")} || '.' || q.${c("action")} as bsb_kind`,
    ...(providerSubject ? [`q.${c("subjectId")}::text as bsb_subject`] : []),
    `q.${c("tenant")} as bsb_tenant`,
    `q.${c("requestedBy")} as bsb_requester`,
    `${approversArg} as bsb_approvers`,
  ].join(", ");

  const providerJoin = [
    `a.bsb_kind = q.${c("subjectType")} || '.' || q.${c("action")}`,
    ...(providerSubject ? [`a.bsb_subject = q.${c("subjectId")}::text`] : []),
    `a.bsb_tenant is not distinct from q.${c("tenant")}`,
    `a.bsb_requester is not distinct from q.${c("requestedBy")}`,
    `a.bsb_approvers = ${approversArg}`,
  ].join(" and ");

  const linkedSet = linked.flatMap((each) =>
    each.approvable === undefined
      ? []
      : [
          `when q.${c("subjectType")} = ${sqlString(each.subject)} then (${each.approvable({ id: `q.${c("id")}`, subjectId: `q.${c("subjectId")}`, comment: lastComment.replaceAll("v_req.", "q."), approver: "q.bsb_me" })})`,
        ],
  );

  const linkedTypes = linked
    .filter((each) => each.approvable !== undefined)
    .map((each) => sqlString(each.subject));

  const notLinked =
    linkedTypes.length === 0
      ? "true"
      : `q.${c("subjectType")} not in (${linkedTypes.join(", ")})`;

  const nativeCore = `(${setMatch(approversIn("approvers"))}${escalates ? `\n    or (${escalatedSet} and ${setMatch(approversIn("escalateTo"))})` : ""}${delegatedHere})`;

  // selfDecides only matters for the caller's own requests. A block with a set
  // form answers all of them in one call (self_decided); the others still ask
  // per request, but only for the caller's own.
  const selfMany = contributed.filter(
    (each) =>
      each.selfDecides !== undefined && each.selfDecidesMany !== undefined,
  );

  const selfDecidedCte =
    selfMany.length === 0
      ? ""
      : `,
  self_decided as materialized (
    ${selfMany
      .map(
        (each) =>
          `select ${sqlString(each.subject)}::text as bsb_type, x.bsb_id from (
      select array_agg(${subjectText("q")}::uuid) as bsb_ids from q
      where q.${c("subjectType")} = ${sqlString(each.subject)} and q.bsb_me = q.${c("requestedBy")}
    ) own, lateral unnest(case when own.bsb_ids is null then '{}'::uuid[] else coalesce(${each.selfDecidesMany?.("own.bsb_ids")}, '{}'::uuid[]) end) as x(bsb_id)`,
      )
      .join("\n    union all\n    ")}
  )`;

  const selfWhens = contributed.flatMap((each) => {
    if (each.selfDecides === undefined) {
      return [];
    }

    const check =
      each.selfDecidesMany === undefined
        ? `coalesce(${each.selfDecides({ id: `q.${c("id")}`, subjectId: subjectText("q"), comment: "null", approver: "q.bsb_me" })}, false)`
        : `exists (select 1 from self_decided sd where sd.bsb_type = ${sqlString(each.subject)} and sd.bsb_id = ${subjectText("q")}::uuid)`;

    return [`when ${sqlString(each.subject)} then ${check}`];
  });

  const selfAllowed =
    selfWhens.length === 0
      ? `(q.bsb_me is distinct from q.${c("requestedBy")} or coalesce((${policyOf("q")} ->> 'selfApproval')::boolean, false))`
      : `(case when q.bsb_me is distinct from q.${c("requestedBy")} then true
          when coalesce((${policyOf("q")} ->> 'selfApproval')::boolean, false) then true
          else (case q.${c("subjectType")} ${selfWhens.join(" ")} else false end) end)`;

  // Each permission is checked once: the tenants the caller holds it in
  // (the access contract's set), not one can() call per tenant and permission.
  const grantedTenantless = tenantless
    ? `
    union all
    select null, k.p from (select distinct n.p from needs n where n.t is null) k
    where ${ctx.staff("k.p")}`
    : "";

  // The requests the provider may still let the caller decide: not the
  // caller's own, not a linked type, not decided or excluded, and not already
  // matched by a named user or a held permission (the cheap built-in checks).
  // answers is computed only when the first request reaches the provider.
  const asksFilter = `q.bsb_me is distinct from q.${c("requestedBy")} and ${notLinked}
      and not ${decidedHere("q")}${
        has("policy")
          ? `
      and not (coalesce(${policyOf("q")} -> 'excludedUserIds', '[]'::jsonb) ? q.bsb_me::text)`
          : ""
      }
      and not (coalesce(${approversIn("approvers")} -> 'users', '[]'::jsonb) ? q.bsb_me::text and ${namedApprover(`q.${c("tenant")}`, "q.bsb_me")})
      and not (${approversIn("approvers")} ->> 'permission' is not null and exists (select 1 from granted g where g.t is not distinct from q.${c("tenant")} and g.p = ${approversIn("approvers")} ->> 'permission'))`;

  // A provider with isApproverMany answers them in one call; else isApprover
  // runs once per distinct set of arguments.
  const providerMany = approverSetCheck(
    ctx,
    layout,
    `(select coalesce(jsonb_agg(jsonb_build_object('id', q.${c("id")}::text, 'kind', q.${c("subjectType")} || '.' || q.${c("action")}, 'subject', q.${c("subjectId")}::text, 'tenant', q.${c("tenant")}, 'requester', q.${c("requestedBy")}, 'approvers', ${approversArg})), '[]'::jsonb)
      from q where ${asksFilter})`,
  );

  const providerCtes =
    providerSet === undefined
      ? ""
      : providerMany === undefined
        ? `,
  asks as materialized (
    select distinct ${providerKeys}
    from q
    where ${asksFilter}
  ),
  answers as materialized (
    select a.*, coalesce((${providerSet.sql}), false) as bsb_ok from asks a
  )`
        : `,
  answers as materialized (
    select r.id::text as bsb_id from ${providerMany} as r(id)
  )`;

  const providerMatch =
    providerSet === undefined
      ? ""
      : `\n    or (q.bsb_me is distinct from q.${c("requestedBy")} and exists (select 1 from answers a where ${providerMany === undefined ? `a.bsb_ok and ${providerJoin}` : `a.bsb_id = q.${c("id")}::text`}))`;

  const setCore = `(${nativeCore}${providerMatch})`;

  // The set over the pending requests `scope` picks: those in v_tenants, or
  // those outside it (tenantless included).
  const eligibleIdsBody = (scope: string): string => `with base as (
    select r.*, (select auth.uid()) as bsb_me from ${requests} r
    where r.${c("status")} = 'pending' and (select auth.uid()) is not null
      and ${scope}
  ),
  q as (
    select b.*, ${policyOf("b")} -> 'steps' -> ${stepOf("b")} as bsb_step from base b
  ),
  needs as materialized (
    select distinct q.${c("tenant")} as t, s.ap ->> 'permission' as p
    from q, lateral (values (${approversIn("approvers")}${escalates ? `, (case when ${escalatedSet} then ${approversIn("escalateTo")} end)` : ""})) as s(ap)
    where s.ap ->> 'permission' is not null
  ),
  granted as materialized (
    select g.t, k.p from (select distinct n.p from needs n where n.t is not null) k
    cross join lateral ${ctx.scope.ids("k.p")} as g(t)${grantedTenantless}
  )${selfDecidedCte}${blockDecidedCte}${providerCtes}
  select q.${c("id")} from q
  where not ${decidedHere("q")}${
    has("policy")
      ? `
    and not (coalesce(${policyOf("q")} -> 'excludedUserIds', '[]'::jsonb) ? q.bsb_me::text)`
      : ""
  }
    and ((q.bsb_me = q.${c("requestedBy")} and ${policyOf("q")} ->> 'mode' = 'confirm')
      or (${selfAllowed}
        and ${linkedSet.length === 0 ? setCore : `(case ${linkedSet.join("\n          ")}\n          else ${setCore} end)`}))`;

  const kit: ApprovalSqlKit = {
    requests,
    decisions,
    c,
    d,
    has,
    fn,
    policyOf,
    stepOf,
    record,
    json,
    also,
    alsoValue,
    decided,
    notFound,
    stepsRefusal,
    linkedReject,
    commentRefusal,
    excluded,
  };

  const allHolders = allHoldersSql(kit, holders);

  const notificationHook = ctx.hookTarget("approval_notification");

  // An app's approval_notification(request_id, kind, notification) returns
  // keys to merge into the notification (data merges too), or null to skip it.
  const enrich = `
  v_hook := to_regprocedure(${sqlString(`${notificationHook}(uuid, text, jsonb)`)});
  if v_hook is not null then
    execute format('select %s($1, $2, $3)', v_hook::oid::regproc) into v_extra
      using v_req.${c("id")}, approval_notify.kind, v_note;
    if v_extra is null then
      return;
    end if;
    v_note := v_note || (v_extra - 'data') || jsonb_build_object('data', coalesce(v_note -> 'data', '{}'::jsonb) || coalesce(v_extra -> 'data', '{}'::jsonb));
  end if;`;

  const notifyBody =
    ctx.installed("notifications") && ctx.flag("notifications", true)
      ? `
  select * into v_req from ${requests} r where r.${c("id")} = approval_notify.request_id;
  if not found${tenantless ? ` or v_req.${c("tenant")} is null` : ""} then
    return;
  end if;
  if approval_notify.kind in ('approved', 'rejected', 'expired') then
    v_recipients := array_remove(array[v_req.${c("requestedBy")}], null);
    v_permission := null;
  else
    v_approvers := ${policyOf("v_req")} -> 'steps' -> ${stepOf("v_req")} -> case when approval_notify.kind = 'escalated' then 'escalateTo' else 'approvers' end;
    v_permission := v_approvers ->> 'permission';
    v_recipients := array(
      select x::uuid from jsonb_array_elements_text(coalesce(v_approvers -> 'users', '[]'::jsonb)) x
      union
      select m.${mu} from ${members.table("memberships")} m
      where m.${mt} = v_req.${c("tenant")} and m.${mr} = ${approverRole}${activeMembership(ctx, "m")}${teamMembers}${managerMember}${
        delegation
          ? `
      union
      select x.${d("delegateTo")} from ${decisions} x
      where x.${d("request")} = v_req.${c("id")} and x.${d("step")} = ${stepOf("v_req")} and x.${d("decision")} = 'delegated'
    );
    if approval_notify.kind = 'delegated' then
      v_recipients := array(
        select x.${d("delegateTo")} from ${decisions} x
        where x.${d("request")} = v_req.${c("id")} and x.${d("step")} = ${stepOf("v_req")} and x.${d("decision")} = 'delegated'
        order by x.${d("createdAt")} desc limit 1
      );
      v_permission := null;
    end if;`
          : `
    );`
      }
    -- Approvers who already decided this step aren't asked again.
    v_recipients := array(
      select u from unnest(v_recipients) u
      where not exists (
        select 1 from ${decisions} x
        where x.${d("request")} = v_req.${c("id")} and x.${d("step")} = ${stepOf("v_req")} and x.${d("approver")} = u
      )
    );
  end if;
  if cardinality(v_recipients) = 0 and v_permission is null then
    return;
  end if;
  v_note := jsonb_build_object(
      'type', 'approval.' || approval_notify.kind,
      'tenant', v_req.${c("tenant")},
      'actor', coalesce(auth.uid(), v_req.${c("requestedBy")}),
      'subject_type', v_req.${c("subjectType")},
      'subject_id', v_req.${c("subjectId")},
      'summary', left(v_req.${c("action")}${has("reason") ? ` || coalesce(': ' || v_req.${c("reason")}, '')` : ""}, 140),
      'recipients', to_jsonb(v_recipients),
      'permission', v_permission,
      'exclude', case when approval_notify.kind in ('approved', 'rejected', 'expired') then '[]'::jsonb when coalesce((${policyOf("v_req")} ->> 'selfApproval')::boolean, false) then ${excluded("v_req")} else to_jsonb(array_remove(array[v_req.${c("requestedBy")}], null)) || ${excluded("v_req")} end,
      'include_actor', approval_notify.kind in ('approved', 'rejected', 'expired'),
      'key', 'approval.' || approval_notify.kind || ':' || v_req.${c("id")}::text || ':' || ${stepOf("v_req")}::text || ':' || extract(epoch from now())::bigint::text,
      'data', jsonb_build_object('requestId', v_req.${c("id")}, 'action', v_req.${c("action")}, 'step', ${stepOf("v_req")})
    );${enrich}
  ${ctx.notify("v_note")}`
      : `
  null;`;

  const pending = fail(
    "APPROVAL_PENDING",
    "this record already has a pending request for that action",
    "23505",
  );

  // The managed table's pending index is the arbiter, so another unique error
  // still raises. An app's own table may have no such index, so the function
  // looks for the pending request first and lets the insert raise the rest.
  const pendingConflict = ctx.manages
    ? `on conflict (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("action")}) where ${c("status")} = 'pending' do nothing\n  `
    : "";

  const pendingCheck = ctx.manages
    ? ""
    : `
  if exists (select 1 from ${requests} p where p.${c("tenant")} is not distinct from open_approval.tenant and p.${c("subjectType")} = open_approval.subject_type and p.${c("subjectId")} = open_approval.subject_id and p.${c("action")} = open_approval.action and p.${c("status")} = 'pending') then
    ${pending}
  end if;`;

  // A column definition, left out when the app maps the column to null.
  const column = (
    table: string,
    logical: string,
    definition: (name: string) => string,
  ): string =>
    ctx.has(table, logical)
      ? `\n  ${definition(ctx.col(table, logical))},`
      : "";

  const tables = ctx.manages
    ? `create table if not exists ${requests} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType}${tenantless ? "" : " not null"},
  ${c("subjectType")} text not null,
  ${c("subjectId")} text not null,
  ${c("action")} text not null,${column("requests", "policy", (name) => `${name} jsonb not null`)}${column("requests", "step", (name) => `${name} integer not null default 0 check (${name} >= 0)`)}
  ${c("status")} text not null default 'pending' check (${c("status")} in (${REQUEST_STATUSES})),
  ${c("requestedBy")} uuid,${column("requests", "reason", (name) => `${name} text check (${name} is null or length(${name}) <= 2000)`)}${column("requests", "payload", (name) => `${name} jsonb not null default '{}'::jsonb`)}${column("requests", "expiresAt", (name) => `${name} timestamptz`)}${column("requests", "remindedAt", (name) => `${name} timestamptz`)}${column("requests", "decidedAt", (name) => `${name} timestamptz`)}${column("requests", "fingerprint", (name) => `${name} text check (${name} is null or ${name} ~ '^[0-9a-f]{64}$')`)}${column("requests", "consumedAt", (name) => `${name} timestamptz`)}
  ${c("createdAt")} timestamptz not null default now()${
    has("consumedAt")
      ? `,
  ${consumedCheck(ctx)}`
      : ""
  }
);${has("fingerprint") ? `\nalter table ${requests} add column if not exists ${c("fingerprint")} text check (${c("fingerprint")} is null or ${c("fingerprint")} ~ '^[0-9a-f]{64}$');` : ""}${has("consumedAt") ? `\nalter table ${requests} add column if not exists ${c("consumedAt")} timestamptz;` : ""}
${tenantless ? `alter table ${requests} alter column ${c("tenant")} drop not null;\n` : ""}drop index if exists ${sqlIdent(ctx.tableName("requests").schema)}.${sqlIdent(`${ctx.tableName("requests").name}_pending_idx`)};
create unique index if not exists ${sqlIdent(`${ctx.tableName("requests").name}_pending_tenant_idx`)} on ${requests} (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("action")}) nulls not distinct where ${c("status")} = 'pending';
create index if not exists ${sqlIdent(`${ctx.tableName("requests").name}_subject_idx`)} on ${requests} (${c("subjectType")}, ${c("subjectId")});
create index if not exists ${sqlIdent(`${ctx.tableName("requests").name}_tenant_idx`)} on ${requests} (${c("tenant")}, ${c("status")}, ${c("createdAt")} desc, ${c("id")} desc);
${lockModuleTable(ctx, "requests", { read: true })}
${renderPolicy(makePolicy({ table: requests, name: ctx.naming.rename("approval_requests_read"), command: "select", roles: ["authenticated"], using: `${linked.length === 0 ? ctx.scope.check(c("tenant"), read) : `(${ctx.scope.check(c("tenant"), read)} and not ${linkedRow(c("subjectType"))})`} or ${c("requestedBy")} = (select auth.uid())` }), { target: requests })}

create table if not exists ${decisions} (
  ${d("id")} uuid primary key default gen_random_uuid(),
  ${d("request")} uuid not null references ${requests} (${c("id")}) on delete cascade,
  ${d("tenant")} ${ctx.idType}${tenantless ? "" : " not null"},
  ${d("step")} integer not null,
  ${d("approver")} uuid,
  ${d("decision")} text not null check (${d("decision")} in ('approved', 'rejected', 'delegated')),${column("decisions", "delegateTo", (name) => `${name} uuid`)}${column("decisions", "comment", (name) => `${name} text check (${name} is null or length(${name}) <= 2000)`)}
  ${d("createdAt")} timestamptz not null default clock_timestamp(),${delegation ? `\n  check ((${d("decision")} = 'delegated') = (${d("delegateTo")} is not null)),` : ""}
  unique (${d("request")}, ${d("step")}, ${d("approver")})
);${appUniqueIndex(ctx, "decisions", ["request", "step", "approver"])}${delegation ? `\ncreate index if not exists ${sqlIdent(`${ctx.tableName("decisions").name}_delegate_idx`)} on ${decisions} (${d("delegateTo")}) where ${d("delegateTo")} is not null;` : ""}
${tenantless ? `alter table ${decisions} alter column ${d("tenant")} drop not null;\n` : ""}${lockModuleTable(ctx, "decisions", { read: true })}
${renderPolicy(makePolicy({ table: decisions, name: ctx.naming.rename("approval_decisions_read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(d("tenant"), read) }), { target: decisions })}
`
    : "";

  const itemsTable = itemsTableSql(ctx, kit, {
    tenantless,
    linked: (type) => linkedRow(type),
    read,
    manage,
    hide: hideRequest,
  });

  const linksTable = linksTableSql(ctx, kit, tenantless);

  return `${schemaPreamble(ctx)}
${tables}
${itemsTable}
${linksTable}
-- The policy a new request snapshots: the approval_floor rows the app declared
-- (most specific first), else options.policies.
create or replace function ${fn("approval_policy")}(subject_type text, action text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select ${declaredPolicy(policyCase(policies))}
$$;
${userGrant(`${fn("approval_policy")}(text, text)`)}

create or replace function ${fn("approval_memo_bump")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform better_supabase.memo_set('approvals.gen', (coalesce(better_supabase.memo_get('approvals.gen'), '0')::bigint + 1)::text);
  return null;
end;
$$;
${triggerGrant(`${fn("approval_memo_bump")}()`)}
${memoTriggers}

create or replace function ${fn("approval_fact")}(tenant ${ctx.idType}, kind text, value text, requester uuid default null)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_key text := 'approvals.f' || md5(format('%s|%s|%s|%s|%s', v_me, approval_fact.tenant, approval_fact.kind, approval_fact.value, approval_fact.requester));
  v_stamp text := statement_timestamp()::text || '/' || coalesce(better_supabase.memo_get('approvals.gen'), '0');
  v_hit text := better_supabase.memo_slot_get(v_key);
  v_result boolean;
begin
  if v_hit is not null and split_part(v_hit, '|', 1) = v_stamp then
    return split_part(v_hit, '|', 2) = 't';
  end if;
  v_result := coalesce(case approval_fact.kind
    when 'role' then ${roleFact}
    when 'team' then ${teamMatch("v_me", factValue, factTenant)}
    when 'manager' then ${managerFact}
    else false
  end, false);
  perform better_supabase.memo_slot_set(v_key, v_stamp || '|' || case when v_result then 't' else 'f' end);
  return v_result;
end;
$$;
${triggerGrant(`${fn("approval_fact")}(${ctx.idType}, text, text, uuid)`)}

-- Whether the caller may decide the request's current step: a named user,
-- a holder of the permission, a member with the role or in the team, or a
-- delegate. The requester can't, unless the policy allows self-approval.${
    provider
      ? `
-- A user the provider's isApprover allows for kind <subject type>.<action>
-- may decide as well, never the requester.`
      : ""
  }
create or replace function ${fn("approval_eligible")}(request ${requests})
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype := approval_eligible.request;
  v_step jsonb;
  v_approvers jsonb;
  v_me uuid := auth.uid();
begin
  if v_req.${c("id")} is null or v_me is null or v_req.${c("status")} <> 'pending' then
    return false;
  end if;
  if exists (
    select 1 from ${decisions} x
    where x.${d("request")} = v_req.${c("id")} and x.${d("step")} = ${stepOf("v_req")} and x.${d("approver")} = v_me
  ) then
    return false;
  end if;${
    has("policy")
      ? `
  if coalesce(${policyOf("v_req")} -> 'excludedUserIds', '[]'::jsonb) ? v_me::text then
    return false;
  end if;`
      : ""
  }
  if v_me = v_req.${c("requestedBy")} then
    if ${policyOf("v_req")} ->> 'mode' = 'confirm' then
      return true;
    end if;
    if not coalesce((${policyOf("v_req")} ->> 'selfApproval')::boolean, false)${selfDecidesBy("v_req", "v_me") === undefined ? "" : ` and not ${selfDecidesBy("v_req", "v_me")}`} then
      return false;
    end if;
  end if;${linkedEligible}
  v_step := ${policyOf("v_req")} -> 'steps' -> ${stepOf("v_req")};
  v_approvers := v_step -> 'approvers';
  if ${approverMatch} then
    return true;
  end if;${
    has("policy")
      ? `
  if coalesce((v_step ->> 'escalated')::boolean, false) then
    v_approvers := v_step -> 'escalateTo';
    if ${approverMatch} then
      return true;
    end if;
  end if;`
      : ""
  }
  return ${
    [
      ...(delegation
        ? [
            `exists (
      select 1 from ${decisions} x
      where x.${d("request")} = v_req.${c("id")} and x.${d("step")} = ${stepOf("v_req")}
        and x.${d("decision")} = 'delegated' and x.${d("delegateTo")} = v_me
    ) and ${namedApprover(`v_req.${c("tenant")}`, "v_me")}`,
          ]
        : []),
      ...(provider
        ? [
            `(v_me is distinct from v_req.${c("requestedBy")} and coalesce((${provider.sql}), false))`,
          ]
        : []),
    ].join("\n    or ") || "false"
  };
end;
$$;
${userGrant(`${fn("approval_eligible")}(${requests})`)}

create or replace function ${fn("approval_eligible")}(request_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
begin
  ${loadRecordUnguarded(`select * into v_req from ${requests} r where r.${c("id")} = approval_eligible.request_id;`, "return false;", "guard in function")}
  return ${fn("approval_eligible")}(v_req);
end;
$$;
${userGrant(`${fn("approval_eligible")}(uuid)`)}

-- The pending requests the caller may decide, as a set, for a policy or a list.
-- tenants defaults to the caller's member tenants; outside => true answers the
-- requests outside them instead, tenantless ones included, where only a named
-- user, a delegation${provider ? ", the access provider's isApprover" : ""} or platform staff can make the
-- caller an approver. A policy asks for the member tenants once and for the
-- rest only on rows outside them:
--   id in (select ${fn("approval_eligible_ids_in")}())
--   or ((${c("tenant")} is null or ${c("tenant")} not in (select ${ctx.scope.members()}))
--     and id in (select ${fn("approval_eligible_ids_in")}(outside => true)))
-- Postgres evaluates each set once per statement, not once per row. It applies
-- the rules of approval_eligible as joins over the pending requests (each
-- permission is checked once through the tenants the caller holds it in${provider ? ", the provider's isApprover once per distinct set of arguments or isApproverMany once" : ""}),
-- and a parity test keeps the two in step. It is PL/pgSQL so the body may name
-- tables a later module creates.
create or replace function ${fn("approval_eligible_ids_in")}(tenants ${ctx.idType}[] default null, outside boolean default false)
returns setof uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenants ${ctx.idType}[] := coalesce(approval_eligible_ids_in.tenants, array(select ${ctx.scope.members()}));
begin
  if coalesce(approval_eligible_ids_in.outside, false) then
    return query
    ${eligibleIdsBody(`(r.${c("tenant")} is null or r.${c("tenant")} <> all (v_tenants))`)};
  else
    return query
    ${eligibleIdsBody(`r.${c("tenant")} = any (v_tenants)`)};
  end if;
end;
$$;
${userGrant(`${fn("approval_eligible_ids_in")}(${ctx.idType}[], boolean)`)}

-- approval_eligible_ids_in for one tenant, or every tenant when null. It runs
-- as the caller; approval_eligible_ids_in reads the requests as the owner. It
-- stays PL/pgSQL: a schema diff drops and recreates a function whose language
-- changes, and app policies that call this one depend on it.
create or replace function ${fn("approval_eligible_ids")}(tenant ${ctx.idType} default null)
returns setof uuid
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if approval_eligible_ids.tenant is not null then
    return query select x from ${fn("approval_eligible_ids_in")}(array[approval_eligible_ids.tenant]) as x;
    return;
  end if;
  return query
  select x from ${fn("approval_eligible_ids_in")}() as x
  union all
  select x from ${fn("approval_eligible_ids_in")}(outside => true) as x;
end;
$$;
${userGrant(`${fn("approval_eligible_ids")}(${ctx.idType})`)}

-- Notifies the current step's approvers (requested, reminder), its fallback
-- approvers (escalated), a delegate (delegated) or the requester (approved,
-- rejected, expired).
create or replace function ${fn("approval_notify")}(request_id uuid, kind text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
  v_approvers jsonb;
  v_permission text;
  v_recipients uuid[] := '{}';
  v_claims text;${notifyBody.includes("v_note") ? "\n  v_note jsonb;\n  v_hook regprocedure;\n  v_extra jsonb;" : ""}
begin${notifyBody}
end;
$$;
revoke execute on function ${fn("approval_notify")}(uuid, text) from public, anon, authenticated;

-- Runs what the final approval unlocks: the policy's state-machine
-- transition or job, or the grant or decision of the module that filed it.
create or replace function ${fn("approval_finalize")}(request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
  v_run jsonb;
begin
  select * into v_req from ${requests} r where r.${c("id")} = approval_finalize.request_id;
  v_run := ${policyOf("v_req")} -> 'run';${transitionRun}${queueRun}${contributedRun}
  ${record("approval.approved", "v_req", true)}
  perform ${fn("approval_notify")}(v_req.${c("id")}, 'approved');
end;
$$;
revoke execute on function ${fn("approval_finalize")}(uuid) from public, anon, authenticated;

-- Files a request under an explicit policy snapshot. request_approval and
-- the access-requests module call it after their own checks. requested_by
-- defaults to the caller. on_behalf names requested_by as the subject's
-- owner: null then means an owner without a login, never the caller, so a
-- member who files for that owner can still decide the request.
drop function if exists ${fn("open_approval")}(${ctx.idType}, text, text, text, jsonb, text, jsonb);
drop function if exists ${fn("open_approval")}(${ctx.idType}, text, text, text, jsonb, text, jsonb, uuid);
create or replace function ${fn("open_approval")}(tenant ${ctx.idType}, subject_type text, subject_id text, action text, policy jsonb, reason text, payload jsonb, requested_by uuid default null, on_behalf boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_req ${requests}%rowtype;
  v_policy jsonb := open_approval.policy;
  v_requester uuid := case when open_approval.on_behalf then open_approval.requested_by else coalesce(open_approval.requested_by, auth.uid()) end;
begin
  ${ctx.hook("before_approval_request", [
    [ctx.idType, "open_approval.tenant"],
    ["text", "open_approval.subject_type"],
    ["text", "open_approval.subject_id"],
    ["text", "open_approval.action"],
  ])}${openRefusals}${allHolders}${pendingCheck}
  ${requireTouched(
    `insert into ${requests} (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("action")}${also("requests", "policy")}, ${c("requestedBy")}${also("requests", "reason")}${also("requests", "payload")}${also("requests", "expiresAt")})
  values (open_approval.tenant, open_approval.subject_type, open_approval.subject_id, open_approval.action${alsoValue("requests", "policy", "v_policy")}, v_requester${alsoValue("requests", "reason", "open_approval.reason")}${alsoValue("requests", "payload", "coalesce(open_approval.payload, '{}'::jsonb)")}${has("expiresAt") ? `,\n    case when open_approval.policy ->> 'expiresIn' is not null then now() + (open_approval.policy ->> 'expiresIn')::interval end` : ""})
  ${pendingConflict}returning * into v_req;`,
    pending,
  )}${filled}
  ${record("approval.requested", "v_req", true)}
  perform ${fn("approval_notify")}(v_req.${c("id")}, 'requested');
  ${ctx.hook("after_approval_request", [["uuid", `v_req.${c("id")}`]])}
  return ${json("v_req")};
end;
$$;
revoke execute on function ${fn("open_approval")}(${ctx.idType}, text, text, text, jsonb, text, jsonb, uuid, boolean) from public, anon, authenticated;
${linked.length === 0 ? "" : settleSql(ctx, kit)}
${approvalsTenantSql(ctx, {
  json,
  record,
  notFound,
  subjectWrite: subjectAccess(
    {
      type: "request_approval.subject_type",
      id: "request_approval.subject_id",
      tenant: "request_approval.tenant",
    },
    "write",
  ),
  permissions: { read, request, manage },
  extras,
  blockFiled: contributed
    .filter((each) => each.filedBy === "block")
    .map((each) => each.subject),
  blockPolicies: contributed
    .filter(
      (each): each is typeof each & { readonly policy: string } =>
        each.filedBy === "block" && each.policy !== undefined,
    )
    .map((each) => ({
      subject: each.subject,
      action: each.action ?? "approve",
      policy: each.policy,
    })),
})}

${decideSql(ctx, kit)}

${itemsSql(ctx, kit, { tenantless, linked: (type) => linkedRow(type), read, manage, hide: hideRequest })}

${linksSql(ctx, kit)}

-- Hands the caller's place on the current step to another user.
-- @bsb-human-only
create or replace function ${fn("delegate_approval")}(request_id uuid, to_user uuid, comment text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_req ${requests}%rowtype;
begin${
    delegation
      ? `${commentRefusal("delegate_approval.comment")}
  ${loadRecord(`select * into v_req from ${requests} r where r.${c("id")} = delegate_approval.request_id for update;`, notFound, hideRequest("v_req"))}
  if v_req.${c("status")} <> 'pending' then
    ${fail("APPROVAL_CLOSED", "this request is no longer pending", "22023")}
  end if;
  if not ${fn("approval_eligible")}(v_req.${c("id")}) then
    ${fail("APPROVAL_FORBIDDEN", "not an approver for this step")}
  end if;${
    linked.length === 0
      ? ""
      : `
  if ${linkedRow(`v_req.${c("subjectType")}`)} then
    ${fail("APPROVAL_DELEGATE_INVALID", "the module that filed this request decides who approves it", "22023")}
  end if;`
  }
  if delegate_approval.to_user is null or delegate_approval.to_user = auth.uid() or delegate_approval.to_user = v_req.${c("requestedBy")} then
    ${fail("APPROVAL_DELEGATE_INVALID", "delegate to another user than yourself or the requester", "22023")}
  end if;
  if not ${delegateMember} then
    ${fail("APPROVAL_DELEGATE_INVALID", "the delegate is not a member of this organization", "22023")}
  end if;
  insert into ${decisions} (${d("request")}, ${d("tenant")}, ${d("step")}, ${d("approver")}, ${d("decision")}, ${d("delegateTo")}${also("decisions", "comment")})
  values (v_req.${c("id")}, v_req.${c("tenant")}, ${stepOf("v_req")}, auth.uid(), 'delegated', delegate_approval.to_user${alsoValue("decisions", "comment", "delegate_approval.comment")});
  ${record("approval.delegated", "v_req", true)}
  perform ${fn("approval_notify")}(v_req.${c("id")}, 'delegated');
  return ${json("v_req")};`
      : `
  ${fail("APPROVAL_DELEGATION_UNSUPPORTED", "this approval decisions table has no delegate column", "22023")}`
  }
end;
$$;
${userGrant(`${fn("delegate_approval")}(uuid, uuid, text)`)}

-- reason (up to 500 characters) goes into the audit entry, so a system that
-- cancels requests on the user's behalf, such as an agent session that ended,
-- says why.
drop function if exists ${fn("cancel_approval")}(uuid);
create or replace function ${fn("cancel_approval")}(request_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
begin
  ${loadRecord(`select * into v_req from ${requests} r where r.${c("id")} = cancel_approval.request_id for update;`, notFound, hideRequest("v_req"))}
  if not (${SERVICE_CALLER} or coalesce(v_req.${c("requestedBy")} = auth.uid(), false) or ${ctx.can("tenant", `v_req.${c("tenant")}`, manage)}) then
    ${fail("APPROVAL_FORBIDDEN", "only the requester or a manager can cancel this request")}
  end if;
  if v_req.${c("status")} <> 'pending' then
    ${fail("APPROVAL_CLOSED", "this request is no longer pending", "22023")}
  end if;
  update ${requests} r set ${c("status")} = 'cancelled'${decided}
    where r.${c("id")} = v_req.${c("id")} returning * into v_req;
  ${record("approval.cancelled", "v_req", true, `left(nullif(btrim(cancel_approval.reason), ''), 500)`)}${contributedCancel}
  return ${json("v_req")};
end;
$$;
${userGrant(`${fn("cancel_approval")}(uuid, text)`)}

-- Cancels every pending request a member filed in one organization, such as
-- when they leave it or SCIM deprovisions them. Returns how many went.
-- Service role only; the trigger below calls it when a membership goes.
create or replace function ${fn("cancel_approvals_for")}(member uuid, tenant ${ctx.idType})
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
  v_count integer := 0;
begin
  for v_req in
    update ${requests} r set ${c("status")} = 'cancelled'${decided}
    where r.${c("id")} in (
      select x.${c("id")} from ${requests} x
      where x.${c("tenant")} = cancel_approvals_for.tenant
        and x.${c("requestedBy")} = cancel_approvals_for.member
        and x.${c("status")} = 'pending'
      for update
    )
    returning r.*
  loop
    ${record("approval.cancelled", "v_req", true, "'the requester left the organization'")}${contributedCancel}
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
${serviceGrant(`${fn("cancel_approvals_for")}(uuid, ${ctx.idType})`)}

create or replace function ${fn("cancel_departed_approvals")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform ${fn("cancel_approvals_for")}(old.${memberUser}, old.${memberTenant});
  return null;
end;
$$;
${triggerGrant(`${fn("cancel_departed_approvals")}()`)}
drop trigger if exists ${ctx.trigger("approvals_member_removed")} on ${memberTable};
create trigger ${ctx.trigger("approvals_member_removed")} after delete on ${memberTable}
  for each row execute function ${fn("cancel_departed_approvals")}();

create or replace function ${fn("get_approval")}(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
begin
  ${loadRecord(
    `select * into v_req from ${requests} r where r.${c("id")} = get_approval.request_id;`,
    notFound,
    `if not (${SERVICE_CALLER} or coalesce(v_req.${c("requestedBy")} = auth.uid(), false) or ${fn("approval_eligible")}(v_req.${c("id")})
    or (${ctx.can("tenant", `v_req.${c("tenant")}`, read)} and ${readable("v_req")})) then
    ${notFound}
  end if;`,
  )}
  return ${json("v_req")} || jsonb_build_object(
    'canDecide', ${fn("approval_eligible")}(v_req.${c("id")}),
    'decisions', coalesce((
      select jsonb_agg(jsonb_build_object('id', x.${d("id")}, 'step', x.${d("step")}, 'approver', x.${d("approver")}, 'decision', x.${d("decision")}, 'delegateTo', ${or("decisions", "x", "delegateTo")}, 'comment', ${or("decisions", "x", "comment")}, 'createdAt', x.${d("createdAt")}) order by x.${d("createdAt")}, x.${d("id")})
      from ${decisions} x where x.${d("request")} = v_req.${c("id")}
    ), '[]'::jsonb),
    'items', ${itemsOf(ctx, `v_req.${c("id")}`)}
  );
end;
$$;
${userGrant(`${fn("get_approval")}(uuid)`)}

-- Many requests with their decisions and items in one read, in the order
-- requested. A request that is missing or that the caller cannot read is left
-- out instead of failing the batch.
create or replace function ${fn("get_approvals")}(request_ids uuid[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return (
    select coalesce(jsonb_agg(${json("r")} || jsonb_build_object(
      'canDecide', ${fn("approval_eligible")}(r.${c("id")}),
      'decisions', coalesce((
        select jsonb_agg(jsonb_build_object('id', x.${d("id")}, 'step', x.${d("step")}, 'approver', x.${d("approver")}, 'decision', x.${d("decision")}, 'delegateTo', ${or("decisions", "x", "delegateTo")}, 'comment', ${or("decisions", "x", "comment")}, 'createdAt', x.${d("createdAt")}) order by x.${d("createdAt")}, x.${d("id")})
        from ${decisions} x where x.${d("request")} = r.${c("id")}
      ), '[]'::jsonb),
      'items', ${itemsOf(ctx, `r.${c("id")}`)}
    ) order by array_position(get_approvals.request_ids, r.${c("id")})), '[]'::jsonb)
    from ${requests} r
    where r.${c("id")} = any (get_approvals.request_ids)
      and (${SERVICE_CALLER} or coalesce(r.${c("requestedBy")} = auth.uid(), false) or ${fn("approval_eligible")}(r.${c("id")})
        or (${ctx.can("tenant", `r.${c("tenant")}`, read)} and ${readable("r")}))
  );
end;
$$;
${userGrant(`${fn("get_approvals")}(uuid[])`)}

-- assigned: only requests whose current step the caller can decide. Newest
-- first; before and before_id (the last row's createdAt and id) page back.
drop function if exists ${fn("list_approvals")}(${ctx.idType}, text, boolean, text, text, integer, timestamptz);
create or replace function ${fn("list_approvals")}(tenant ${ctx.idType}, status text default 'pending', assigned boolean default false, subject_type text default null, subject_id text default null, page_size integer default 50, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
  v_read boolean := ${SERVICE_CALLER} or ${ctx.can("tenant", "list_approvals.tenant", read)};
begin
  select coalesce(jsonb_agg(t.j order by t.at desc, t.id desc), '[]'::jsonb) into v_rows
  from (
    select ${json("x")} as j, x.${c("createdAt")} as at, x.${c("id")} as id
    from ${requests} x
    where ${tenantless ? `(x.${c("tenant")} = list_approvals.tenant or (list_approvals.tenant is null and x.${c("tenant")} is null))` : `x.${c("tenant")} = list_approvals.tenant`}
      and (list_approvals.status is null or ${asText(ctx, "requests", `x.${c("status")}`)} = list_approvals.status)
      and (list_approvals.subject_type is null or x.${c("subjectType")} = list_approvals.subject_type)
      and (list_approvals.subject_id is null or x.${c("subjectId")} = list_approvals.subject_id)
      and ${keysetBefore(`x.${c("createdAt")}`, `x.${c("id")}`, "list_approvals.before", "list_approvals.before_id")}
      and case
        when list_approvals.assigned then x.${c("id")} in (select ${fn("approval_eligible_ids")}(list_approvals.tenant))
        else x.${c("requestedBy")} = auth.uid() or (v_read and (${SERVICE_CALLER} or ${readable("x")})) or x.${c("id")} in (select ${fn("approval_eligible_ids")}(list_approvals.tenant))
      end
    order by x.${c("createdAt")} desc, x.${c("id")} desc
    limit ${pageSize("list_approvals.page_size", 50, 200)}
  ) t;
  return v_rows;
end;
$$;
${userGrant(`${fn("list_approvals")}(${ctx.idType}, text, boolean, text, text, integer, timestamptz, uuid)`)}

-- The requests of an organization as a keyset page (ADR 0749, 0949), newest
-- first. filters is { status, subjectType, subjectId, action (each a value or
-- a list of them), assigned (only requests the caller can decide), sort,
-- direction, facet, count, limit, after, paged, total, totalCap }. The
-- caller sees the same requests list_approvals shows.
create or replace function ${fn("page_approvals")}(tenant ${ctx.idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_approvals.filters, '{}'::jsonb);
  v_read boolean := ${SERVICE_CALLER} or ${ctx.can("tenant", "page_approvals.tenant", read)};
  ${listDeclare(pageList)}
begin
  if jsonb_typeof(v_filters) <> 'object' then
    ${fail("APPROVAL_INVALID", "filters must be an object", "22023")}
  end if;
  ${listBody(pageList)}
end;
$$;
${userGrant(`${fn("page_approvals")}(${ctx.idType}, jsonb)`)}

-- Whether the subject's latest request for the action was approved, among
-- the requests of the caller's member tenants (tenantless ones included).
create or replace function ${fn("is_approved")}(subject_type text, subject_id text, action text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select x.${c("status")}::text in ('approved', 'consumed') from ${requests} x
    where x.${c("subjectType")} = is_approved.subject_type and x.${c("subjectId")} = is_approved.subject_id and x.${c("action")} = is_approved.action
      and (${SERVICE_CALLER} or x.${c("tenant")} is null or x.${c("tenant")} = any(array(select ${ctx.scope.members()})))
    order by x.${c("createdAt")} desc limit 1
  ), false)
$$;
${userGrant(`${fn("is_approved")}(text, text, text)`)}

-- Closes pending requests past expires_at. Run it from pg_cron:
--   select cron.schedule('expire-approvals', '*/15 * * * *', 'select ${fn("expire_approvals")}()');
create or replace function ${fn("expire_approvals")}(max_requests integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
  v_count integer := 0;
begin${
    has("expiresAt")
      ? `
  for v_req in
    update ${requests} r set ${c("status")} = 'expired'${decided}
    where r.${c("id")} in (
      select x.${c("id")} from ${requests} x
      where x.${c("status")} = 'pending' and x.${c("expiresAt")} <= now()
      order by x.${c("expiresAt")}
      limit greatest(coalesce(expire_approvals.max_requests, 500), 1)
      for update skip locked
    )
    returning r.*
  loop
    ${record("approval.expired", "v_req", false)}
    perform ${fn("approval_notify")}(v_req.${c("id")}, 'expired');${contributedExpire}
    v_count := v_count + 1;
  end loop;`
      : ""
  }
  return v_count;
end;
$$;
${serviceGrant(`${fn("expire_approvals")}(integer)`)}

-- Reminds the approvers of requests pending longer than \`after\`, once per
-- \`after\`. Run it from pg_cron like expire_approvals.
create or replace function ${fn("remind_approvals")}(after interval default interval '1 day', max_requests integer default 200)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin${
    has("remindedAt")
      ? `
  for v_id in
    update ${requests} r set ${c("remindedAt")} = now()
    where r.${c("id")} in (
      select x.${c("id")} from ${requests} x
      where x.${c("status")} = 'pending'${has("expiresAt") ? `\n        and (x.${c("expiresAt")} is null or x.${c("expiresAt")} > now())` : ""}
        and x.${c("createdAt")} <= now() - remind_approvals.after
        and (x.${c("remindedAt")} is null or x.${c("remindedAt")} <= now() - remind_approvals.after)
      order by x.${c("createdAt")}
      limit greatest(coalesce(remind_approvals.max_requests, 200), 1)
      for update skip locked
    )
    returning r.${c("id")}
  loop
    perform ${fn("approval_notify")}(v_id, 'reminder');
    v_count := v_count + 1;
  end loop;`
      : ""
  }
  return v_count;
end;
$$;
${serviceGrant(`${fn("remind_approvals")}(interval, integer)`)}

${stepUsersSql(ctx, layout, policyKit)}
${policyTestSql(ctx, layout, policyKit)}
${digestSql(ctx, policyKit)}
${escalateSql(kit)}
${subjectCascades(ctx, subjects, `delete from ${requests} r where r.${c("subjectType")} = v_type and r.${c("subjectId")} = v_id;`)}
`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  return [
    ...approvalsContract(
      extraFieldsArg(ctx.extraColumns("requests", REQUEST_KEYS)).contract,
    ),
    ...approvalItemsContract(),
    ...approvalLinksContract(),
    ...approvalsTenantContract(ctx),
    ...policyTestContract,
  ];
}

const CONTRIBUTES: BlockContributes = {
  housekeeping: (own) => [
    {
      job: own.fnName("expire_approvals"),
      function: own.fn("expire_approvals"),
      every: "15 minutes",
    },
    {
      job: own.fnName("send_approval_digest"),
      function: own.fn("send_approval_digest"),
      every: "1 day",
    },
  ],
  subjects: (own) => {
    const r = (column: string): string => `r.${own.col("requests", column)}`;

    return [
      {
        work: `select 'approval'::text, ${r("subjectType")}::text, ${r("subjectId")}::text, ${r("id")}::text, null::text,
      ${r("createdAt")}
    from ${own.table("requests")} r
    where ${r("status")} = 'pending'${own.has("requests", "expiresAt") ? `\n      and (${r("expiresAt")} is null or ${r("expiresAt")} > now())` : ""}
      and ${myWorkTenant(r("tenant"))}
      and ${own.fn("approval_eligible")}(r)`,
      },
    ];
  },
};

export const APPROVALS: BlockSqlDefinition = {
  contributes: CONTRIBUTES,
  name: "approvals",
  scopes: ["tenant"],
  title: "Approvals",
  description:
    "Approval requests with steps per subject type and action: approvers by permission, role, team, user or the requester's manager, a required count, delegation, expiry and reminders. Tenants tighten the configured policies with conditions and a confirm or authorize mode, and an approval is consumed once against a request fingerprint. The final approval runs a state-machine transition or a job.",
  requires: ["memberships", "permissions", "housekeeping"],
  integrates: [
    "outbox",
    "audit",
    "notifications",
    "queue",
    "drive",
    "teams",
    "state-machine",
    "employees",
    "automations",
    "mfa",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  version: 8,
  names: APPROVALS_NAMES,
  contract,
  build,
  tests: approvalTests,
};
