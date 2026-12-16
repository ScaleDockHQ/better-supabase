import type {
  Action,
  ActionClients,
  ActionFactory,
} from "../../core/automation.ts";
import type { Result } from "../../core/result.ts";
import type { InvoiceConversions } from "./conversions.ts";

import { defineAction } from "../../core/automation.ts";
import { isRecord } from "../../core/guards.ts";
import { ok } from "../../core/result.ts";

/** Clients with an invoices client, for `invoices.from_order`. */
export interface InvoiceFromOrderClients {
  readonly invoices: Pick<InvoiceConversions<unknown>, "fromOrder">;
}

export interface InvoiceFromOrderOptions {
  /** The clients for one organization, over a service connection. */
  readonly clients: ActionClients<
    InvoiceFromOrderClients | PromiseLike<InvoiceFromOrderClients>
  >;
}

/** What `invoices.from_order` did with one call. */
export type InvoiceFromOrderOutcome =
  | { readonly status: "created"; readonly invoiceIds: readonly string[] }
  | { readonly status: "skipped" };

/** Answers that mean there is nothing to bill, now or ever. */
const NOTHING_TO_BILL: ReadonlySet<string> = new Set([
  "INVOICE_SOURCE_BILLED",
  "INVOICE_SOURCE_NOT_READY",
]);

/**
 * The `invoices.from_order` action, which the invoices default automation runs
 * on `order.fulfilled`: draft invoices for what the order delivered and no
 * invoice has yet. A retried event finds nothing left and is skipped, and so is
 * an order whose quote was invoiced.
 */
export function invoiceFromOrderAction(
  options: InvoiceFromOrderOptions,
): Action {
  return defineAction({
    kind: "invoices.from_order",
    title: "Invoice the delivered order",
    run: async ({ context }): Promise<Result<InvoiceFromOrderOutcome>> => {
      if (context.subjectId === "") {
        return ok({ status: "skipped" });
      }

      const clients = await options.clients(
        context.organizationId,
        context.cause,
      );

      const made = await clients.invoices.fromOrder({
        orderId: context.subjectId,
      });

      if (!made.ok) {
        return made.error.hint !== undefined &&
          NOTHING_TO_BILL.has(made.error.hint)
          ? ok({ status: "skipped" })
          : made;
      }

      return ok(
        made.data.invoices.length === 0
          ? { status: "skipped" }
          : {
              status: "created",
              invoiceIds: made.data.invoices.map((invoice) => invoice.id),
            },
      );
    },
  });
}

const hasInvoices = (clients: unknown): clients is InvoiceFromOrderClients =>
  isRecord(clients) &&
  isRecord(clients["invoices"]) &&
  typeof clients["invoices"]["fromOrder"] === "function";

/** The `invoices.from_order` factory for the action registry. */
export const invoiceFromOrderFactory: ActionFactory = ({ clients }) =>
  invoiceFromOrderAction({
    clients: async (tenant, cause) => {
      const found = await clients(tenant, cause);

      if (!hasInvoices(found)) {
        throw new TypeError(
          "ACTION_CLIENTS_MISSING: invoices.from_order needs invoices.fromOrder on the clients",
        );
      }

      return found;
    },
  });
