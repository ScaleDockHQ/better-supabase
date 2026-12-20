import type { ApprovalsEvents } from "../../blocks/approvals/events.ts";
import type {
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";

import { ITEM_TABLES } from "./approvals-items.ts";
import { LINK_TABLES } from "./approvals-links.ts";
import { TENANT_POLICY_TABLES } from "./approvals-tenant.ts";

const PAYLOAD = [
  "organizationId",
  "subjectType",
  "subjectId",
  "id",
  "action",
  "status",
  "step",
] as const;

const OUTCOME_PAYLOAD = [...PAYLOAD, "decidedBy", "comment"] as const;

const POLICY_PAYLOAD = [
  "organizationId",
  "id",
  "subjectType",
  "action",
] as const;

const EVENTS: BlockSqlEvents<ApprovalsEvents> = {
  "approval.requested": { subject: "approval-requests", payload: PAYLOAD },
  "approval.approved": {
    subject: "approval-requests",
    payload: OUTCOME_PAYLOAD,
  },
  "approval.rejected": {
    subject: "approval-requests",
    payload: OUTCOME_PAYLOAD,
  },
  "approval.cancelled": {
    subject: "approval-requests",
    payload: OUTCOME_PAYLOAD,
  },
  "approval.expired": {
    subject: "approval-requests",
    payload: OUTCOME_PAYLOAD,
  },
  "approval.delegated": { subject: "approval-requests", payload: PAYLOAD },
  "approval.consumed": { subject: "approval-requests", payload: PAYLOAD },
  "approval.escalated": { subject: "approval-requests", payload: PAYLOAD },
  "approval_policy.created": {
    subject: "approval-policies",
    payload: POLICY_PAYLOAD,
  },
  "approval_policy.updated": {
    subject: "approval-policies",
    payload: POLICY_PAYLOAD,
  },
  "approval_policy.deleted": {
    subject: "approval-policies",
    payload: POLICY_PAYLOAD,
  },
};

/** The keys the request reads return next to the extra columns. */
export const REQUEST_KEYS: readonly string[] = [
  "id",
  "action",
  "status",
  "step",
  "steps",
  "reason",
  "payload",
  "decisions",
  "fields",
];

/** The approvals tables, events, hooks and options. */
export const APPROVALS_NAMES: BlockSqlNames = {
  entities: {
    approval: { table: "requests", singular: "approval", primary: true },
  },
  events: EVENTS,
  hooks: [
    "before_approval_request",
    "after_approval_request",
    "before_approval_decide",
    "after_approval_decide",
    "approval_notification",
  ],
  options: [
    "policies",
    "tenantPolicies",
    "platformPolicies",
    "conditions",
    "tenantless",
    "notifications",
    "requestColumns",
    "emailLinks",
    "externalApprovers",
    "serviceFields",
  ],
  tables: {
    requests: {
      name: "approval_requests",
      app: {},
      lifecycle: { tenant: "tenant", user: "requestedBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        action: "action",
        policy: "policy",
        step: "step",
        status: "status",
        requestedBy: "requested_by",
        reason: "reason",
        payload: "payload",
        expiresAt: "expires_at",
        remindedAt: "reminded_at",
        decidedAt: "decided_at",
        fingerprint: "fingerprint",
        consumedAt: "consumed_at",
        createdAt: "created_at",
      },
      optional: [
        "policy",
        "step",
        "reason",
        "payload",
        "expiresAt",
        "remindedAt",
        "decidedAt",
        "fingerprint",
        "consumedAt",
      ],
      typed: ["status"],
    },
    decisions: {
      name: "approval_decisions",
      app: {},
      lifecycle: { tenant: "tenant", user: "approver", export: true },
      columns: {
        id: "id",
        request: "request_id",
        tenant: "tenant_id",
        step: "step",
        approver: "approver",
        decision: "decision",
        delegateTo: "delegate_to",
        comment: "comment",
        createdAt: "created_at",
      },
      optional: ["delegateTo", "comment"],
      typed: ["decision"],
    },
    ...ITEM_TABLES,
    ...LINK_TABLES,
    ...TENANT_POLICY_TABLES,
  },
};

/**
 * The approvals functions the module exposes; extra is the contract of
 * request_approval's `fields` argument.
 */
export function approvalsContract(
  extra: readonly string[],
): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "request_approval",
      args: [
        "{id}",
        "text",
        "text",
        "text",
        "text",
        "jsonb",
        ...extra,
        "text",
        "jsonb",
        "uuid",
      ],
      returns: "jsonb",
    },
    {
      name: "decide_approval",
      args: ["uuid", "text", "text", "uuid"],
      returns: "jsonb",
    },
    {
      name: "delegate_approval",
      args: ["uuid", "uuid", "text"],
      returns: "jsonb",
    },
    { name: "cancel_approval", args: ["uuid", "text"], returns: "jsonb" },
    { name: "is_approved", args: ["text", "text", "text"], returns: "boolean" },
  ];
}
