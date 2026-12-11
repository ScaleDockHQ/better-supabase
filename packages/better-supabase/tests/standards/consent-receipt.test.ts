import { describe, expect, it } from "vitest";

import { KANTARA_CONSENT_RECEIPT_VERSION } from "../../src/blocks/consents/consent-receipt.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

describe(`Kantara Consent Receipt ${SPEC_PINS.consentReceipt}`, () => {
  it("writes the specification version the receipt follows", () => {
    expect(KANTARA_CONSENT_RECEIPT_VERSION).toBe(
      `KI-CR-v${SPEC_PINS.consentReceipt}.0`,
    );
  });
});
