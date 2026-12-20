import type { BlockSqlContext } from "../context.ts";
import type { RecordOwner } from "./record-owner.ts";

import { sqlFunction } from "../builders.ts";
import { loadRecord } from "../record-guard.ts";
import { conflict, fail, SERVICE_CALLER } from "../shared.ts";
import { hasActiveManager, otherDecider } from "./approvals-tenant.ts";
import { deciderCall, managerDecides } from "./direct-approver.ts";
import { leavePolicyOf, leaveSelfDecideSteps } from "./leave-contract.ts";

export interface LeaveDecisionsOptions {
  readonly ctx: BlockSqlContext;
  readonly owner: RecordOwner;
  readonly approvals: BlockSqlContext | undefined;
  readonly statusMode: boolean;
  readonly rejections: boolean;
  readonly requests: string;
  readonly q: (column: string) => string;
  readonly fn: (name: string) => string;
  readonly approve: string;
  readonly decision: (column: string, value: string) => string;
  readonly pendingIn: (alias: string, approval: string) => string;
  readonly requestRecord: (
    event: string,
    row: string,
    summary: string,
  ) => string;
  readonly requestJson: (
    row: string,
    approval: string,
    statusExpr?: string,
  ) => string;
  readonly forbidden: (message: string) => string;
  readonly invalid: (message: string) => string;
}

/**
 * Emits `leave_approval_decided`, `leave_self_decides`,
 * `leave_request_self_decides` and `decide_leave_request`.
 */
export function leaveDecisionFunctionsSql(options: LeaveDecisionsOptions): {
  readonly decidedFunction: string;
  readonly selfDecides: string;
  readonly decide: string;
} {
  const {
    ctx,
    owner,
    approvals,
    statusMode,
    rejections,
    requests,
    q,
    fn,
    approve,
    decision,
    pendingIn,
    requestRecord,
    requestJson,
    forbidden,
    invalid,
  } = options;

  const decidedFunction =
    approvals === undefined
      ? ""
      : `\n${sqlFunction({
          comment: `-- Stamps the final decision of a request's approval on the request, as
-- decide_leave_request does without approvals: approved books the leave,
-- rejected and cancelled close it. Approvals calls it from its own definer
-- functions, so it runs as their owner; it isn't granted to anyone.`,
          name: fn("leave_approval_decided"),
          args: "request_id uuid, decision text, note text, decided_by uuid",
          returns: "void",
          language: "plpgsql",
          security: "invoker",
          body: `declare
  v_row ${requests}%rowtype;
begin
  if leave_approval_decided.decision = 'approved' then
    perform ${fn("approve_leave_request")}(leave_approval_decided.request_id);${
      ctx.has("requests", "decidedBy") || ctx.has("requests", "decisionNote")
        ? `
    update ${requests} x set ${q("updatedAt")} = now()${decision("decidedBy", "leave_approval_decided.decided_by")}${decision("decisionNote", "nullif(trim(leave_approval_decided.note), '')")}
      where x.${q("id")} = leave_approval_decided.request_id and x.${q("approvedAt")} is not null and x.${q("cancelledAt")} is null;`
        : ""
    }
  elsif leave_approval_decided.decision = 'rejected' then
    update ${requests} x set ${q("updatedAt")} = now()${decision("rejectedAt", "now()")}${decision("decidedBy", "leave_approval_decided.decided_by")}${decision("decisionNote", "nullif(trim(leave_approval_decided.note), '')")}
      where x.${q("id")} = leave_approval_decided.request_id and x.${q("approvedAt")} is null and x.${q("cancelledAt")} is null
      returning * into v_row;
    if found then
      ${requestRecord("leave_request.rejected", "v_row", "rejected leave")}
    end if;
  elsif leave_approval_decided.decision = 'cancelled' then
    update ${requests} x set ${q("cancelledAt")} = now()${decision("cancelledBy", "leave_approval_decided.decided_by")}, ${q("updatedAt")} = now()
      where x.${q("id")} = leave_approval_decided.request_id and x.${q("approvedAt")} is null and x.${q("cancelledAt")} is null
      returning * into v_row;
    if found then
      ${requestRecord("leave_request.cancelled", "v_row", "cancelled leave")}
    end if;
  end if;
end;`,
          access: {
            kind: "internal",
            signature: `${fn("leave_approval_decided")}(uuid, text, text, uuid)`,
          },
        })}\n`;

  const manager = managerDecides(ctx, "blocks.leave.options", {
    requester: owner.requester("v_row"),
    tenant: `v_row.${q("tenant")}`,
    ...(ctx.has("requests", "employee")
      ? { employee: `v_row.${q("employee")}::text` }
      : {}),
  });

  const decider = deciderCall(
    ctx,
    "blocks.leave.options",
    "decide_leave_request.request_id",
    { requester: owner.requester("v_row"), tenant: `v_row.${q("tenant")}` },
  );

  // In approvals mode a manager step of the policy decides as well.
  const managerDecidesToo =
    manager !== "" ||
    (!statusMode &&
      leavePolicyOf(ctx).steps.some(
        (step) =>
          step.approvers.manager === true || step.escalateTo?.manager === true,
      ));

  leaveSelfDecideSteps(ctx);

  const top = ctx.flag("selfDecideWhenTopOfChain", false)
    ? otherDecider(ctx, {
        requester: owner.requester("v_row"),
        tenant: `v_row.${q("tenant")}`,
        permission: approve,
        manager: managerDecidesToo,
        chain: decider !== "",
        ...(ctx.has("requests", "employee")
          ? { employee: `v_row.${q("employee")}::text` }
          : {}),
      })
    : "";

  if (
    top === undefined ||
    (top !== "" &&
      !(ctx.installed("employees") && ctx.of("employees").mode !== "custom"))
  ) {
    throw new TypeError(
      "blocks.leave.options.selfDecideWhenTopOfChain needs the employees block's tables",
    );
  }

  if (
    top !== "" &&
    ((ctx.modules.permissions?.model === "custom" &&
      ctx.modules.permissions.functions?.canUser === undefined) ||
      ctx.providerCallerOnly === true)
  ) {
    throw new TypeError(
      "blocks.leave.options.selfDecideWhenTopOfChain needs an access model that answers for other users (blocks.permissions.functions.canUser, or the provider's idsWithFor and isPlatformFor) to find the other approvers",
    );
  }

  const self =
    top === ""
      ? ""
      : ` or ${fn("leave_request_self_decides")}(v_row.${q("id")})`;

  const ownTop = otherDecider(ctx, {
    requester: "auth.uid()",
    tenant: "leave_self_decides.tenant",
    permission: approve,
    manager: managerDecidesToo,
    chain: decider !== "",
  });

  const above = hasActiveManager(ctx, {
    requester: owner.requester("v_row"),
    tenant: `v_row.${q("tenant")}`,
    ...(ctx.has("requests", "employee")
      ? { employee: `v_row.${q("employee")}::text` }
      : {}),
  });

  const ownAbove = hasActiveManager(ctx, {
    requester: "auth.uid()",
    tenant: "leave_self_decides.tenant",
  });

  const selfDecides =
    top === ""
      ? ""
      : `\n${sqlFunction({
          comment: `-- Whether the caller decides their own leave in the tenant: they hold the
-- approve permission, and nobody else can decide it or they have no active
-- manager up their reporting chain. Apps show the rule with it.`,
          name: fn("leave_self_decides"),
          args: `tenant ${ctx.idType}`,
          returns: "boolean",
          language: "sql",
          volatility: "stable",
          security: "definer",
          body: `  select auth.uid() is not null and coalesce(${ctx.can("tenant", "leave_self_decides.tenant", approve)}, false) and (not ${ownTop ?? "true"} or not ${ownAbove ?? "true"})`,
          access: {
            kind: "user",
            signature: `${fn("leave_self_decides")}(${ctx.idType})`,
          },
        })}\n\n${sqlFunction({
          comment: `-- Whether the caller decides this leave request as its requester: they hold the
-- approve permission, and nobody else can decide it or they have no active
-- manager up their reporting chain. decide_leave_request uses it, and apps
-- show the rule with it.`,
          name: fn("leave_request_self_decides"),
          args: "request_id uuid",
          returns: "boolean",
          language: "sql",
          volatility: "stable",
          security: "definer",
          body: `  select coalesce((
    select coalesce(${owner.requester("v_row")} = auth.uid(), false) and coalesce(${ctx.can("tenant", `v_row.${q("tenant")}`, approve)}, false) and (not ${top} or not ${above ?? "true"})
    from ${requests} v_row where v_row.${q("id")} = leave_request_self_decides.request_id
  ), false)`,
          access: {
            kind: "user",
            signature: `${fn("leave_request_self_decides")}(uuid)`,
          },
        })}\n`;

  const decide = `${selfDecides}\n${sqlFunction({
    comment: `-- Approves or rejects a pending request without the approvals block, as the
-- service role or an approver who didn't ask; approval books the leave.${manager ? "\n-- The requester's manager decides as well (options.approver)." : ""}${decider ? "\n-- So does a caller the app's options.decider function accepts." : ""}${top ? "\n-- A requester with the approve permission decides their own request when\n-- nobody else can decide it or no active manager is above them\n-- (options.selfDecideWhenTopOfChain)." : ""}`,
    drops: [
      `drop function if exists ${fn("decide_leave_request")}(uuid, boolean, text);`,
    ],
    name: fn("decide_leave_request"),
    args: "request_id uuid, approved boolean, note text default null, decided_by uuid default null",
    returns: "jsonb",
    language: "plpgsql",
    security: "definer",
    body: `declare
  v_row ${requests}%rowtype;
begin
  ${loadRecord(
    `select * into v_row from ${requests} x where x.${q("id")} = decide_leave_request.request_id for update;`,
    fail("LEAVE_REQUEST_NOT_FOUND", "leave request not found", "P0002"),
    `if not (${SERVICE_CALLER} or ((${ctx.can("tenant", `v_row.${q("tenant")}`, approve)}${manager}${decider}) and ${owner.requester("v_row")} is distinct from auth.uid())${self}) or (decide_leave_request.decided_by is not null and (not ${SERVICE_CALLER} and decide_leave_request.decided_by is distinct from auth.uid() or decide_leave_request.decided_by = ${owner.requester("v_row")})) then
    ${forbidden("not allowed to decide this leave request; only the service role decides for another user, never for the requester")}
  end if;`,
  )}
  if not (${pendingIn("v_row", "")}) then
    ${conflict("LEAVE_REQUEST_CLOSED", "this leave request was already decided or cancelled")}
  end if;
  if decide_leave_request.approved is null then
    ${invalid("approved must be true or false")}
  end if;
  if decide_leave_request.approved then
    perform ${fn("approve_leave_request")}(v_row.${q("id")});
    update ${requests} x set ${q("updatedAt")} = now()${decision("decidedBy", "coalesce(decide_leave_request.decided_by, auth.uid())")}${decision("decisionNote", "nullif(trim(decide_leave_request.note), '')")}
      where x.${q("id")} = v_row.${q("id")}
      returning * into v_row;
  else${
    rejections
      ? `
    update ${requests} x set ${q("rejectedAt")} = now(), ${q("updatedAt")} = now()${decision("decidedBy", "coalesce(decide_leave_request.decided_by, auth.uid())")}${decision("decisionNote", "nullif(trim(decide_leave_request.note), '')")}
      where x.${q("id")} = v_row.${q("id")}
      returning * into v_row;
    ${requestRecord("leave_request.rejected", "v_row", "rejected leave")}`
      : `
    ${fail("LEAVE_REJECTION_UNSUPPORTED", "this leave requests table has no rejected_at column", "22023")}`
  }
  end if;
  return ${requestJson("v_row", "")};
end;`,
    access: {
      kind: "user",
      signature: `${fn("decide_leave_request")}(uuid, boolean, text, uuid)`,
    },
  })}\n`;

  return { decidedFunction, selfDecides, decide };
}
