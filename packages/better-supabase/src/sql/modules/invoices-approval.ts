import type { InvoicesEvents } from "../../blocks/invoices/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
} from "../context.ts";
import type { ApprovalContribution } from "../contributions.ts";
import type { CollectionHelpers } from "./invoices-collections.ts";
import type { InvoiceNames } from "./invoices-names.ts";
import type { BlockSqlOperations } from "./permissions-model.ts";

import { sqlString } from "../../core/template.ts";
import { subjectUuid } from "../contributions.ts";
import { hasLegalEntityColumn } from "../numbering-sql.ts";
import { conflict, fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { policyOf, policySnapshot } from "./approvals-policies.ts";
import { otherDecider } from "./approvals-tenant.ts";
import { appFunction } from "./direct-approver.ts";
import { invoiceTemplatesOn } from "./invoices-templates.ts";
import { OPERATIONS } from "./permissions-model.ts";

/** The subject type of a purchase invoice the approvals block decides. */
const PURCHASE_INVOICE_SUBJECT = "purchase_invoice";

/** Optional columns on `invoices` used by purchase invoice approvals. */
export const PURCHASE_APPROVAL_COLUMNS = [
  "approval",
  "submittedAt",
  "submittedBy",
  "submittedIssuedOn",
  "submittedDueOn",
  "rejectionReason",
] as const;

const INVOICE = [
  "organizationId",
  "invoiceId",
  "subjectType",
  "subjectId",
  "identifier",
] as const;

/** The events purchase invoice approval records. */
export const APPROVAL_EVENTS: BlockSqlEvents<InvoicesEvents> = {
  "purchase_invoice.submitted": {
    subject: "invoices",
    payload: [...INVOICE, "approvalId", "issuedOn", "dueOn"],
  },
  "purchase_invoice.approved": {
    subject: "invoices",
    payload: [...INVOICE, "approvalId"],
  },
  "purchase_invoice.rejected": {
    subject: "invoices",
    payload: [...INVOICE, "reason"],
  },
  "purchase_invoice.withdrawn": { subject: "invoices", payload: [...INVOICE] },
};

/** What approval adds to the invoice names. */
export interface ApprovalNames {
  /** `invoices.approve`: approves a submitted purchase invoice. */
  readonly approve: string;
}

export function approvalNames(
  ctx: BlockSqlContext,
  keys: BlockSqlOperations<"invoices">,
): ApprovalNames {
  return { approve: ctx.permission("approve", keys.approve) };
}

/**
 * Whether draft purchase invoices go through the `approvals` block before
 * issuance (`options.standaloneApprovals`).
 */
export function purchaseStandaloneApprovals(ctx: BlockSqlContext): boolean {
  const on = ctx.flag("standaloneApprovals", false);

  if (!on) {
    if (ctx.text("approvalRequired", "") !== "") {
      throw new TypeError(
        "blocks.invoices.options.approvalRequired needs standaloneApprovals",
      );
    }

    if (ctx.flag("tenantPolicyOnly", false)) {
      throw new TypeError(
        "blocks.invoices.options.tenantPolicyOnly needs standaloneApprovals",
      );
    }

    return false;
  }

  if (!ctx.has("invoices", "direction")) {
    throw new TypeError(
      "blocks.invoices.options.standaloneApprovals needs columns.invoices.direction",
    );
  }

  if (!ctx.installed("approvals")) {
    throw new TypeError(
      "blocks.invoices.options.standaloneApprovals needs the approvals block",
    );
  }

  if (!ctx.has("invoices", "approval")) {
    throw new TypeError(
      "blocks.invoices.options.standaloneApprovals needs columns.invoices.approval",
    );
  }

  return true;
}

/**
 * `options.policy` for purchase invoices, or one step for holders of
 * `invoices.approve`.
 */
function purchaseInvoicePolicy(ctx: BlockSqlContext): string {
  const policy = policyOf(
    PURCHASE_INVOICE_SUBJECT,
    "approve",
    ctx.option("policy") ?? {
      steps: [
        {
          approvers: {
            permission: ctx.permissionKey(
              "approve",
              OPERATIONS["invoices.approve"],
            ),
          },
        },
      ],
    },
    "blocks.invoices.options.policy",
  );

  if (policy.run !== undefined) {
    throw new TypeError(
      "blocks.invoices.options.policy.run is not allowed; the final approval issues the purchase invoice",
    );
  }

  return policySnapshot(policy);
}

/** The `approvals` contribution when `standaloneApprovals` is on. */
export function purchaseApprovalContributions(
  own: BlockSqlContext,
): readonly ApprovalContribution[] {
  if (!purchaseStandaloneApprovals(own)) {
    return [];
  }

  return [
    {
      subject: PURCHASE_INVOICE_SUBJECT,
      access: "declared",
      filedBy: "block",
      policy: purchaseInvoicePolicy(own),
      approve: ({ id, subjectId, comment, approver }) =>
        `perform ${own.fn("purchase_invoice_approval_decided")}(${subjectUuid(subjectId)}, ${id}, true, ${comment}, ${approver});`,
      reject: ({ id, subjectId, comment, approver }) =>
        `perform ${own.fn("purchase_invoice_approval_decided")}(${subjectUuid(subjectId)}, ${id}, false, ${comment}, ${approver});`,
      cancel: ({ id, subjectId }) =>
        `perform ${own.fn("purchase_invoice_approval_cancelled")}(${subjectUuid(subjectId)}, ${id});`,
      expire: ({ id, subjectId }) =>
        `perform ${own.fn("purchase_invoice_approval_cancelled")}(${subjectUuid(subjectId)}, ${id});`,
    },
  ];
}

/**
 * Refuses mutations on a draft purchase invoice that is locked by a pending
 * approval request.
 */
export function purchaseApprovalLockedGuard(
  ctx: BlockSqlContext,
  row: string,
): string {
  if (!purchaseStandaloneApprovals(ctx)) {
    return "";
  }

  return `
  if ${row}.${ctx.col("invoices", "approval")} is not null then
    ${fail("INVOICE_APPROVAL_LOCKED", "this purchase invoice is waiting for approval; withdraw it before changing it", "55000")}
  end if;`;
}

/**
 * Refuses direct `issue_invoice` on a purchase invoice when
 * `standaloneApprovals` is on; callers must use `submit_purchase_invoice`.
 */
export function purchaseApprovalIssueGuard(
  ctx: BlockSqlContext,
  row: string,
  isInvoiceKind: string,
): string {
  if (!purchaseStandaloneApprovals(ctx)) {
    return "";
  }

  return `
  if ${row}.${ctx.col("invoices", "direction")} = 'purchase' and ${isInvoiceKind} then
    ${fail("INVOICE_APPROVAL_REQUIRED", "submit this purchase invoice for approval instead of issuing it directly", "55000")}
  end if;`;
}

/**
 * `submit_purchase_invoice`, `withdraw_purchase_invoice` and the private
 * approval callbacks bound to the current request.
 */
export function approvalSql(
  ctx: BlockSqlContext,
  n: InvoiceNames,
  h: CollectionHelpers,
): string {
  if (!purchaseStandaloneApprovals(ctx)) {
    return "";
  }

  const approvals = ctx.of("approvals");
  const { fn, t } = n;
  const { i } = h;
  const has = (column: string): boolean => ctx.has("invoices", column);
  const policy = purchaseInvoicePolicy(ctx);

  const tenantPolicyOnly = ctx.flag("tenantPolicyOnly", false);

  const required = appFunction(
    ctx,
    "blocks.invoices.options",
    "approvalRequired",
  );

  const linesTable = t("lines");
  const lineParent = n.c("lines", "parent");

  const partyExpr = has("companyId")
    ? `v_row.${i("companyId")}::text`
    : "null::text";

  const entityExpr = hasLegalEntityColumn(ctx, "invoices")
    ? "v_row.legal_entity_id"
    : "null::uuid";

  const poExpr = has("purchaseOrder")
    ? `v_row.${i("purchaseOrder")}`
    : "null::uuid";

  const setOpt = (column: string, expr: string): string =>
    has(column) ? `,\n    ${i(column)} = ${expr}` : "";

  const clearSubmission = `${i("approval")} = null${setOpt("submittedAt", "null")}${setOpt("submittedBy", "null")}${setOpt("submittedIssuedOn", "null")}${setOpt("submittedDueOn", "null")}`;

  const someoneElse =
    otherDecider(ctx, {
      requester: "auth.uid()",
      tenant: `v_row.${i("tenant")}`,
      permission: n.approve,
      manager: false,
      chain: false,
      ...(has("createdBy") ? { also: `v_row.${i("createdBy")}` } : {}),
    }) ?? "false";

  const creatorExclude = has("createdBy")
    ? `
    if v_row.${i("createdBy")} is not null and v_row.${i("createdBy")} is distinct from auth.uid() and ${someoneElse} then
      v_policy := v_policy || jsonb_build_object('excludedUserIds', coalesce(v_policy -> 'excludedUserIds', '[]'::jsonb) || jsonb_build_array(v_row.${i("createdBy")}::text));
    end if;`
    : "";

  const selfAllow = `
    if auth.uid() is not null and not (${someoneElse}) then
      v_policy := v_policy || jsonb_build_object('selfApproval', true);
    end if;`;

  const submitterCheck = has("submittedBy")
    ? `coalesce(v_row.${i("submittedBy")} = auth.uid(), false)`
    : "false";

  const issuedOnCol = has("submittedIssuedOn")
    ? `coalesce(v_row.${i("submittedIssuedOn")}, current_date)`
    : "current_date";

  const dueOnCol = has("submittedDueOn")
    ? `v_row.${i("submittedDueOn")}`
    : "null::date";

  return `
-- Private callback invoked by the approvals block when a purchase invoice
-- request is approved or rejected. Bound to the current approval request id.
create or replace function ${fn("purchase_invoice_approval_decided")}(invoice uuid, request_id uuid, approved boolean, note text, decided_by uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("invoices")};
  v_reason text;
begin
  select * into v_row from ${t("invoices")} x
  where x.${i("id")} = purchase_invoice_approval_decided.invoice
    and x.${i("approval")} = purchase_invoice_approval_decided.request_id
    and ${h.st(`x.${i("status")}`, ["draft"])}
  for update;
  if v_row.${i("id")} is null then
    return;
  end if;
  if purchase_invoice_approval_decided.approved then
    perform ${fn("issue_invoice_row")}(v_row.${i("id")}, ${issuedOnCol}, ${dueOnCol});
    select * into v_row from ${t("invoices")} x where x.${i("id")} = v_row.${i("id")};
    ${h.record("purchase_invoice.approved", "v_row", ", 'approvalId', purchase_invoice_approval_decided.request_id", true)}
    return;
  end if;
  v_reason := nullif(trim(coalesce(purchase_invoice_approval_decided.note, '')), '');
  if v_reason is null then
    ${fail("INVOICE_REJECTION_REASON_REQUIRED", "a rejection reason is required when rejecting a purchase invoice", "22023")}
  end if;
  update ${t("invoices")} x set
    ${clearSubmission}${setOpt("rejectionReason", "v_reason")},
    ${i("updatedAt")} = now()
  where x.${i("id")} = v_row.${i("id")}
  returning * into v_row;
  ${h.record("purchase_invoice.rejected", "v_row", ", 'reason', v_reason", true)}
end;
$$;
revoke execute on function ${fn("purchase_invoice_approval_decided")}(uuid, uuid, boolean, text, uuid) from public, anon, authenticated;

-- Private callback invoked when a pending purchase invoice approval request is
-- cancelled or expires. Unlocks the draft for editing and resubmission.
create or replace function ${fn("purchase_invoice_approval_cancelled")}(invoice uuid, request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("invoices")};
begin
  select * into v_row from ${t("invoices")} x
  where x.${i("id")} = purchase_invoice_approval_cancelled.invoice
    and x.${i("approval")} = purchase_invoice_approval_cancelled.request_id
    and ${h.st(`x.${i("status")}`, ["draft"])}
  for update;
  if v_row.${i("id")} is null then
    return;
  end if;
  update ${t("invoices")} x set
    ${clearSubmission},
    ${i("updatedAt")} = now()
  where x.${i("id")} = v_row.${i("id")}
  returning * into v_row;
  ${h.record("purchase_invoice.withdrawn", "v_row", "", true)}
end;
$$;
revoke execute on function ${fn("purchase_invoice_approval_cancelled")}(uuid, uuid) from public, anon, authenticated;

-- Submits a draft purchase invoice for approval. Locks the draft while pending
-- and issues it once approved (or immediately when neither the block policy nor
-- any tenant approval policy requires approval).
create or replace function ${fn("submit_purchase_invoice")}(invoice uuid, issued_on date default null, due_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("invoices")};
  v_issued_on date := coalesce(submit_purchase_invoice.issued_on, current_date);
  v_payload jsonb;
  v_needed boolean := ${tenantPolicyOnly ? "false" : "true"};
  v_policy jsonb;
  v_request jsonb;
  v_result jsonb;
begin
  select * into v_row from ${t("invoices")} x
  where x.${i("id")} = submit_purchase_invoice.invoice and ${h.can("x", n.issue)}
  for update;
  if v_row.${i("id")} is null then
    ${fail("INVOICE_NOT_FOUND", "no such invoice you can submit", "P0002")}
  end if;
  if v_row.${i("direction")} <> 'purchase' or ${h.kd(`v_row.${i("kind")}`, ["invoice"], true)} then
    ${fail("INVOICE_NOT_PURCHASE_BILL", "only a purchase invoice can be submitted for approval", "55000")}
  end if;${
    invoiceTemplatesOn(ctx)
      ? `
  if v_row.${i("template")} is not null then
    ${fail("INVOICE_TEMPLATE", "a template invoice cannot be submitted", "22023")}
  end if;`
      : ""
  }
  if ${h.st(`v_row.${i("status")}`, ["draft"], true)} then
    ${conflict("INVOICE_NOT_DRAFT", "only a draft purchase invoice can be submitted")}
  end if;
  if v_row.${i("approval")} is not null then
    ${conflict("INVOICE_ALREADY_SUBMITTED", "this purchase invoice is already waiting for approval")}
  end if;
  if not exists (select 1 from ${linesTable} x where x.${lineParent} = v_row.${i("id")}) then
    ${fail("INVOICE_EMPTY", "a purchase invoice needs a line before it is submitted", "23514")}
  end if;
  if submit_purchase_invoice.due_on < v_issued_on then
    ${fail("INVOICE_DUE_INVALID", "an invoice falls due on or after its issue date", "22023")}
  end if;
  v_payload := jsonb_build_object(
    'amount', v_row.${i("total")}::text,
    'currency', v_row.${i("currency")},
    'partyId', ${partyExpr},
    'legalEntityId', ${entityExpr},
    'purchaseOrderId', ${poExpr},
    'issuedOn', v_issued_on
  );${
    tenantPolicyOnly || required === undefined
      ? ""
      : `
  v_needed := coalesce(${required}(v_row.${i("tenant")}, v_row.${i("id")}), true);`
  }
  v_policy := ${approvals.fn("approval_block_policy")}(
    v_row.${i("tenant")}, ${sqlString(PURCHASE_INVOICE_SUBJECT)}, 'approve', v_payload,
    ${sqlString(policy)}::jsonb, v_needed
  );
  if v_policy is null then
    ${h.record("purchase_invoice.submitted", "v_row", `, 'approvalId', null, 'issuedOn', v_issued_on, 'dueOn', submit_purchase_invoice.due_on`, true)}
    v_result := ${fn("issue_invoice_row")}(v_row.${i("id")}, v_issued_on, submit_purchase_invoice.due_on);
    select * into v_row from ${t("invoices")} x where x.${i("id")} = v_row.${i("id")};
    ${h.record("purchase_invoice.approved", "v_row", ", 'approvalId', null", true)}
    return v_result;
  end if;${creatorExclude}${selfAllow}
  v_request := ${approvals.fn("open_approval")}(
    v_row.${i("tenant")}, ${sqlString(PURCHASE_INVOICE_SUBJECT)}, v_row.${i("id")}::text, 'approve',
    v_policy, null, v_payload
  );
  update ${t("invoices")} x set
    ${i("approval")} = (v_request ->> 'id')::uuid${setOpt("submittedAt", "now()")}${setOpt("submittedBy", "auth.uid()")}${setOpt("submittedIssuedOn", "v_issued_on")}${setOpt("submittedDueOn", "submit_purchase_invoice.due_on")}${setOpt("rejectionReason", "null")},
    ${i("updatedAt")} = now()
  where x.${i("id")} = v_row.${i("id")}
  returning * into v_row;
  ${h.record("purchase_invoice.submitted", "v_row", `, 'approvalId', v_row.${i("approval")}, 'issuedOn', v_issued_on, 'dueOn', submit_purchase_invoice.due_on`, true)}
  return ${h.row("v_row")};
end;
$$;
${userGrant(`${fn("submit_purchase_invoice")}(uuid, date, date)`)}

-- Withdraws a pending purchase invoice submission and unlocks the draft for
-- editing. Allowed for the submitter, a holder of invoices.manage or the
-- service role.
create or replace function ${fn("withdraw_purchase_invoice")}(invoice uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("invoices")};
  v_approval uuid;
begin
  select * into v_row from ${t("invoices")} x
  where x.${i("id")} = withdraw_purchase_invoice.invoice
    and (${SERVICE_CALLER} or ${h.can("x", n.read)})
  for update;
  if v_row.${i("id")} is null then
    ${fail("INVOICE_NOT_FOUND", "no such invoice you can read", "P0002")}
  end if;
  if not (${SERVICE_CALLER} or ${submitterCheck} or ${ctx.scope.can(`v_row.${i("tenant")}`, n.manage)}) then
    ${fail("INVOICE_FORBIDDEN", "only the submitter or an invoice manager can withdraw this submission", "42501")}
  end if;
  if ${h.st(`v_row.${i("status")}`, ["draft"], true)} or v_row.${i("approval")} is null then
    ${fail("INVOICE_NOT_SUBMITTED", "this purchase invoice is not waiting for approval", "55000")}
  end if;
  v_approval := v_row.${i("approval")};
  if exists (select 1 from ${approvals.table("requests")} r where r.${approvals.col("requests", "id")} = v_approval and r.${approvals.col("requests", "status")} = 'pending') then
    perform ${approvals.fn("cancel_approval")}(v_approval, 'withdrawn');
  else
    perform ${fn("purchase_invoice_approval_cancelled")}(v_row.${i("id")}, v_approval);
  end if;
  select * into v_row from ${t("invoices")} x where x.${i("id")} = v_row.${i("id")};
  return ${h.row("v_row")};
end;
$$;
${userGrant(`${fn("withdraw_purchase_invoice")}(uuid)`)}
`;
}

/** The contract of the purchase invoice approval functions. */
export function approvalContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  if (!purchaseStandaloneApprovals(ctx)) {
    return [];
  }

  return [
    {
      name: "submit_purchase_invoice",
      args: ["uuid", "date", "date"],
      returns: "jsonb",
    },
    { name: "withdraw_purchase_invoice", args: ["uuid"], returns: "jsonb" },
  ];
}
