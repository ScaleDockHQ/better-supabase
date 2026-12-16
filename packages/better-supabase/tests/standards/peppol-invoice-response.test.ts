import { describe, expect, it } from "vitest";

import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import {
  INVOICE_RESPONSE_ACTIONS,
  INVOICE_RESPONSE_CODES,
  INVOICE_RESPONSE_REASONS,
  parseApplicationResponse,
  toInvoiceResponse,
} from "../../src/e-invoicing/index.ts";

// OpenPEPPOL/poacc-upgrade-3, release 3.0.17: the identifiers of transaction
// T111 and the code lists its rules PEPPOL-T111-R006 and R007 carry.
describe(`Peppol BIS Invoice Response ${SPEC_PINS.peppolInvoiceResponse}`, () => {
  it("has the code lists of transaction T111", () => {
    expect(Object.keys(INVOICE_RESPONSE_CODES)).toEqual(
      "AB IP UQ CA RE AP PD".split(" "),
    );
    expect(Object.keys(INVOICE_RESPONSE_REASONS).toSorted()).toEqual(
      "NON REF LEG REC QUA DEL PRI QTY ITM PAY PPD UNR FIN OTH"
        .split(" ")
        .toSorted(),
    );
    expect(Object.keys(INVOICE_RESPONSE_ACTIONS).toSorted()).toEqual(
      "NOA PIN NIN CNF CNP CNA OTH".split(" ").toSorted(),
    );
  });

  it("writes the pinned identifiers and reads itself back", async () => {
    const { xml } = toInvoiceResponse({
      id: "1",
      issuedAt: Temporal.Instant.from("2026-12-01T09:00:00Z"),
      code: "AP",
      invoice: { id: "INV-1" },
      sender: { name: "B", endpoint: { scheme: "0106", id: "2" } },
      receiver: { name: "S", endpoint: { scheme: "0106", id: "1" } },
    });

    expect(xml).toContain(
      "<cbc:CustomizationID>urn:fdc:peppol.eu:poacc:trns:invoice_response:3</cbc:CustomizationID><cbc:ProfileID>urn:fdc:peppol.eu:poacc:bis:invoice_response:3</cbc:ProfileID>",
    );
    expect((await parseApplicationResponse(xml)).kind).toBe("invoice_response");
  });
});
