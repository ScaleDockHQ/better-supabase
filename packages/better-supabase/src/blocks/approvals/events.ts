import type { CollaborationEventData } from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/**
 * `approval_policy.created`, `approval_policy.updated` and
 * `approval_policy.deleted`.
 */
export interface ApprovalPolicyEventData {
  readonly organizationId: string;
  /** The tenant policy. */
  readonly id: string;
  readonly subjectType: string;
  readonly action: string;
}

/**
 * `approval.approved`, `approval.rejected`, `approval.expired` and
 * `approval.cancelled`: the request's data and the decision that ended it.
 */
export interface ApprovalOutcomeEventData extends CollaborationEventData {
  /**
   * The user whose decision ended the request: the last approver, or the
   * rejecter. `null` for an expired or cancelled request, and for one the
   * module settled without a user.
   */
  readonly decidedBy: string | null;
  /** That decision's comment, or `null`. */
  readonly comment: string | null;
}

/** The events of the `approvals` block: type to data. */
export type ApprovalsEvents = {
  readonly "approval.requested": CollaborationEventData;
  readonly "approval.approved": ApprovalOutcomeEventData;
  readonly "approval.rejected": ApprovalOutcomeEventData;
  readonly "approval.cancelled": ApprovalOutcomeEventData;
  readonly "approval.expired": ApprovalOutcomeEventData;
  readonly "approval.delegated": CollaborationEventData;
  readonly "approval.consumed": CollaborationEventData;
  readonly "approval.escalated": CollaborationEventData;
  readonly "approval_policy.created": ApprovalPolicyEventData;
  readonly "approval_policy.updated": ApprovalPolicyEventData;
  readonly "approval_policy.deleted": ApprovalPolicyEventData;
};

/** The `approvals` block's event types, for its manifest and `onBlockEvent`. */
export const approvalsEvents: Events<ApprovalsEvents> = defineEvents({
  "approval.requested": event<CollaborationEventData>(),
  "approval.approved": event<ApprovalOutcomeEventData>(),
  "approval.rejected": event<ApprovalOutcomeEventData>(),
  "approval.cancelled": event<ApprovalOutcomeEventData>(),
  "approval.expired": event<ApprovalOutcomeEventData>(),
  "approval.delegated": event<CollaborationEventData>(),
  "approval.consumed": event<CollaborationEventData>(),
  "approval.escalated": event<CollaborationEventData>(),
  "approval_policy.created": event<ApprovalPolicyEventData>(),
  "approval_policy.updated": event<ApprovalPolicyEventData>(),
  "approval_policy.deleted": event<ApprovalPolicyEventData>(),
});
