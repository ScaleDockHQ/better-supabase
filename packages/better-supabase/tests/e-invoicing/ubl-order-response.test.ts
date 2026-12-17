import { describe, expect, it } from "vitest";

import type {
  OrderResponseStatus,
  UblAnsweredOrder,
  UblOrderResponseLine,
} from "../../src/e-invoicing/index.ts";

import { money } from "../../src/commerce/money.ts";
import {
  ORDER_RESPONSE_CODES,
  toUblOrderResponse,
} from "../../src/e-invoicing/index.ts";
import { at, buyer, day, items, seller, tagsOf } from "./trade-fixtures.ts";

const order: UblAnsweredOrder = {
  number: "PO-1",
  currency: "EUR",
  buyer,
  seller,
  customerReference: "Jo",
  lines: [
    { id: "1", item: items.v1 },
    { id: "2", item: items.v2 },
  ],
};

const base = { id: "OR-1", issuedAt: at };

describe("toUblOrderResponse", () => {
  it.each(Object.keys(ORDER_RESPONSE_CODES) as OrderResponseStatus[])(
    "answers the whole order with %s",
    (status) => {
      const { type, id, xml } = toUblOrderResponse(order, {
        ...base,
        status,
        ...(status === "changed"
          ? { lines: [{ id: "1", status: "accepted" }] }
          : {}),
      });

      const tags = tagsOf(xml);

      expect([type, id]).toEqual(["OrderResponse", "OR-1"]);
      expect(tags("cbc:OrderResponseCode")).toEqual([
        ORDER_RESPONSE_CODES[status],
      ]);
      expect(xml).toContain(
        "<cac:OrderReference><cbc:ID>PO-1</cbc:ID></cac:OrderReference>",
      );
      // The seller answers, so it comes first and keeps its own role.
      expect(xml.indexOf("87654321")).toBeLessThan(xml.indexOf("12345678"));
    },
  );

  it("says what happens to each line", () => {
    const { xml } = toUblOrderResponse(order, {
      ...base,
      status: "changed",
      salesOrderId: "SO-1",
      lines: [
        {
          id: "1",
          status: "changed",
          quantity: 10,
          unitPrice: money(1300n, "EUR"),
          promisedDelivery: { end: day("2026-12-12") },
          substitute: { name: "Spade XL", sellersId: "SP-2" },
        },
        { id: "2", status: "rejected", note: "Sold out" },
        {
          id: "3",
          status: "added",
          quantity: 1,
          item: { name: "Pallet", sellersId: "PAL" },
        },
      ],
    });

    const tags = tagsOf(xml);

    expect(tags("cbc:LineStatusCode")).toEqual(["3", "7", "1"]);
    expect(tags("cbc:Quantity")).toEqual(["10", "1"]);
    expect(tags("cbc:PriceAmount")).toEqual(["13.00"]);
    expect(tags("cbc:LineID")).toEqual(["1", "2", "3"]);
    expect(xml).toContain(
      "<cac:SellerSubstitutedLineItem><cbc:ID>1</cbc:ID><cac:Item><cbc:Name>Spade XL</cbc:Name>",
    );
  });

  const changed = (lines: readonly UblOrderResponseLine[]) => () =>
    toUblOrderResponse(order, { ...base, status: "changed", lines });

  it.each<[string, () => unknown, RegExp]>([
    ["a changed order without lines", changed([]), /PEPPOL-T76-R007/],
    [
      "lines on an accepted order",
      () =>
        toUblOrderResponse(order, {
          ...base,
          status: "accepted",
          lines: [{ id: "1", status: "accepted" }],
        }),
      /only a changed order has lines/,
    ],
    [
      "a line the order lacks",
      changed([{ id: "9", status: "rejected" }]),
      /has no line "9"/,
    ],
    [
      "an added line with an id of the order",
      changed([{ id: "1", status: "added", item: items.v1 }]),
      /already has a line "1"/,
    ],
    [
      "an added line without an item",
      changed([{ id: "3", status: "added" }]),
      /needs an item/,
    ],
    [
      "two answers to one line",
      changed([
        { id: "1", status: "accepted" },
        { id: "1", status: "rejected" },
      ]),
      /two lines have the id "1"/,
    ],
    [
      "a price in another currency",
      changed([{ id: "1", status: "changed", unitPrice: money(1n, "USD") }]),
      /one currency/,
    ],
  ])("refuses %s", (_name, write, message) => {
    expect(write).toThrow(message);
  });
});
