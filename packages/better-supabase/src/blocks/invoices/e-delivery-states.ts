import type { EInvoiceRegistrationState } from "../../e-invoicing/channel.ts";

/** The states of the e-invoice delivery log, in the order a send moves. */
export const E_INVOICE_DELIVERY_STATES = [
  "ready",
  "queued",
  "pending",
  "delivered",
  "approved",
  "rejected",
  "received",
  "unmatched",
] as const;

/**
 * Where an e-invoice stands in the delivery log. Outbound: `ready` (rendered
 * and checked, not yet handed over), `queued` (the access point took it),
 * `pending` (sent, waiting for the receiver's access point), `delivered`, then
 * `approved` or `rejected` by the buyer's invoice response; `rejected` also
 * ends a send that failed. Inbound: `received` (a purchase bill) or
 * `unmatched`, then `approved` or `rejected`.
 */
export type EInvoiceDeliveryState = (typeof E_INVOICE_DELIVERY_STATES)[number];

/**
 * The moves the log allows, from a state to the next. Anything else is refused
 * (`E_INVOICE_DELIVERY_STATE`); a webhook that reports an older state is
 * ignored instead.
 */
export const E_INVOICE_DELIVERY_TRANSITIONS: Readonly<
  Record<EInvoiceDeliveryState, readonly EInvoiceDeliveryState[]>
> = {
  ready: ["queued", "rejected"],
  queued: ["pending", "delivered", "rejected"],
  pending: ["delivered", "rejected"],
  delivered: ["approved", "rejected"],
  approved: [],
  rejected: [],
  received: ["approved", "rejected"],
  unmatched: ["received", "unmatched"],
};

/** Whether the log moves a delivery from `from` to `to`. */
export function canMoveEInvoiceDelivery(
  from: EInvoiceDeliveryState,
  to: EInvoiceDeliveryState,
): boolean {
  return E_INVOICE_DELIVERY_TRANSITIONS[from].includes(to);
}

/**
 * Where an organization or legal entity stands at its access point's SMP, as
 * Odoo tracks it.
 */
export const E_INVOICE_REGISTRATION_STATES: readonly EInvoiceRegistrationState[] =
  ["not_registered", "sender", "smp_registration", "receiver", "rejected"];
