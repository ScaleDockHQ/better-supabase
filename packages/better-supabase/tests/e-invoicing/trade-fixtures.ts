import type {
  EInvoiceParty,
  UblItem,
  UblOrderSource,
  UblOrderSourceLine,
  UblShipmentSource,
} from "../../src/e-invoicing/index.ts";

import { money } from "../../src/commerce/money.ts";

export const at: Temporal.Instant = Temporal.Instant.from(
  "2026-12-01T09:30:15Z",
);

export interface TestLine extends UblOrderSourceLine {
  readonly variantId: string;
}

export const day = (value: string): Temporal.PlainDate =>
  Temporal.PlainDate.from(value);

export const buyer: EInvoiceParty = {
  name: "Garden Centre",
  legalName: "Garden Centre B.V.",
  endpoint: { scheme: "0106", id: "12345678" },
  address: {
    street: "Main 1",
    additionalStreet: "Hall 2",
    city: "Utrecht",
    postalCode: "3511 AA",
    country: "NL",
  },
  vatId: "NL123456789B01",
  legalId: { id: "12345678", scheme: "0106" },
  contact: { name: "Jo", phone: "+31 30 1", email: "jo@garden.example" },
};

export const seller: EInvoiceParty = {
  name: "Tools & Pots",
  endpoint: { scheme: "0106", id: "87654321" },
  address: { city: "Breda", country: "NL" },
  vatId: "NL987654321B01",
};

export const order: UblOrderSource<TestLine> = {
  number: "PO-2026-0007",
  currency: "EUR",
  note: "Ring <twice>",
  expectedAt: Temporal.Instant.from("2026-12-10T23:30:00Z"),
  lines: [
    { variantId: "v1", quantity: 12, unitCost: money(1250n, "EUR") },
    { variantId: "v2", quantity: 2.5, unitCost: money(399n, "EUR") },
  ],
};

export const items: Readonly<Record<"v1" | "v2", UblItem>> = {
  v1: {
    name: "Spade",
    description: "Steel, 120 cm",
    sellersId: "SP-1",
    buyersId: "4711",
    standardId: { id: "05704066204093" },
    taxRateBps: 2100,
  },
  v2: { name: "Potting soil", sellersId: "SO-2", unit: "kg", taxRateBps: 900 },
};

export const itemOf = (line: { readonly variantId: string }): UblItem =>
  line.variantId === "v1" ? items.v1 : items.v2;

export const shipment: UblShipmentSource = {
  reference: "SH-9",
  direction: "outbound",
  carrier: "postnl",
  trackingNumber: "3STEST1",
  from: { line1: "Quay 4", city: "Breda", country: "NL" },
  to: {
    company: "Garden Centre",
    line1: "Main 1",
    line2: "Dock 3",
    postalCode: "3511 AA",
    city: "Utrecht",
    country: "NL",
  },
  packages: [
    { id: "p1", position: 1, weightGrams: 2500 },
    { id: "p2", position: 2, weightGrams: 750 },
  ],
  lines: [
    {
      id: "l1",
      position: 1,
      direction: "outbound",
      variantId: "v1",
      locationId: "loc",
      quantity: "10",
    },
    {
      id: "l2",
      position: 2,
      direction: "return",
      variantId: "v2",
      locationId: "loc",
      quantity: "1",
      disposition: "restock",
    },
    {
      id: "l3",
      position: 3,
      direction: "outbound",
      variantId: "v2",
      locationId: "loc",
      quantity: "2.500",
    },
  ],
};

/** The text of each element with a name, in document order. */
export const tagsOf =
  (xml: string) =>
  (name: string): string[] =>
    [...xml.matchAll(new RegExp(`<${name}[^>]*>([^<]*)</${name}>`, "g"))].map(
      (match) => match[1] ?? "",
    );
