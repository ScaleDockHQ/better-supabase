import type { Money } from "../commerce/money.ts";
import type { EInvoiceTradeDocument } from "./channel.ts";
import type { EInvoiceParty } from "./party.ts";
import type { UblItem, UblPeriod } from "./trade-document.ts";

import { temporal } from "../core/temporal-required.ts";
import { el } from "../core/xml.ts";
import {
  PEPPOL_CATALOGUE_CUSTOMIZATION,
  PEPPOL_CATALOGUE_PROFILE,
} from "./profiles.ts";
import {
  amountElement,
  issued,
  itemIds,
  itemTax,
  itemUnit,
  partyParts,
  periodOf,
  quantityOf,
  requireItemId,
  standardItemId,
  tradeDocument,
  withLineIds,
} from "./trade-document.ts";

/** A price of the list; a `Price` of the catalog block fits. */
export interface UblCataloguePrice {
  /** The line's id in the catalogue. Defaults to its position, from 1. */
  readonly id?: string;
  /** The net price of one unit. */
  readonly amount: Money;
  /** The least a customer can order. */
  readonly minimumQuantity?: number;
  /** The most a customer can order at once. */
  readonly maximumQuantity?: number;
  /** When the price applies, within the catalogue's own period. */
  readonly valid?: UblPeriod;
}

/** A price list with its prices. */
export interface UblPriceList<L extends UblCataloguePrice = UblCataloguePrice> {
  readonly name?: string;
  readonly prices: readonly L[];
}

export interface UblCatalogueOptions<
  L extends UblCataloguePrice = UblCataloguePrice,
> {
  /** The catalogue's own number. */
  readonly id: string;
  /** Who sends the catalogue, the supplier, with its participant id. */
  readonly provider: EInvoiceParty;
  /** The customer it is for, with its participant id. */
  readonly receiver: EInvoiceParty;
  readonly issuedAt: Temporal.Instant;
  /** The first and the last day the catalogue applies; at least one of them. */
  readonly valid: UblPeriod;
  /** A version of the catalogue, such as `2`. */
  readonly version?: string;
  /**
   * What the catalogue does to the one sent before: `Add` a first one,
   * `Replace`, `Update` or `Delete` it. Peppol reads a catalogue without an
   * action as `Replace`.
   */
  readonly action?: "Add" | "Replace" | "Update" | "Delete";
  readonly contractReference?: string;
  /** What a price is for. */
  readonly item: (price: L, index: number) => UblItem;
}

const WRITER = "toUblCatalogue";

/** Refuses a period outside `outer` (PEPPOL-T19-R011). */
function requireWithin(
  inner: UblPeriod,
  outer: UblPeriod,
  item: UblItem,
): void {
  const { PlainDate } = temporal();

  const before = (
    a: Temporal.PlainDate | undefined,
    b: Temporal.PlainDate | undefined,
  ): boolean =>
    a !== undefined && b !== undefined && PlainDate.compare(a, b) < 0;

  if (
    before(inner.start, outer.start) ||
    before(inner.end, outer.start) ||
    before(outer.end, inner.start) ||
    before(outer.end, inner.end)
  ) {
    throw new TypeError(
      `${WRITER}: the price of "${item.name}" applies outside the catalogue's period (PEPPOL-T19-R011)`,
    );
  }
}

/**
 * Writes a price list as a Peppol BIS Catalogue without response 3, a UBL 2.1
 * `Catalogue`, so a customer can order from it. Prices are net and per unit. It
 * throws when the list has no prices, when the catalogue has no period, when an
 * item has no seller's or standard number (PEPPOL-T19-R012), when a price is
 * negative or applies outside the catalogue's period, and when a unit is
 * unknown.
 */
export function toUblCatalogue<L extends UblCataloguePrice>(
  priceList: UblPriceList<L>,
  options: UblCatalogueOptions<L>,
): EInvoiceTradeDocument {
  const { valid } = options;

  if (valid.start === undefined && valid.end === undefined) {
    throw new TypeError(
      `${WRITER}: the catalogue needs a first or a last day in valid`,
    );
  }

  const lines = withLineIds(priceList.prices, WRITER).map(
    ({ line: price, id }, index) => {
      const item = options.item(price, index);
      const { minimumQuantity, maximumQuantity } = price;

      requireItemId(item, WRITER);

      if (price.amount.amount < 0n) {
        throw new TypeError(`${WRITER}: "${item.name}" has a negative price`);
      }

      if (
        minimumQuantity !== undefined &&
        maximumQuantity !== undefined &&
        maximumQuantity < minimumQuantity
      ) {
        throw new TypeError(
          `${WRITER}: "${item.name}" can be ordered at most ${maximumQuantity} and at least ${minimumQuantity} (PEPPOL-T19-R010)`,
        );
      }

      if (price.valid !== undefined) {
        requireWithin(price.valid, valid, item);
      }

      const unitCode = itemUnit(item, WRITER);

      const quantity = (name: string, value: number | undefined) =>
        value === undefined
          ? undefined
          : el(name, quantityOf(value, item, WRITER), { unitCode });

      return el("cac:CatalogueLine", [
        el("cbc:ID", id),
        el("cbc:OrderableIndicator", "true"),
        el("cbc:OrderableUnit", unitCode),
        quantity("cbc:MinimumOrderQuantity", minimumQuantity),
        quantity("cbc:MaximumOrderQuantity", maximumQuantity),
        el("cac:RequiredItemLocationQuantity", [
          el("cac:Price", [
            amountElement(
              "cbc:PriceAmount",
              price.amount,
              price.amount.currency,
              WRITER,
            ),
            el("cbc:BaseQuantity", "1", { unitCode }),
            periodOf("cac:ValidityPeriod", price.valid, WRITER),
          ]),
        ]),
        el("cac:Item", [
          el("cbc:Description", item.description),
          el("cbc:Name", item.name),
          ...itemIds(item),
          el("cac:ManufacturersItemIdentification", [
            el("cbc:ID", item.manufacturersId),
          ]),
          standardItemId(item),
          itemTax(item, WRITER),
        ]),
      ]);
    },
  );

  return tradeDocument("Catalogue", options.id, [
    el("cbc:CustomizationID", PEPPOL_CATALOGUE_CUSTOMIZATION),
    el("cbc:ProfileID", PEPPOL_CATALOGUE_PROFILE),
    el("cbc:ID", options.id),
    el("cbc:ActionCode", options.action),
    el("cbc:Name", priceList.name),
    // A catalogue states its day only.
    issued(options.issuedAt)[0],
    el("cbc:VersionID", options.version),
    periodOf("cac:ValidityPeriod", valid, WRITER),
    el("cac:ReferencedContract", [el("cbc:ID", options.contractReference)]),
    el("cac:ProviderParty", partyParts(options.provider, { legalId: true })),
    el("cac:ReceiverParty", partyParts(options.receiver, { legalId: true })),
    ...lines,
  ]);
}
