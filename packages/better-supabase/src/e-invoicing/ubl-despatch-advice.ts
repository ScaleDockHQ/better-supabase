import type { ShipmentLine } from "../blocks/shipments/lines.ts";
import type { Shipment } from "../blocks/shipments/shipments.ts";
import type { EInvoiceTradeDocument } from "./channel.ts";
import type { EInvoiceParty } from "./party.ts";
import type { UblItem, UblPeriod } from "./trade-document.ts";

import { el } from "../core/xml.ts";
import {
  PEPPOL_DESPATCH_ADVICE_CUSTOMIZATION,
  PEPPOL_DESPATCH_ADVICE_PROFILE,
} from "./profiles.ts";
import {
  issued,
  itemIds,
  itemUnit,
  partyParts,
  periodOf,
  quantityOf,
  requireItemId,
  standardItemId,
  tradeDocument,
} from "./trade-document.ts";
import { quantityText } from "./ubl-numbers.ts";
import { addressOf } from "./ubl.ts";

/** The shipment fields the document states; a `Shipment` of the block fits. */
export type UblShipmentSource = Pick<
  Shipment,
  "reference" | "from" | "to" | "packages" | "lines"
> &
  Partial<Pick<Shipment, "carrier" | "trackingNumber" | "direction">>;

/** What a shipment line delivers. */
export interface UblDespatchItem extends UblItem {
  /** The buyer's order line it fills, from the order's line ids. */
  readonly orderLineId: string;
  /** The buyer's order, when the shipment fills more than one. */
  readonly orderNumber?: string;
  /** What is still to come for the order line, and why. */
  readonly outstanding?: { readonly quantity: number; readonly reason: string };
  /** Only for goods tracked by lot. */
  readonly lot?: { readonly code: string; readonly expiresOn?: string };
  /** Only for goods tracked by serial number. */
  readonly serials?: readonly string[];
}

export interface UblDespatchAdviceOptions {
  /** Who sends the goods, with its participant id. */
  readonly supplier: EInvoiceParty;
  /** Who receives them, with its participant id. */
  readonly customer: EInvoiceParty;
  /** The advice's own number. Defaults to the shipment's reference. */
  readonly id?: string;
  readonly issuedAt: Temporal.Instant;
  /** The buyer's order number. */
  readonly orderNumber?: string;
  /** When the goods left. */
  readonly despatchedOn?: Temporal.PlainDate;
  readonly estimatedDelivery?: UblPeriod;
  readonly note?: string;
  /**
   * What a line delivers. The lines of the block name a variant and a location,
   * so the app gives the item and the order line it fills.
   */
  readonly item: (line: ShipmentLine, index: number) => UblDespatchItem;
}

const WRITER = "toUblDespatchAdvice";

/** The item's serial numbers and lot, one instance per serial. */
function instances(item: UblDespatchItem): string[] {
  const lot =
    item.lot === undefined
      ? undefined
      : el("cac:LotIdentification", [
          el("cbc:LotNumberID", item.lot.code),
          el("cbc:ExpiryDate", item.lot.expiresOn),
        ]);

  const serials = item.serials ?? [];

  if (serials.length === 0) {
    return [el("cac:ItemInstance", [lot])];
  }

  return serials.map((serial) =>
    el("cac:ItemInstance", [el("cbc:SerialID", serial), lot]),
  );
}

/**
 * Writes a shipment as a Peppol BIS Despatch Advice 3, a UBL 2.1
 * `DespatchAdvice`, so the customer knows what is on its way. Only outbound
 * lines go in; returns stay out. It throws for an inbound shipment, for one
 * without outbound lines, for an item without a seller's or a standard number
 * (PEPPOL-T16-R003), and for an unknown unit.
 */
export function toUblDespatchAdvice(
  shipment: UblShipmentSource,
  options: UblDespatchAdviceOptions,
): EInvoiceTradeDocument {
  if (shipment.direction === "inbound") {
    throw new TypeError(
      `${WRITER}: the shipment is inbound; a despatch advice announces goods you send`,
    );
  }

  const outbound = shipment.lines.filter(
    (line) => line.direction === "outbound",
  );

  if (outbound.length === 0) {
    throw new TypeError(
      `${WRITER}: the shipment has no outbound lines; set them with setLines first`,
    );
  }

  const id = options.id ?? shipment.reference;

  const items = outbound.map((line, index) => ({
    line,
    item: options.item(line, index),
  }));

  const orders = new Set(
    [options.orderNumber, ...items.map(({ item }) => item.orderNumber)].filter(
      (number) => number !== undefined,
    ),
  );

  const grams = shipment.packages.reduce(
    (sum, parcel) => sum + parcel.weightGrams,
    0,
  );

  const carrier =
    shipment.carrier === undefined
      ? undefined
      : el("cac:Consignment", [
          el("cbc:ID", shipment.trackingNumber ?? shipment.reference),
          el("cac:CarrierParty", [
            el("cac:PartyName", [el("cbc:Name", shipment.carrier)]),
          ]),
        ]);

  const { from, to } = shipment;

  const lines = items.map(({ line, item }, index) => {
    requireItemId(item, WRITER);

    const unitCode = itemUnit(item, WRITER);
    const orderNumber = item.orderNumber ?? options.orderNumber;
    const { outstanding } = item;

    return el("cac:DespatchLine", [
      el("cbc:ID", String(index + 1)),
      el(
        "cbc:DeliveredQuantity",
        quantityOf(Number(line.quantity), item, WRITER),
        { unitCode },
      ),
      ...(outstanding === undefined
        ? []
        : [
            el(
              "cbc:OutstandingQuantity",
              quantityOf(outstanding.quantity, item, WRITER),
              { unitCode },
            ),
            el("cbc:OutstandingReason", outstanding.reason),
          ]),
      el("cac:OrderLineReference", [
        el("cbc:LineID", item.orderLineId),
        el("cac:OrderReference", [el("cbc:ID", orderNumber)]),
      ]),
      el("cac:Item", [
        el("cbc:Name", item.name),
        ...itemIds(item),
        standardItemId(item),
        ...instances(item),
      ]),
    ]);
  });

  const address = (value: typeof to): string[] =>
    addressOf({
      country: value.country,
      street: value.line1,
      city: value.city,
      ...(value.line2 === undefined ? {} : { additionalStreet: value.line2 }),
      ...(value.postalCode === undefined
        ? {}
        : { postalCode: value.postalCode }),
      ...(value.state === undefined ? {} : { region: value.state }),
    }).filter((part) => part !== undefined);

  return tradeDocument("DespatchAdvice", id, [
    el("cbc:CustomizationID", PEPPOL_DESPATCH_ADVICE_CUSTOMIZATION),
    el("cbc:ProfileID", PEPPOL_DESPATCH_ADVICE_PROFILE),
    el("cbc:ID", id),
    ...issued(options.issuedAt),
    el("cbc:Note", options.note),
    ...[...orders].map((number) =>
      el("cac:OrderReference", [el("cbc:ID", number)]),
    ),
    el("cac:DespatchSupplierParty", [
      el("cac:Party", partyParts(options.supplier, { contact: true })),
    ]),
    el("cac:DeliveryCustomerParty", [
      el("cac:Party", partyParts(options.customer, {})),
    ]),
    el("cac:Shipment", [
      el("cbc:ID", shipment.reference),
      grams === 0
        ? undefined
        : el("cbc:GrossWeightMeasure", quantityText(grams / 1000), {
            unitCode: "KGM",
          }),
      shipment.packages.length === 0
        ? undefined
        : el(
            "cbc:TotalTransportHandlingUnitQuantity",
            String(shipment.packages.length),
          ),
      carrier,
      el("cac:Delivery", [
        el("cbc:TrackingID", shipment.trackingNumber),
        periodOf(
          "cac:EstimatedDeliveryPeriod",
          options.estimatedDelivery,
          WRITER,
        ),
        el("cac:DeliveryParty", [
          el("cac:PartyName", [
            el("cbc:Name", to.company ?? to.name ?? options.customer.name),
          ]),
          el("cac:PostalAddress", address(to)),
        ]),
        el("cac:Despatch", [
          el("cbc:ActualDespatchDate", options.despatchedOn?.toString()),
          el("cac:DespatchAddress", address(from)),
        ]),
      ]),
    ]),
    ...lines,
  ]);
}
