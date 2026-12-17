import type { Money } from "../commerce/money.ts";
import type { XmlParserModule } from "../core/xml.ts";
import type { EInvoiceTradeDocument } from "./channel.ts";
import type { EInvoiceAddress, EInvoiceParty } from "./party.ts";
import type { UblItem, UblPeriod } from "./trade-document.ts";
import type { Tree } from "./ubl-tree.ts";

import { isCurrency, money } from "../commerce/money.ts";
import { roundDiv } from "../core/round-div.ts";
import { temporal } from "../core/temporal-required.ts";
import { el } from "../core/xml.ts";
import { parseDocument } from "./parse-document.ts";
import {
  PEPPOL_ORDER_CUSTOMIZATION,
  PEPPOL_ORDER_ONLY_PROFILE,
  PEPPOL_ORDERING_PROFILE,
} from "./profiles.ts";
import {
  addressFrom,
  bpsOf,
  defined,
  exact,
  partyOf,
  required,
} from "./read.ts";
import {
  amountElement,
  issued,
  itemIds,
  itemTax,
  itemUnit,
  partyParts,
  periodOf,
  quantityOf,
  requireTwoDecimals,
  standardItemId,
  tradeDocument,
  withLineIds,
} from "./trade-document.ts";
import { attribute, child, children, text } from "./ubl-tree.ts";
import { addressOf } from "./ubl.ts";
import { decimalOf } from "./ubl-numbers.ts";
import { isTaxCategoryCode } from "./vat-categories.ts";

/** A line of the order; a line of the inventory block's purchase order fits. */
export interface UblOrderSourceLine {
  /**
   * The line's id in the document, which the seller's answer names. Defaults to
   * its position, from 1.
   */
  readonly id?: string;
  readonly quantity: number;
  /** The net price of one unit. */
  readonly unitCost: Money;
}

/**
 * The order to write. The `PurchaseOrderInput` you gave
 * `inventory.savePurchaseOrder` fits once it has its number.
 */
export interface UblOrderSource<
  L extends UblOrderSourceLine = UblOrderSourceLine,
> {
  readonly number?: string;
  readonly currency: string;
  readonly lines: readonly L[];
  readonly note?: string;
  /** When the goods should arrive, unless `requestedDelivery` says it. */
  readonly expectedAt?: Temporal.Instant;
}

export interface UblOrderOptions<
  L extends UblOrderSourceLine = UblOrderSourceLine,
> {
  /** Who orders, with its participant id. */
  readonly buyer: EInvoiceParty;
  /** The supplier, with its participant id. */
  readonly seller: EInvoiceParty;
  /** When the order was placed. */
  readonly issuedAt: Temporal.Instant;
  /** What a line orders. */
  readonly item: (line: L, index: number) => UblItem;
  /**
   * `ordering` (the default) asks for an order response; `order_only` is for a
   * seller that doesn't send one. The seller's SMP entry says which it takes.
   */
  readonly process?: "ordering" | "order_only";
  /** The last day the seller can accept the order. */
  readonly validUntil?: Temporal.PlainDate;
  /** The buyer's reference, such as a cost centre or a name. */
  readonly customerReference?: string;
  /** The quotation the order follows, such as the number of an awarded RFQ. */
  readonly quotationReference?: string;
  readonly contractReference?: string;
  /** Where the goods go when it is not the buyer's address. */
  readonly deliverTo?: {
    readonly name?: string;
    readonly address: EInvoiceAddress;
  };
  readonly requestedDelivery?: UblPeriod;
  /** The time zone that turns `expectedAt` into a day. Default `UTC`. */
  readonly timeZone?: string;
  readonly paymentTerms?: string;
  /**
   * The VAT of the order, such as the sum of `inventory.purchaseOrderTaxLines`.
   * Without it the order states its amounts without VAT.
   */
  readonly taxTotal?: Money;
}

const WRITER = "toUblOrder";
const READER = "fromUblOrder";

function requestedOf(
  order: UblOrderSource,
  options: Pick<UblOrderOptions, "requestedDelivery" | "timeZone">,
): UblPeriod | undefined {
  if (options.requestedDelivery !== undefined) {
    return options.requestedDelivery;
  }

  return order.expectedAt === undefined
    ? undefined
    : {
        end: order.expectedAt
          .toZonedDateTimeISO(options.timeZone ?? "UTC")
          .toPlainDate(),
      };
}

/**
 * Writes a purchase order as a Peppol BIS Ordering 3 order, a UBL 2.1 `Order`.
 * Each line's net amount is its quantity times its price, rounded to the cent,
 * and the total follows from the lines. It throws when the order has no number
 * or no lines, when a quantity or a price is negative, when a unit is unknown,
 * and when an amount is in another currency or has more than two decimals.
 */
export function toUblOrder<L extends UblOrderSourceLine>(
  order: UblOrderSource<L>,
  options: UblOrderOptions<L>,
): EInvoiceTradeDocument {
  const { buyer, seller } = options;
  const { currency, number } = order;

  if (number === undefined || number === "") {
    throw new TypeError(
      `${WRITER}: the order has no number; place it first, or give it one`,
    );
  }

  requireTwoDecimals(currency, WRITER);

  const amount = (name: string, value: Money): string =>
    amountElement(name, value, currency, WRITER);

  let total = 0n;

  const lines = withLineIds(order.lines, WRITER).map(({ line, id }, index) => {
    const item = options.item(line, index);
    const unitCode = itemUnit(item, WRITER);
    const quantity = quantityOf(line.quantity, item, WRITER);

    if (line.unitCost.amount < 0n) {
      throw new TypeError(`${WRITER}: "${item.name}" has a negative price`);
    }

    const { digits, scale } = decimalOf(line.quantity);
    const net = roundDiv(digits * line.unitCost.amount, scale);
    total += net;

    return el("cac:OrderLine", [
      el("cac:LineItem", [
        el("cbc:ID", id),
        el("cbc:Quantity", quantity, { unitCode }),
        amount("cbc:LineExtensionAmount", money(net, currency)),
        el("cac:Price", [amount("cbc:PriceAmount", line.unitCost)]),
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
      ]),
    ]);
  });

  const { taxTotal, deliverTo } = options;
  const lineTotal = money(total, currency);
  const inclusive = money(total + (taxTotal?.amount ?? 0n), currency);

  return tradeDocument("Order", number, [
    el("cbc:CustomizationID", PEPPOL_ORDER_CUSTOMIZATION),
    el(
      "cbc:ProfileID",
      options.process === "order_only"
        ? PEPPOL_ORDER_ONLY_PROFILE
        : PEPPOL_ORDERING_PROFILE,
    ),
    el("cbc:ID", number),
    ...issued(options.issuedAt),
    // UNCL 1001: 220 is an order.
    el("cbc:OrderTypeCode", "220"),
    el("cbc:Note", order.note),
    el("cbc:DocumentCurrencyCode", currency),
    el("cbc:CustomerReference", options.customerReference),
    el("cac:ValidityPeriod", [
      el("cbc:EndDate", options.validUntil?.toString()),
    ]),
    el("cac:QuotationDocumentReference", [
      el("cbc:ID", options.quotationReference),
    ]),
    el("cac:Contract", [el("cbc:ID", options.contractReference)]),
    el("cac:BuyerCustomerParty", [
      el(
        "cac:Party",
        partyParts(buyer, {
          name: true,
          vat: true,
          legalId: true,
          contact: true,
        }),
      ),
    ]),
    el("cac:SellerSupplierParty", [
      el(
        "cac:Party",
        partyParts(seller, { name: true, legalId: true, contact: true }),
      ),
    ]),
    el("cac:Delivery", [
      deliverTo === undefined
        ? undefined
        : el("cac:DeliveryLocation", [
            el("cbc:Name", deliverTo.name),
            el("cac:Address", addressOf(deliverTo.address)),
          ]),
      periodOf(
        "cac:RequestedDeliveryPeriod",
        requestedOf(order, options),
        WRITER,
      ),
    ]),
    el("cac:PaymentTerms", [el("cbc:Note", options.paymentTerms)]),
    taxTotal === undefined
      ? undefined
      : el("cac:TaxTotal", [amount("cbc:TaxAmount", taxTotal)]),
    el("cac:AnticipatedMonetaryTotal", [
      amount("cbc:LineExtensionAmount", lineTotal),
      ...(taxTotal === undefined
        ? []
        : [
            amount("cbc:TaxExclusiveAmount", lineTotal),
            amount("cbc:TaxInclusiveAmount", inclusive),
          ]),
      amount("cbc:PayableAmount", inclusive),
    ]),
    ...lines,
  ]);
}

/** A line of a received order. */
export interface UblOrderLine {
  /** The buyer's line id; an order response and a despatch advice name it. */
  readonly id: string;
  readonly item: UblItem;
  readonly quantity: number;
  /** The Recommendation 20 code the buyer wrote. */
  readonly unitCode?: string;
  /**
   * The price of one unit, when the order states one in whole minor units.
   * `price` has the text of any other.
   */
  readonly unitPrice?: Money;
  /** The price as written and the quantity it is for. */
  readonly price?: { readonly amount: string; readonly baseQuantity: string };
  /** The line's net amount, after its discounts and charges. */
  readonly net?: Money;
  readonly requestedDelivery?: UblPeriod;
  readonly note?: string;
}

/** A received order, ready to make an order of. */
export interface UblOrder {
  /** The buyer's order number. */
  readonly number: string;
  readonly issuedOn: Temporal.PlainDate;
  readonly currency: string;
  readonly buyer: EInvoiceParty;
  readonly seller: EInvoiceParty;
  /** Whether the buyer waits for an order response. */
  readonly process: "ordering" | "order_only";
  readonly note?: string;
  readonly customerReference?: string;
  readonly quotationReference?: string;
  readonly contractReference?: string;
  readonly validUntil?: Temporal.PlainDate;
  readonly deliverTo?: {
    readonly name?: string;
    readonly address: EInvoiceAddress;
  };
  readonly requestedDelivery?: UblPeriod;
  readonly paymentTerms?: string;
  /** Discounts and charges on the whole order. */
  readonly adjustments: readonly {
    readonly kind: "discount" | "charge";
    readonly reason?: string;
    readonly amount: Money;
  }[];
  readonly lines: readonly UblOrderLine[];
  readonly taxTotal?: Money;
  /** What the buyer expects to pay. */
  readonly payable?: Money;
}

export interface FromUblOrderOptions {
  /** The `fast-xml-parser` module, instead of loading it on first use. */
  readonly xmlParser?: XmlParserModule;
}

function periodFrom(tree: Tree | undefined): UblPeriod | undefined {
  const { PlainDate } = temporal();
  const start = text(tree, "StartDate");
  const end = text(tree, "EndDate");

  return start === undefined && end === undefined
    ? undefined
    : {
        ...(start === undefined ? {} : { start: PlainDate.from(start) }),
        ...(end === undefined ? {} : { end: PlainDate.from(end) }),
      };
}

/** An optional amount in the order's currency; another currency is refused. */
function amountFrom(
  tree: Tree | undefined,
  key: string,
  currency: string,
): Money | undefined {
  const value = text(tree, key);

  if (value === undefined) {
    return undefined;
  }

  const stated = attribute(tree, key, "currencyID");
  const found = exact(value, currency);

  if (found === undefined || (stated !== undefined && stated !== currency)) {
    throw new TypeError(
      `${READER}: ${key} "${value}" is not an amount in ${currency}`,
    );
  }

  return found;
}

function itemFrom(tree: Tree | undefined, unit: string | undefined): UblItem {
  const id = (key: string): string | undefined => text(child(tree, key), "ID");
  const standardId = id("StandardItemIdentification");

  const scheme = attribute(
    child(tree, "StandardItemIdentification"),
    "ID",
    "schemeID",
  );

  const tax = child(tree, "ClassifiedTaxCategory");
  const category = text(tax, "ID");

  return {
    name: required(tree, "Name", "item name", READER),
    ...defined({
      description: text(tree, "Description"),
      sellersId: id("SellersItemIdentification"),
      buyersId: id("BuyersItemIdentification"),
      manufacturersId: id("ManufacturersItemIdentification"),
      unit,
    }),
    ...(standardId === undefined
      ? {}
      : { standardId: { id: standardId, ...defined({ scheme }) } }),
    ...(tax === undefined ? {} : { taxRateBps: bpsOf(text(tax, "Percent")) }),
    ...(category !== undefined && isTaxCategoryCode(category)
      ? { taxCategory: category }
      : {}),
  };
}

function lineFrom(line: Tree, currency: string): UblOrderLine {
  const item = child(line, "LineItem");
  const written = required(item, "Quantity", "line quantity", READER);
  const quantity = Number(written);

  if (!/^\d+(?:\.\d+)?$/.test(written)) {
    throw new TypeError(
      `${READER}: ${JSON.stringify(written)} is not a quantity of 0 or more`,
    );
  }

  const unitCode = attribute(item, "Quantity", "unitCode");
  const price = child(item, "Price");
  const priceAmount = text(price, "PriceAmount");
  const baseQuantity = text(price, "BaseQuantity") ?? "1";
  const unitPrice = exact(priceAmount, currency);
  const net = amountFrom(item, "LineExtensionAmount", currency);

  const requestedDelivery = periodFrom(
    child(child(item, "Delivery"), "RequestedDeliveryPeriod"),
  );

  return {
    id: required(item, "ID", "line id", READER),
    item: itemFrom(child(item, "Item"), unitCode),
    quantity,
    ...defined({ unitCode, note: text(line, "Note") }),
    ...(unitPrice === undefined || Number(baseQuantity) !== 1
      ? {}
      : { unitPrice }),
    ...(priceAmount === undefined
      ? {}
      : { price: { amount: priceAmount, baseQuantity } }),
    ...(net === undefined ? {} : { net }),
    ...(requestedDelivery === undefined ? {} : { requestedDelivery }),
  };
}

/**
 * Reads a Peppol BIS Ordering 3 order, or another UBL 2.x `Order`, into plain
 * data: the parties, the lines with the buyer's line ids, and what the buyer
 * expects to pay. Loads `fast-xml-parser` on first use. It reads the document
 * only: match the buyer to a company and the items to variants before you make
 * an order of it, and take prices from your own price list.
 */
export async function fromUblOrder(
  xml: string,
  options: FromUblOrderOptions = {},
): Promise<UblOrder> {
  const root = child(
    await parseDocument(xml, READER, options.xmlParser),
    "Order",
  );

  if (root === undefined) {
    throw new TypeError(`${READER}: the document is not a UBL Order`);
  }

  const currency = required(root, "DocumentCurrencyCode", "currency", READER);

  if (!isCurrency(currency)) {
    throw new TypeError(
      `${READER}: ${JSON.stringify(currency)} is not an ISO 4217 currency`,
    );
  }

  const { PlainDate } = temporal();
  const lines = children(root, "OrderLine");

  if (lines.length === 0) {
    throw new TypeError(`${READER}: the order has no lines`);
  }

  const delivery = child(root, "Delivery");
  const location = child(delivery, "DeliveryLocation");
  const address = child(location, "Address");
  const validUntil = text(child(root, "ValidityPeriod"), "EndDate");
  const taxTotal = amountFrom(child(root, "TaxTotal"), "TaxAmount", currency);

  const payable = amountFrom(
    child(root, "AnticipatedMonetaryTotal"),
    "PayableAmount",
    currency,
  );

  const requestedDelivery = periodFrom(
    child(delivery, "RequestedDeliveryPeriod"),
  );

  return {
    number: required(root, "ID", "number", READER),
    issuedOn: PlainDate.from(required(root, "IssueDate", "issue date", READER)),
    currency,
    buyer: partyOf(root, "BuyerCustomerParty", READER),
    seller: partyOf(root, "SellerSupplierParty", READER),
    process:
      text(root, "ProfileID") === PEPPOL_ORDER_ONLY_PROFILE
        ? "order_only"
        : "ordering",
    ...defined({
      note: text(root, "Note"),
      customerReference: text(root, "CustomerReference"),
      quotationReference: text(child(root, "QuotationDocumentReference"), "ID"),
      contractReference: text(child(root, "Contract"), "ID"),
      paymentTerms: text(child(root, "PaymentTerms"), "Note"),
    }),
    ...(validUntil === undefined
      ? {}
      : { validUntil: PlainDate.from(validUntil) }),
    ...(address === undefined
      ? {}
      : {
          deliverTo: {
            ...defined({ name: text(location, "Name") }),
            address: addressFrom(address),
          },
        }),
    ...(requestedDelivery === undefined ? {} : { requestedDelivery }),
    adjustments: children(root, "AllowanceCharge").map((part) => ({
      kind:
        text(part, "ChargeIndicator") === "true"
          ? ("charge" as const)
          : ("discount" as const),
      ...defined({ reason: text(part, "AllowanceChargeReason") }),
      amount: amountFrom(part, "Amount", currency) ?? money(0n, currency),
    })),
    lines: lines.map((line) => lineFrom(line, currency)),
    ...(taxTotal === undefined ? {} : { taxTotal }),
    ...(payable === undefined ? {} : { payable }),
  };
}
