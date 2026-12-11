import type { FhirSubjectOptions } from "./shared.ts";
import type {
  FhirCodeableConcept,
  FhirIdentifier,
  FhirReference,
} from "./types.ts";

import { compact, nonEmpty, subjectOf, userOf } from "./shared.ts";

const ACT_CODE = "http://terminology.hl7.org/CodeSystem/v3-ActCode";

/**
 * The shape of a care alert of the clinical decision support block, as
 * `toFhirDetectedIssue` reads it. Structural, so no block is imported.
 */
export interface FhirDetectedIssueSource {
  readonly id: string;
  readonly subject: { readonly id: string };
  /** `dose_range`, `duplicate_therapy`, `interaction`, `allergy` or another. */
  readonly kind: string;
  /** `info`, `warning` or `critical`. */
  readonly severity: string;
  readonly message: string;
  readonly orderIds: readonly string[];
  readonly status: string;
  readonly decidedBy?: string;
  readonly decidedAt?: Temporal.Instant;
  readonly decisionReason?: string;
  readonly createdAt: Temporal.Instant;
}

export interface FhirDetectedIssueMitigation {
  readonly action: FhirCodeableConcept;
  readonly date?: string;
  readonly author?: FhirReference;
}

/** A FHIR R4 DetectedIssue. */
export interface FhirDetectedIssue {
  readonly resourceType: "DetectedIssue";
  readonly id: string;
  readonly identifier?: readonly FhirIdentifier[];
  readonly status: "final" | "cancelled";
  readonly code?: FhirCodeableConcept;
  readonly severity?: "high" | "moderate" | "low";
  readonly patient: FhirReference;
  readonly identifiedDateTime: string;
  readonly implicated?: readonly FhirReference[];
  readonly detail: string;
  readonly mitigation?: readonly FhirDetectedIssueMitigation[];
}

/** The v3 ActCode detected issue codes of the block's alert kinds. */
const KIND_CODES: Readonly<
  Record<string, { readonly code: string; readonly display: string }>
> = {
  dose_range: { code: "DOSE", display: "Dosage problem" },
  duplicate_therapy: { code: "DUPTHPY", display: "Duplicate Therapy Alert" },
  interaction: { code: "DRG", display: "Drug Interaction Alert" },
  allergy: { code: "ALGY", display: "Allergy Alert" },
};

const SEVERITIES: Readonly<Record<string, "high" | "moderate" | "low">> = {
  critical: "high",
  warning: "moderate",
  info: "low",
};

export interface FhirDetectedIssueOptions extends FhirSubjectOptions {
  /** The system of the alert's identifier. Left out, no identifier. */
  readonly identifierSystem?: string;
}

/**
 * Maps a care alert to a FHIR R4 DetectedIssue: the kind as a v3 ActCode (other
 * kinds as text), `critical`, `warning` and `info` as `high`, `moderate` and
 * `low`, the medication orders as implicated `MedicationRequest`s and a
 * member's decision as a mitigation with its reason. A resolved alert, which
 * the engine no longer raises, is `cancelled`; every other one is `final`.
 */
export function toFhirDetectedIssue(
  alert: FhirDetectedIssueSource,
  options?: FhirDetectedIssueOptions,
): FhirDetectedIssue {
  const coded = KIND_CODES[alert.kind];

  const decided =
    (alert.status === "acknowledged" || alert.status === "overridden") &&
    alert.decidedAt !== undefined;

  return compact<FhirDetectedIssue>({
    resourceType: "DetectedIssue",
    id: alert.id,
    identifier:
      options?.identifierSystem === undefined
        ? undefined
        : [{ system: options.identifierSystem, value: alert.id }],
    status: alert.status === "resolved" ? "cancelled" : "final",
    code:
      coded === undefined
        ? { text: alert.kind }
        : { coding: [{ system: ACT_CODE, ...coded }], text: coded.display },
    severity: SEVERITIES[alert.severity],
    patient: subjectOf(options, alert.subject.id),
    identifiedDateTime: alert.createdAt.toString(),
    implicated: nonEmpty(
      alert.orderIds.map((id) => ({ reference: `MedicationRequest/${id}` })),
    ),
    detail: alert.message,
    mitigation: decided
      ? [
          compact<FhirDetectedIssueMitigation>({
            action: {
              text:
                alert.decisionReason === undefined
                  ? alert.status
                  : `${alert.status}: ${alert.decisionReason}`,
            },
            date: alert.decidedAt.toString(),
            author: userOf(options, alert.decidedBy),
          }),
        ]
      : undefined,
  });
}
