import type { Money } from "../../commerce/money.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { BlockCall } from "../shared.ts";
import type { InvoicedSources } from "./sources.ts";

import { amountText } from "../money-codec.ts";
import { compact } from "../sales-shared.ts";
import { invoicedSourcesOf } from "./sources.ts";

/** A part of a source document's line. */
export interface ConversionLine {
  /** The id of the source document's line. */
  readonly id: string;
  readonly quantity: number;
}

/** Keys of `create`'s SQL attributes, such as `termsDays` and `note`. */
type ConversionAttrs = Readonly<Record<string, unknown>>;

/**
 * Draft invoices from one source document. Each links the invoice to its source
 * in `document-links`, takes no more than the source has left, and hands it
 * back when the invoice is voided or deleted.
 */
export interface InvoiceConversions<I> {
  /**
   * Bills what an order delivered and no invoice has yet, one draft per billing
   * party and currency. Fails with `INVOICE_SOURCE_BILLED` when the order's
   * quote was invoiced on its own. Needs `invoices.create` and `orders.read`.
   */
  fromOrder(input: {
    readonly orderId: string;
    /** Who is billed, for an order without a buyer. Default: its quote's. */
    readonly party?: { readonly type: string; readonly id: string } | undefined;
    readonly lines?: readonly ConversionLine[] | undefined;
    readonly title?: string | undefined;
    readonly attrs?: ConversionAttrs | undefined;
  }): AsyncResult<InvoicedSources>;
  /**
   * Bills a part of an active contract's value, or what is left of it. Fails
   * with `INVOICE_CONTRACT_AMOUNT` when the contract has less left. Needs
   * `invoices.create` and `contracts.read`.
   */
  fromContract(input: {
    readonly contractId: string;
    /** Before tax. Required for a contract without a value. */
    readonly amount?: Money | undefined;
    /** The line's text. Default: the contract's title. */
    readonly description?: string | undefined;
    readonly taxRateBps?: number | undefined;
    readonly attrs?: ConversionAttrs | undefined;
  }): AsyncResult<I>;
  /**
   * The draft purchase bill of what a purchase order received and no bill has
   * yet, at the order's unit costs. Needs `invoices.purchase` and
   * `inventory.read`.
   */
  fromPurchaseOrder(input: {
    readonly purchaseOrderId: string;
    readonly lines?: readonly ConversionLine[] | undefined;
    /** The supplier's own invoice number. */
    readonly supplierReference?: string | undefined;
    readonly attrs?: ConversionAttrs | undefined;
  }): AsyncResult<I>;
}

/** The one-source conversions of the invoices client. */
export function invoiceConversions<I>(
  call: BlockCall,
  invoice: (
    fn: string,
    args: Readonly<Record<string, unknown>>,
  ) => AsyncResult<I>,
): InvoiceConversions<I> {
  return {
    fromOrder: ({ orderId, attrs, ...rest }) =>
      call(
        "invoice_from_order",
        { order_id: orderId, attrs: { ...attrs, ...compact(rest) } },
        (value) => invoicedSourcesOf(value, "invoice_from_order"),
      ),
    fromContract: ({ contractId, attrs, amount, ...rest }) =>
      invoice("invoice_from_contract", {
        contract: contractId,
        attrs: {
          ...attrs,
          ...compact(rest),
          ...(amount === undefined
            ? {}
            : { amount: amountText(amount), currency: amount.currency }),
        },
      }),
    fromPurchaseOrder: ({ purchaseOrderId, attrs, ...rest }) =>
      invoice("invoice_from_purchase_order", {
        purchase_order: purchaseOrderId,
        attrs: { ...attrs, ...compact(rest) },
      }),
  };
}
