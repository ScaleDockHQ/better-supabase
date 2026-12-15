import type { ConsentReceipt } from "./consents.ts";

import { SPEC_PINS } from "../../core/spec-pins.ts";

/** The version a Kantara Consent Receipt 1.1 carries (section 4.3.1). */
export const KANTARA_CONSENT_RECEIPT_VERSION: `KI-CR-v${typeof SPEC_PINS.consentReceipt}.0` = `KI-CR-v${SPEC_PINS.consentReceipt}.0`;

/** A PII Controller of a Kantara receipt (section 4.4). */
export interface KantaraPiiController {
  readonly piiController: string;
  readonly onBehalf?: boolean;
  readonly contact: string;
  /** A schema.org `PostalAddress`. */
  readonly address: Readonly<Record<string, unknown>>;
  readonly email: string;
  /** An RFC 3966 telephone number. */
  readonly phone: string;
  readonly piiControllerUrl?: string;
}

/** One purpose of a Kantara receipt's service (section 4.5). */
export interface KantaraPurpose {
  readonly purpose: string;
  readonly purposeCategory: readonly string[];
  readonly consentType: string;
  readonly piiCategory: readonly string[];
  readonly primaryPurpose?: boolean;
  readonly termination: string;
  readonly thirdPartyDisclosure: boolean;
  readonly thirdPartyName?: string;
}

/** A Kantara Consent Receipt 1.1.0 in its JSON form (section 4.8). */
export interface KantaraConsentReceipt {
  readonly version: typeof KANTARA_CONSENT_RECEIPT_VERSION;
  readonly jurisdiction: string;
  /** Seconds since 1970-01-01T00:00:00Z. */
  readonly consentTimestamp: number;
  readonly collectionMethod: string;
  readonly consentReceiptID: string;
  readonly language?: string;
  readonly piiPrincipalId: string;
  readonly piiControllers: readonly KantaraPiiController[];
  readonly policyUrl: string;
  readonly services: readonly {
    readonly service: string;
    readonly purposes: readonly KantaraPurpose[];
  }[];
  readonly sensitive: boolean;
  readonly spiCat: readonly string[];
}

/**
 * What `toConsentReceipt` adds to a receipt: the facts the consents block does
 * not store.
 */
export interface KantaraReceiptOptions {
  readonly format: "kantara-1.1";
  /** Where the controller is located, such as `NL`. */
  readonly jurisdiction: string;
  /** How consent was collected, such as `web form at signup`. */
  readonly collectionMethod: string;
  /** At least one controller. */
  readonly piiControllers: readonly KantaraPiiController[];
  /** The privacy policy that applied when consent was given. */
  readonly policyUrl: string;
  /** The service the purpose belongs to. */
  readonly service: string;
  /** How the person ends the consent, such as a link to the preferences page. */
  readonly termination: string;
  /** Default: `${subject.type}:${subject.id}`. */
  readonly piiPrincipalId?: string;
  /** A BCP 47 tag for the receipt's text. */
  readonly language?: string;
  readonly purposeCategory?: readonly string[];
  readonly piiCategory?: readonly string[];
  /** Set when the data is disclosed to a third party. */
  readonly thirdPartyName?: string;
  /** The sensitive PII categories, when the purpose covers any. */
  readonly spiCat?: readonly string[];
}

const required = (value: string, field: string): string => {
  if (value.trim() === "") {
    throw new TypeError(`A Kantara consent receipt needs a non-empty ${field}`);
  }

  return value;
};

/**
 * A consents block receipt as a Kantara Consent Receipt 1.1.0 (KI-CR-v1.1.0),
 * for a person or a consent manager that reads that format. Only a receipt for
 * a consent that was granted converts; it throws a `TypeError` for a refusal or
 * a withdrawal, which the format can't express, and for an empty required
 * field. Consent on the `consent` legal basis is `EXPLICIT`; another basis is
 * named in `consentType`. Hand the person a readable rendering as well (section
 * 4.7), and send it over HTTPS only.
 */
export function toConsentReceipt(
  receipt: ConsentReceipt,
  options: KantaraReceiptOptions,
): KantaraConsentReceipt {
  const { consent, purpose, subject } = receipt;

  if (consent.status !== "granted" && consent.status !== "expired") {
    throw new TypeError(
      `A Kantara consent receipt records consent given, not a ${consent.status} decision`,
    );
  }

  if (options.piiControllers.length === 0) {
    throw new TypeError("A Kantara consent receipt needs a PII controller");
  }

  const spiCat = options.spiCat ?? [];

  const consentType =
    purpose.legalBasis === "consent"
      ? "EXPLICIT"
      : `Not consent: processed on the ${purpose.legalBasis.replaceAll("_", " ")} basis (GDPR Art. 6(1))`;

  return {
    version: KANTARA_CONSENT_RECEIPT_VERSION,
    jurisdiction: required(options.jurisdiction, "jurisdiction"),
    consentTimestamp: Math.floor(consent.grantedAt.epochMilliseconds / 1000),
    collectionMethod: required(options.collectionMethod, "collectionMethod"),
    consentReceiptID: receipt.receiptId,
    ...(options.language === undefined ? {} : { language: options.language }),
    piiPrincipalId: required(
      options.piiPrincipalId ?? `${subject.type}:${subject.id}`,
      "piiPrincipalId",
    ),
    piiControllers: options.piiControllers,
    policyUrl: required(options.policyUrl, "policyUrl"),
    services: [
      {
        service: required(options.service, "service"),
        purposes: [
          {
            purpose: `${purpose.title} (${purpose.key}, version ${purpose.version})`,
            purposeCategory: options.purposeCategory ?? [],
            consentType,
            piiCategory: options.piiCategory ?? [],
            primaryPurpose: true,
            termination: required(options.termination, "termination"),
            thirdPartyDisclosure: options.thirdPartyName !== undefined,
            ...(options.thirdPartyName === undefined
              ? {}
              : {
                  thirdPartyName: required(
                    options.thirdPartyName,
                    "thirdPartyName",
                  ),
                }),
          },
        ],
      },
    ],
    sensitive: spiCat.length > 0,
    spiCat,
  };
}
