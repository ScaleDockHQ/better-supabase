import { optionalText, textOf } from "../shared.ts";

/** One payload a policy test tries, such as an amount band. */
export interface ApprovalPolicyProbe {
  /** Names the band in the findings. */
  readonly label?: string;
  /** The request payload tenant policy conditions read. */
  readonly payload?: Readonly<Record<string, unknown>>;
}

export const APPROVAL_POLICY_FINDING_KINDS = [
  "no_eligible_approver",
  "approver_not_member",
  "approver_lacks_permission",
  "limit_inversion",
  "delegation_cycle",
  "expired_delegation",
] as const;

export type ApprovalPolicyFindingKind =
  (typeof APPROVAL_POLICY_FINDING_KINDS)[number];

/** One problem `policyTest` found. */
export interface ApprovalPolicyFinding {
  readonly kind: ApprovalPolicyFindingKind;
  /** The probe it was found for; absent for request findings. */
  readonly probe?: string;
  /** The step, counted from 0. */
  readonly step?: number;
  /** `approvers`, or `escalateTo` for the escalation of the step. */
  readonly slot?: string;
  readonly detail: string;
  readonly userIds?: readonly string[];
  /** The pending request of a delegation finding. */
  readonly requestId?: string;
}

export function findingOf(
  row: Record<string, unknown>,
): ApprovalPolicyFinding[] {
  const kind = APPROVAL_POLICY_FINDING_KINDS.find(
    (item) => item === row["kind"],
  );

  if (kind === undefined) {
    return [];
  }

  const ids = row["userIds"];
  const userId = optionalText(row["userId"]);

  return [
    {
      kind,
      ...(optionalText(row["probe"]) === undefined
        ? {}
        : { probe: textOf(row["probe"]) }),
      ...(typeof row["step"] === "number" ? { step: row["step"] } : {}),
      ...(optionalText(row["slot"]) === undefined
        ? {}
        : { slot: textOf(row["slot"]) }),
      detail: optionalText(row["detail"]) ?? "",
      ...(Array.isArray(ids) || userId !== undefined
        ? {
            userIds: [
              ...(Array.isArray(ids) ? ids.map(String) : []),
              ...(userId === undefined ? [] : [userId]),
            ],
          }
        : {}),
      ...(optionalText(row["requestId"]) === undefined
        ? {}
        : { requestId: textOf(row["requestId"]) }),
    },
  ];
}
