import { isRecord } from "../../core/guards.ts";

/** A decision the client or an approval inbox sends. */
export interface DurableApprovalDecision {
  readonly approvalId: string;
  readonly approved: boolean;
  readonly reason?: string;
}

/**
 * The `approvals` of a body, `undefined` when it has none, or a message for a
 * malformed one.
 */
export function decisionsOf(
  value: unknown,
): readonly DurableApprovalDecision[] | string | undefined {
  if (value === undefined) {
    return undefined;
  }

  if (!Array.isArray(value) || value.length === 0) {
    return "Expected a list of approvals.";
  }

  const decisions: DurableApprovalDecision[] = [];

  for (const item of value) {
    if (
      !isRecord(item) ||
      typeof item["approvalId"] !== "string" ||
      typeof item["approved"] !== "boolean"
    ) {
      return "Expected approvals with an approvalId and approved.";
    }

    const { reason } = item;
    decisions.push({
      approvalId: item["approvalId"],
      approved: item["approved"],
      ...(typeof reason === "string" ? { reason } : {}),
    });
  }

  return decisions;
}

/**
 * The decisions in the assistant message the AI SDK sends after an approval
 * response: `undefined` for any other message, or a message for one that
 * carries no decision. Only the approval id and the decision are read; the
 * stored message is never replaced with what the client sent.
 */
export function respondedOf(
  message: unknown,
): readonly DurableApprovalDecision[] | string | undefined {
  if (!isRecord(message) || message["role"] !== "assistant") {
    return undefined;
  }

  const parts = Array.isArray(message["parts"]) ? message["parts"] : [];
  const decisions: DurableApprovalDecision[] = [];

  for (const part of parts) {
    if (!isRecord(part) || part["state"] !== "approval-responded") {
      continue;
    }

    const approval = part["approval"];

    if (
      !isRecord(approval) ||
      typeof approval["id"] !== "string" ||
      typeof approval["approved"] !== "boolean"
    ) {
      return "Expected approval responses with an id and approved.";
    }

    const { reason } = approval;
    decisions.push({
      approvalId: approval["id"],
      approved: approval["approved"],
      ...(typeof reason === "string" ? { reason } : {}),
    });
  }

  return decisions.length === 0
    ? "The assistant message carries no approval response."
    : decisions;
}
