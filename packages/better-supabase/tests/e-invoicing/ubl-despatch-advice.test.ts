import { describe, expect, it } from "vitest";

import { toUblDespatchAdvice } from "../../src/e-invoicing/index.ts";
import {
  at,
  buyer,
  day,
  itemOf,
  seller,
  shipment,
  tagsOf,
} from "./trade-fixtures.ts";

const base = {
  supplier: seller,
  customer: buyer,
  issuedAt: at,
  item: (line: { readonly variantId: string }) => ({
    ...itemOf(line),
    orderLineId: line.variantId === "v1" ? "1" : "2",
  }),
};

describe("toUblDespatchAdvice", () => {
  it("announces the outbound lines and leaves returns out", () => {
    const document = toUblDespatchAdvice(shipment, {
      ...base,
      orderNumber: "PO-1",
      despatchedOn: day("2026-12-02"),
    });

    const tags = tagsOf(document.xml);

    expect(document).toMatchObject({ type: "DespatchAdvice", id: "SH-9" });
    expect(tags("cbc:DeliveredQuantity")).toEqual(["10", "2.5"]);
    expect(tags("cbc:LineID")).toEqual(["1", "2"]);
    expect(tags("cbc:GrossWeightMeasure")).toEqual(["3.25"]);
    expect(tags("cbc:TotalTransportHandlingUnitQuantity")).toEqual(["2"]);
    expect(tags("cbc:TrackingID")).toEqual(["3STEST1"]);
    expect(tags("cbc:ActualDespatchDate")).toEqual(["2026-12-02"]);
  });

  it("names every order it fills, each once", () => {
    const { xml } = toUblDespatchAdvice(shipment, {
      ...base,
      item: (line) => ({
        ...base.item(line),
        orderNumber: line.variantId === "v1" ? "PO-1" : "PO-2",
      }),
    });

    expect(
      [
        ...xml
          .slice(0, xml.indexOf("<cac:DespatchSupplierParty>"))
          .matchAll(/<cac:OrderReference><cbc:ID>([^<]+)/g),
      ].map((match) => match[1]),
    ).toEqual(["PO-1", "PO-2"]);
  });

  it("writes an instance per serial number, and the lot", () => {
    const { xml } = toUblDespatchAdvice(shipment, {
      ...base,
      item: (line) => ({
        ...base.item(line),
        ...(line.variantId === "v1"
          ? {
              serials: ["A1", "A2"],
              outstanding: { quantity: 2, reason: "Out of stock" },
            }
          : { lot: { code: "L7", expiresOn: "2027-06-01" } }),
      }),
    });

    const tags = tagsOf(xml);

    expect(tags("cbc:SerialID")).toEqual(["A1", "A2"]);
    expect(tags("cbc:LotNumberID")).toEqual(["L7"]);
    expect(tags("cbc:ExpiryDate")).toEqual(["2027-06-01"]);
    expect(tags("cbc:OutstandingQuantity")).toEqual(["2"]);
    expect(tags("cbc:OutstandingReason")).toEqual(["Out of stock"]);
  });

  it.each<[string, () => unknown, RegExp]>([
    [
      "an inbound shipment",
      () => toUblDespatchAdvice({ ...shipment, direction: "inbound" }, base),
      /is inbound/,
    ],
    [
      "a shipment without outbound lines",
      () => toUblDespatchAdvice({ ...shipment, lines: [] }, base),
      /no outbound lines/,
    ],
    [
      "an item nobody can look up",
      () =>
        toUblDespatchAdvice(shipment, {
          ...base,
          item: () => ({ name: "X", orderLineId: "1" }),
        }),
      /needs a sellersId or a standardId/,
    ],
  ])("refuses %s", (_name, write, message) => {
    expect(write).toThrow(message);
  });
});
