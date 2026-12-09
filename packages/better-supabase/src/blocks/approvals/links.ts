import { recordOf, requiredInstant, textOf } from "../shared.ts";

/** A link for email, from `issueLink`. The token is returned once. */
export interface ApprovalLink {
  readonly id: string;
  /** Put it in the email's URL; only its hash is stored. */
  readonly token: string;
  readonly requestId: string;
  readonly decision: "approved" | "rejected";
  readonly expiresAt: Temporal.Instant;
}

/** What `openLink` returns: the request, the proposed decision and the step-up. */
export interface ApprovalLinkPreview {
  readonly decision: "approved" | "rejected";
  readonly expiresAt: Temporal.Instant;
  /** Whether confirming needs a recent sign-in, and a second factor. */
  readonly stepUp: {
    readonly required: boolean;
    readonly mfa: boolean;
    /** How recent the sign-in has to be, as a Postgres interval. */
    readonly within: string;
  };
}

const linkDecisionOf = (value: unknown): "approved" | "rejected" =>
  value === "rejected" ? "rejected" : "approved";

export function linkOf(value: unknown, fn: string): ApprovalLink {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    token: textOf(row["token"]),
    requestId: textOf(row["requestId"]),
    decision: linkDecisionOf(row["decision"]),
    expiresAt: requiredInstant(row["expiresAt"], "expiresAt"),
  };
}

export function linkPreviewOf(
  row: Record<string, unknown>,
  fn: string,
): ApprovalLinkPreview {
  const stepUp = recordOf(row["stepUp"], fn);

  return {
    decision: linkDecisionOf(row["decision"]),
    expiresAt: requiredInstant(row["expiresAt"], "expiresAt"),
    stepUp: {
      required: stepUp["required"] === true,
      mfa: stepUp["mfa"] === true,
      within: textOf(stepUp["within"]),
    },
  };
}
