import { describe, expect, it } from "vitest";

import type {
  ConsentReceipt,
  KantaraReceiptOptions,
} from "../../../src/blocks/consents/index.ts";

import { toConsentReceipt } from "../../../src/blocks/consents/index.ts";

const RECEIPT: ConsentReceipt = {
  receiptId: "5f0c1c8e-6f4e-4f7a-9c1d-2b3a4c5d6e7f",
  format: "better-supabase/consent-receipt@1",
  issuedAt: Temporal.Instant.from("2026-12-10T08:00:05Z"),
  organizationId: "o1",
  subject: { type: "contact", id: "c1" },
  purpose: {
    key: "newsletter",
    title: "Newsletter",
    version: "2",
    legalBasis: "consent",
  },
  consent: {
    id: "k1",
    status: "granted",
    givenBy: "self",
    grantedAt: Temporal.Instant.from("2026-12-10T08:00:00.900Z"),
    scope: {},
  },
  evidence: {},
  digest: "ab",
};

const OPTIONS: KantaraReceiptOptions = {
  format: "kantara-1.1",
  jurisdiction: "NL",
  collectionMethod: "web form at signup",
  piiControllers: [
    {
      piiController: "Example B.V.",
      contact: "Privacy desk",
      address: { "@type": "PostalAddress", addressCountry: "NL" },
      email: "privacy@example.test",
      phone: "tel:+31-20-555-0100",
    },
  ],
  policyUrl: "https://example.test/privacy/v3",
  service: "Example app",
  termination: "https://example.test/settings/consents",
};

describe("toConsentReceipt", () => {
  it("writes a KI-CR-v1.1.0 receipt with the timestamp in seconds", () => {
    const kantara = toConsentReceipt(RECEIPT, OPTIONS);

    expect(kantara).toMatchObject({
      version: "KI-CR-v1.1.0",
      jurisdiction: "NL",
      consentTimestamp: 1_796_889_600,
      consentReceiptID: RECEIPT.receiptId,
      piiPrincipalId: "contact:c1",
      policyUrl: OPTIONS.policyUrl,
      sensitive: false,
      spiCat: [],
    });
    expect(kantara.services).toEqual([
      {
        service: "Example app",
        purposes: [
          {
            purpose: "Newsletter (newsletter, version 2)",
            purposeCategory: [],
            consentType: "EXPLICIT",
            piiCategory: [],
            primaryPurpose: true,
            termination: OPTIONS.termination,
            thirdPartyDisclosure: false,
          },
        ],
      },
    ]);
  });

  it("marks sensitive data, third parties and another legal basis", () => {
    const kantara = toConsentReceipt(
      {
        ...RECEIPT,
        purpose: { ...RECEIPT.purpose, legalBasis: "legitimate_interest" },
      },
      { ...OPTIONS, spiCat: ["health"], thirdPartyName: "Mailer Inc." },
    );

    expect(kantara.sensitive).toBe(true);
    expect(kantara.spiCat).toEqual(["health"]);
    expect(kantara.services[0]?.purposes[0]).toMatchObject({
      consentType:
        "Not consent: processed on the legitimate interest basis (GDPR Art. 6(1))",
      thirdPartyDisclosure: true,
      thirdPartyName: "Mailer Inc.",
    });
  });

  it("refuses a withdrawal, no controller and an empty required field", () => {
    expect(() =>
      toConsentReceipt(
        { ...RECEIPT, consent: { ...RECEIPT.consent, status: "withdrawn" } },
        OPTIONS,
      ),
    ).toThrow(/not a withdrawn decision/);
    expect(() =>
      toConsentReceipt(RECEIPT, { ...OPTIONS, piiControllers: [] }),
    ).toThrow(/PII controller/);
    expect(() =>
      toConsentReceipt(RECEIPT, { ...OPTIONS, jurisdiction: " " }),
    ).toThrow(/jurisdiction/);
  });
});
