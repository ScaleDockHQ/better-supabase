import { describe, expect, it } from "vitest";

import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import {
  ORDER_RESPONSE_CODES,
  ORDER_RESPONSE_LINE_CODES,
  toUblCatalogue,
  toUblDespatchAdvice,
  toUblOrder,
  toUblOrderResponse,
} from "../../src/e-invoicing/index.ts";
import {
  at,
  buyer,
  day,
  itemOf,
  items,
  order,
  seller,
  shipment,
} from "../e-invoicing/trade-fixtures.ts";

const identifiers = (xml: string): (string | undefined)[] =>
  ["CustomizationID", "ProfileID"].map(
    (name) => new RegExp(`<cbc:${name}>([^<]*)`).exec(xml)?.[1],
  );

const POACC = "urn:fdc:peppol.eu:poacc";

// OpenPEPPOL/poacc-upgrade-3 at the pinned release: transactions T01, T76, T16
// and T19 with their processes, and the code lists of T76.
describe(`Peppol post-award ${SPEC_PINS.peppolPostAward}`, () => {
  it("names the transaction and the process of each document", () => {
    const { xml: ordered } = toUblOrder(order, {
      buyer,
      seller,
      issuedAt: at,
      item: itemOf,
    });

    const { xml: answered } = toUblOrderResponse(
      {
        number: "PO-1",
        currency: "EUR",
        buyer,
        seller,
        lines: [{ id: "1", item: items.v1 }],
      },
      { status: "accepted", id: "OR-1", issuedAt: at },
    );

    const { xml: shipped } = toUblDespatchAdvice(shipment, {
      supplier: seller,
      customer: buyer,
      issuedAt: at,
      item: (line) => ({ ...itemOf(line), orderLineId: "1" }),
    });

    const { xml: listed } = toUblCatalogue(
      {
        prices: order.lines.map((line) => ({ ...line, amount: line.unitCost })),
      },
      {
        id: "CAT-1",
        provider: seller,
        receiver: buyer,
        issuedAt: at,
        valid: { start: day("2027-01-01") },
        item: itemOf,
      },
    );

    expect([ordered, answered, shipped, listed].map(identifiers)).toEqual([
      [`${POACC}:trns:order:3`, `${POACC}:bis:ordering:3`],
      [`${POACC}:trns:order_response:3`, `${POACC}:bis:ordering:3`],
      [`${POACC}:trns:despatch_advice:3`, `${POACC}:bis:despatch_advice:3`],
      [`${POACC}:trns:catalogue:3`, `${POACC}:bis:catalogue_wo_response:3`],
    ]);
  });

  it("has the code lists of transaction T76", () => {
    expect(Object.values(ORDER_RESPONSE_CODES)).toEqual([
      "AB",
      "AP",
      "CA",
      "RE",
    ]);
    expect(Object.values(ORDER_RESPONSE_LINE_CODES)).toEqual([
      "1",
      "3",
      "5",
      "7",
      "42",
    ]);
  });
});
