import type { EInvoiceRegistrationState } from "../../e-invoicing/channel.ts";
import type { InvoiceResponseCode } from "../../e-invoicing/response-codes.ts";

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
 * How far each response code is in the buyer's handling, so a late one changes
 * nothing. `RE` ends it at any point before an approval.
 */
export const E_INVOICE_RESPONSE_RANKS: Readonly<
  Record<InvoiceResponseCode, number>
> = { AB: 1, IP: 2, UQ: 2, CA: 3, AP: 4, RE: 4, PD: 5 };

/** The state a response code ends a delivery in, or `undefined` while open. */
export function eInvoiceResponseState(
  code: InvoiceResponseCode,
): "approved" | "rejected" | undefined {
  if (code === "RE") {
    return "rejected";
  }

  return code === "CA" || code === "AP" || code === "PD"
    ? "approved"
    : undefined;
}

/**
 * Whether the log records a response on a delivery: not the code it has, not an
 * older one (`IP` after `AP`), and after an approval or a rejection only a code
 * that agrees with it.
 */
export function canRecordEInvoiceResponse(
  delivery: {
    readonly state: EInvoiceDeliveryState;
    readonly responseCode?: InvoiceResponseCode;
  },
  code: InvoiceResponseCode,
): boolean {
  const { state, responseCode } = delivery;

  const rank =
    responseCode === undefined ? 0 : E_INVOICE_RESPONSE_RANKS[responseCode];

  if (
    state === "ready" ||
    state === "unmatched" ||
    code === responseCode ||
    E_INVOICE_RESPONSE_RANKS[code] < rank
  ) {
    return false;
  }

  return state === "approved" || state === "rejected"
    ? eInvoiceResponseState(code) === state
    : true;
}

/**
 * Where an organization or legal entity stands at its access point's SMP, as
 * Odoo tracks it.
 */
export const E_INVOICE_REGISTRATION_STATES: readonly EInvoiceRegistrationState[] =
  ["not_registered", "sender", "smp_registration", "receiver", "rejected"];
