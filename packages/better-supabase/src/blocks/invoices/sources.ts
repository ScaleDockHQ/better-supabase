import type { Money } from "../../commerce/money.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { BlockCall } from "../shared.ts";

import { moneyOf } from "../money-codec.ts";
import { compact } from "../sales-shared.ts";
import { optionalText, recordOf, recordsOf, textOf } from "../shared.ts";

/** A source `invoiceFromSources` bills. */
export type InvoiceSource =
  | {
      readonly type: "order";
      readonly id: string;
      /** Invoice only these lines, each up to a whole quantity. */
      readonly lines?: readonly {
        readonly id: string;
        readonly quantity: number;
      }[];
    }
  | { readonly type: "shipment"; readonly id: string }
  | {
      readonly type: "time";
      readonly scope?: {
        readonly subject?: { readonly type: string; readonly id: string };
        readonly userId?: string;
        readonly starts?: string;
        readonly ends?: string;
        readonly entryIds?: readonly string[];
        readonly groupBy?: "subject" | "member" | "entry";
      };
    };

/** A draft invoice `invoiceFromSources` made. */
export interface SourceInvoice {
  readonly id: string;
  readonly currency: string;
  readonly total: Money;
}

/** Why `invoiceFromSources` left a source, or units of it, off the invoices. */
export interface SkippedSource {
  readonly type: string;
  readonly id: string;
  /**
   * `invoiced`: nothing is left of it to invoice. `overlap`: the order's
   * fulfillments and its shipments may name the same units and no stock
   * allocation tells them apart, so only the lower number is billed.
   * `not_ordered`: more was shipped than the order has.
   */
  readonly reason: "invoiced" | "overlap" | "not_ordered";
  /** The units left out, for `overlap` and `not_ordered`. */
  readonly quantity?: string;
}

/** What one `invoiceFromSources` call wrote. */
export interface InvoicedSources {
  /** One draft invoice per billing party and currency. */
  readonly invoices: readonly SourceInvoice[];
  /** The orders and shipments that are not, or not in full, on an invoice. */
  readonly skipped: readonly SkippedSource[];
}

/** A source with something left to invoice. */
export interface ReadySource {
  readonly type: "order" | "shipment" | "time";
  readonly id?: string;
  readonly reference?: string;
  readonly currency: string;
  readonly lines: number;
  /** Delivered quantity (hours for time) not yet invoiced. */
  readonly quantity: string;
  /** The amount before tax. */
  readonly amount: Money;
}

/** Collective invoicing: one invoice from several delivered sources. */
export interface InvoiceSources {
  /**
   * Bills delivered orders, delivered shipments and unbilled time for one
   * party. The sources split into one draft invoice per billing party and
   * currency. A source is invoiced once: a repeat call returns it in `skipped`
   * and writes nothing. Units that may be on another source already are not
   * billed and come back in `skipped` too. Not available in import mode.
   */
  invoiceFromSources(
    input: {
      organizationId: string;
      party: { readonly type: string; readonly id: string };
      sources: readonly InvoiceSource[];
    } & {
      readonly title?: string;
      /**
       * Passed to `create` (`termsDays`, `note`, `legalEntityId`, extra
       * columns).
       */
      readonly attrs?: Readonly<Record<string, unknown>>;
    },
  ): AsyncResult<InvoicedSources>;
  /** The sources that can be invoiced now, for one party or every party. */
  sourcesReadyToInvoice(input: {
    organizationId: string;
    party?: { readonly type: string; readonly id: string } | undefined;
  }): AsyncResult<readonly ReadySource[]>;
}

function sourceType(value: unknown): ReadySource["type"] {
  const text = textOf(value);

  if (text === "order" || text === "shipment" || text === "time") {
    return text;
  }

  throw new TypeError(`unknown source type ${text}`);
}

/** A function from before the reasons only skipped what was invoiced. */
function skipReason(value: unknown): SkippedSource["reason"] {
  const text = optionalText(value) ?? "invoiced";

  if (text === "invoiced" || text === "overlap" || text === "not_ordered") {
    return text;
  }

  throw new TypeError(`unknown skip reason ${text}`);
}

/** What `invoice_from_sources` and `invoice_from_order` return. */
export function invoicedSourcesOf(value: unknown, fn: string): InvoicedSources {
  const row = recordOf(value, fn);

  return {
    invoices: recordsOf(row["invoices"], "source invoices").map((each) => {
      const currency = textOf(each["currency"]);

      return {
        id: textOf(each["id"]),
        currency,
        total: moneyOf(each["total"], currency, "invoice total"),
      };
    }),
    skipped: recordsOf(row["skipped"], "skipped sources").map((each) => {
      const quantity = optionalText(each["quantity"]);

      return {
        type: textOf(each["type"]),
        id: textOf(each["id"]),
        reason: skipReason(each["reason"]),
        ...(quantity === undefined ? {} : { quantity }),
      };
    }),
  };
}

/** The collective invoicing methods of the invoices client. */
export function invoiceSources(call: BlockCall): InvoiceSources {
  return {
    invoiceFromSources: ({ organizationId, party, sources, ...options }) =>
      call(
        "invoice_from_sources",
        {
          tenant: organizationId,
          party,
          source_refs: sources,
          options: compact({ title: options.title, attrs: options.attrs }),
        },
        (value) => invoicedSourcesOf(value, "invoice_from_sources"),
      ),
    sourcesReadyToInvoice: ({ organizationId, party }) =>
      call(
        "sources_ready_to_invoice",
        { tenant: organizationId, party: party ?? null },
        (value) =>
          recordsOf(value, "sources ready to invoice").map((each) => {
            const currency = textOf(each["currency"]);
            const id = optionalText(each["id"]);
            const reference = optionalText(each["reference"]);

            return {
              type: sourceType(each["type"]),
              ...(id === undefined ? {} : { id }),
              ...(reference === undefined ? {} : { reference }),
              currency,
              lines: Number(each["lines"]),
              quantity: textOf(each["quantity"]),
              amount: moneyOf(each["amount"], currency, "source amount"),
            };
          }),
      ),
  };
}
