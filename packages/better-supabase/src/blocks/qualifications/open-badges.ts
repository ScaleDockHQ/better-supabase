import type {
  OpenBadgeAchievement,
  OpenBadgeCredential,
  OpenBadgeIssuer,
  OpenBadgeRecipient,
} from "../courses/open-badges.ts";
import type {
  Qualification,
  QualificationGrantInput,
  QualificationHolderType,
} from "./qualifications.ts";

import { isRecord } from "../../core/guards.ts";
import { temporal } from "../../core/temporal-required.ts";
import { openBadgeCredential } from "../courses/open-badges.ts";

export interface QualificationBadgeOptions {
  /** The credential's own URL or `urn:uuid:` id. Default `urn:uuid:<id>`. */
  readonly id?: string;
  readonly issuer: OpenBadgeIssuer;
  /** The badge class of the qualification's type. */
  readonly achievement: OpenBadgeAchievement;
  readonly recipient: OpenBadgeRecipient;
  /** Signs the credential; without it the document has no `proof`. */
  readonly signer?: (
    credential: OpenBadgeCredential,
  ) => Promise<OpenBadgeCredential>;
}

/** The start of a calendar day in UTC, as Open Badges dates are instants. */
const startOf = (date: Temporal.PlainDate): Date =>
  new Date(`${date.toString()}T00:00:00Z`);

/**
 * Writes a holding as an Open Badges 3.0 credential with the courses block's
 * `openBadgeCredential`: `validFrom` is the grant date and `validUntil` the
 * expiry. A revoked holding has no credential, so the function returns
 * `undefined` for it.
 */
export async function qualificationBadge(
  qualification: Qualification,
  options: QualificationBadgeOptions,
): Promise<OpenBadgeCredential | undefined> {
  if (qualification.revokedAt !== undefined) {
    return undefined;
  }

  return openBadgeCredential(
    {
      id: options.id ?? `urn:uuid:${qualification.id}`,
      issuer: options.issuer,
      achievement: options.achievement,
      recipient: options.recipient,
      awardedAt: startOf(qualification.grantedOn),
      ...(qualification.expiresOn === undefined
        ? {}
        : { expiresAt: startOf(qualification.expiresOn) }),
    },
    options.signer,
  );
}

export interface QualificationFromBadgeOptions {
  /**
   * The qualification type key per achievement id. An achievement not in the
   * map is not imported.
   */
  readonly types: Readonly<Record<string, string>>;
  readonly holderType: QualificationHolderType;
  readonly holderId: string;
  /**
   * Whether the credential's proof checked out. The import never checks a
   * signature itself, so verify the credential first (for example with
   * `better-supabase/verifiable-credentials`) and pass `true`.
   */
  readonly verified: boolean;
}

/** Why `qualificationFromBadge` did not import a credential. */
export type QualificationBadgeProblem =
  | "unverified"
  | "not_open_badge"
  | "unknown_achievement"
  | "invalid_date"
  | "expired";

const dateOf = (value: unknown): Temporal.PlainDate | undefined => {
  if (typeof value !== "string") {
    return undefined;
  }

  try {
    return temporal()
      .Instant.from(value)
      .toZonedDateTimeISO("UTC")
      .toPlainDate();
  } catch {
    return undefined;
  }
};

/**
 * Reads an Open Badges 3.0 credential a holder brings, such as a course
 * certificate from another provider, as the input of `grant`: the achievement
 * picks the qualification type, `validFrom` is the grant date and the evidence
 * note names the credential and its issuer. It imports only a verified, current
 * `OpenBadgeCredential`, and returns why not otherwise. The type's
 * `validForMonths` sets the expiry, as for any grant.
 */
export function qualificationFromBadge(
  credential: unknown,
  options: QualificationFromBadgeOptions,
):
  | { readonly ok: true; readonly input: QualificationGrantInput }
  | { readonly ok: false; readonly problem: QualificationBadgeProblem } {
  if (!options.verified) {
    return { ok: false, problem: "unverified" };
  }

  const types = isRecord(credential) ? credential["type"] : undefined;

  const subject = isRecord(credential)
    ? credential["credentialSubject"]
    : undefined;

  const achievement = isRecord(subject) ? subject["achievement"] : undefined;

  if (
    !isRecord(credential) ||
    !Array.isArray(types) ||
    !types.includes("OpenBadgeCredential") ||
    typeof credential["id"] !== "string" ||
    !isRecord(achievement) ||
    typeof achievement["id"] !== "string"
  ) {
    return { ok: false, problem: "not_open_badge" };
  }

  const typeKey = options.types[achievement["id"]];

  if (typeKey === undefined) {
    return { ok: false, problem: "unknown_achievement" };
  }

  const grantedOn = dateOf(credential["validFrom"]);

  const until =
    credential["validUntil"] === undefined
      ? undefined
      : dateOf(credential["validUntil"]);

  if (
    grantedOn === undefined ||
    (credential["validUntil"] !== undefined && until === undefined)
  ) {
    return { ok: false, problem: "invalid_date" };
  }

  const time = temporal();
  const today = time.Now.plainDateISO("UTC");

  if (until !== undefined && time.PlainDate.compare(until, today) <= 0) {
    return { ok: false, problem: "expired" };
  }

  const issuer = isRecord(credential["issuer"])
    ? credential["issuer"]["name"]
    : undefined;

  return {
    ok: true,
    input: {
      typeKey,
      holderType: options.holderType,
      holderId: options.holderId,
      grantedOn,
      evidenceNote:
        `Open Badges credential ${credential["id"]}${typeof issuer === "string" ? ` from ${issuer}` : ""}`.slice(
          0,
          2000,
        ),
    },
  };
}
