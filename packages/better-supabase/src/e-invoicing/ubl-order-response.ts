import type { Money } from "../commerce/money.ts";
import type { Child } from "../core/xml.ts";
import type { EInvoiceTradeDocument } from "./channel.ts";
import type { EInvoiceParty } from "./party.ts";
import type { UblItem, UblPeriod } from "./trade-document.ts";

import { el } from "../core/xml.ts";
import {
  PEPPOL_ORDER_RESPONSE_CUSTOMIZATION,
  PEPPOL_ORDERING_PROFILE,
} from "./profiles.ts";
import {
  amountElement,
  issued,
  itemIds,
  itemUnit,
  periodOf,
  quantityOf,
  standardItemId,
  tradeDocument,
  withLineIds,
} from "./trade-document.ts";

/**
 * The seller's answer to a whole order, with its UNCL 4343 code in the Peppol
 * subset.
 */
export const ORDER_RESPONSE_CODES = {
  acknowledged: "AB",
  accepted: "AP",
  changed: "CA",
  rejected: "RE",
} as const;

export type OrderResponseStatus = keyof typeof ORDER_RESPONSE_CODES;

/** What happens to one line, with its UNCL 1229 code in the Peppol subset. */
export const ORDER_RESPONSE_LINE_CODES = {
  added: "1",
  changed: "3",
  accepted: "5",
  rejected: "7",
  already_delivered: "42",
} as const;

export type OrderResponseLineStatus = keyof typeof ORDER_RESPONSE_LINE_CODES;

/** The order that is answered; what `fromUblOrder` returns fits. */
export interface UblAnsweredOrder {
  /** The buyer's order number. */
  readonly number: string;
  readonly currency: string;
  readonly buyer: EInvoiceParty;
  readonly seller: EInvoiceParty;
  readonly customerReference?: string;
  readonly lines: readonly { readonly id: string; readonly item: UblItem }[];
}

/** The answer to one line, for a `changed` order. */
export interface UblOrderResponseLine {
  /** The buyer's line id; a new one for an `added` line. */
  readonly id: string;
  readonly status: OrderResponseLineStatus;
  /** The quantity the seller delivers instead. */
  readonly quantity?: number;
  /** The price of one unit the seller asks instead. */
  readonly unitPrice?: Money;
  readonly promisedDelivery?: UblPeriod;
  readonly note?: string;
  /** The item of an `added` line; other lines take it from the order. */
  readonly item?: UblItem;
  /** The item the seller delivers in place of the ordered one. */
  readonly substitute?: UblItem;
}

export interface UblOrderResponseOptions {
  /**
   * `acknowledged` (received, an answer follows), `accepted` as it is,
   * `rejected`, or `changed`: accepted with the changes in `lines`.
   */
  readonly status: OrderResponseStatus;
  /** The response's own number. */
  readonly id: string;
  readonly issuedAt: Temporal.Instant;
  /** The seller's number for the order, such as `Order.number`. */
  readonly salesOrderId?: string;
  readonly note?: string;
  readonly promisedDelivery?: UblPeriod;
  /** One per line that gets an answer; only with `changed`, and needed there. */
  readonly lines?: readonly UblOrderResponseLine[];
}

const WRITER = "toUblOrderResponse";

const answeringParty = (role: string, party: EInvoiceParty): string =>
  el(role, [
    el("cac:Party", [
      el("cbc:EndpointID", party.endpoint.id, {
        schemeID: party.endpoint.scheme,
      }),
      el("cac:PartyLegalEntity", [
        el("cbc:RegistrationName", party.legalName ?? party.name),
      ]),
    ]),
  ]);

const promised = (period: UblPeriod | undefined): Child =>
  el("cac:Delivery", [periodOf("cac:PromisedDeliveryPeriod", period, WRITER)]);

/**
 * Writes the seller's answer to a received order as a Peppol BIS Ordering 3
 * order response, a UBL 2.1 `OrderResponse`. Only a `changed` order has lines,
 * and it needs at least one (PEPPOL-T76-R007 to R010). It throws when that does
 * not hold, when a line names no line of the order, and when an `added` line
 * has no item.
 */
export function toUblOrderResponse(
  order: UblAnsweredOrder,
  options: UblOrderResponseOptions,
): EInvoiceTradeDocument {
  const answers = options.lines ?? [];

  if (options.status === "changed" && answers.length === 0) {
    throw new TypeError(
      `${WRITER}: a changed order needs the lines that change (PEPPOL-T76-R007)`,
    );
  }

  if (options.status !== "changed" && answers.length > 0) {
    throw new TypeError(
      `${WRITER}: only a changed order has lines, and this one is ${options.status} (PEPPOL-T76-R008 to R010)`,
    );
  }

  const { currency } = order;
  const ordered = new Map(order.lines.map((line) => [line.id, line.item]));

  const lineOf = (answer: UblOrderResponseLine): string => {
    const known = ordered.get(answer.id);

    if (answer.status === "added" ? known !== undefined : known === undefined) {
      throw new TypeError(
        answer.status === "added"
          ? `${WRITER}: the order already has a line "${answer.id}"; give an added line an id of its own`
          : `${WRITER}: the order has no line "${answer.id}"`,
      );
    }

    const item = answer.item ?? known;

    if (item === undefined) {
      throw new TypeError(
        `${WRITER}: the added line "${answer.id}" needs an item`,
      );
    }

    const { substitute } = answer;

    return el("cac:OrderLine", [
      el("cac:LineItem", [
        el("cbc:ID", answer.id),
        el("cbc:Note", answer.note),
        el("cbc:LineStatusCode", ORDER_RESPONSE_LINE_CODES[answer.status]),
        answer.quantity === undefined
          ? undefined
          : el("cbc:Quantity", quantityOf(answer.quantity, item, WRITER), {
              unitCode: itemUnit(item, WRITER),
            }),
        promised(answer.promisedDelivery),
        answer.unitPrice === undefined
          ? undefined
          : el("cac:Price", [
              amountElement(
                "cbc:PriceAmount",
                answer.unitPrice,
                currency,
                WRITER,
              ),
            ]),
        el("cac:Item", [
          el("cbc:Name", item.name),
          ...itemIds(item),
          standardItemId(item),
        ]),
      ]),
      substitute === undefined
        ? undefined
        : el("cac:SellerSubstitutedLineItem", [
            el("cbc:ID", answer.id),
            el("cac:Item", [
              el("cbc:Name", substitute.name),
              ...itemIds(substitute, false),
              standardItemId(substitute),
            ]),
          ]),
      el("cac:OrderLineReference", [el("cbc:LineID", answer.id)]),
    ]);
  };

  const lines =
    answers.length === 0
      ? []
      : withLineIds(answers, WRITER).map(({ line }) => lineOf(line));

  return tradeDocument("OrderResponse", options.id, [
    el("cbc:CustomizationID", PEPPOL_ORDER_RESPONSE_CUSTOMIZATION),
    el("cbc:ProfileID", PEPPOL_ORDERING_PROFILE),
    el("cbc:ID", options.id),
    el("cbc:SalesOrderID", options.salesOrderId),
    ...issued(options.issuedAt),
    el("cbc:OrderResponseCode", ORDER_RESPONSE_CODES[options.status]),
    el("cbc:Note", options.note),
    el("cbc:DocumentCurrencyCode", currency),
    el("cbc:CustomerReference", order.customerReference),
    el("cac:OrderReference", [el("cbc:ID", order.number)]),
    answeringParty("cac:SellerSupplierParty", order.seller),
    answeringParty("cac:BuyerCustomerParty", order.buyer),
    promised(options.promisedDelivery),
    ...lines,
  ]);
}
