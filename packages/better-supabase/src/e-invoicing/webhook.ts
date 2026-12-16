import type { InvoiceEDelivery } from "../blocks/invoices/e-delivery.ts";
import type { BlockProblemOptions } from "../core/problem.ts";
import type { EInvoiceChannel } from "./channel.ts";
import type { UblBill } from "./read.ts";

import { getBodyCapped } from "../core/block-helpers.ts";
import { dbError } from "../core/errors.ts";
import { methodNotAllowed, problemResponse } from "../core/problem.ts";
import { eInvoiceChannelOf } from "./channel.ts";

/** The invoices client methods the webhook handler calls. */
export type EInvoiceWebhookWriter = Pick<
  InvoiceEDelivery<unknown>,
  | "applyEInvoiceStatus"
  | "findEInvoiceParty"
  | "receiveEInvoices"
  | "setEInvoiceRegistration"
>;

export interface EInvoiceWebhookOptions extends BlockProblemOptions {
  /** The channel whose `webhook` verifies the requests. */
  readonly channel: EInvoiceChannel;
  /**
   * The invoices client over a service-role transport: a webhook carries no
   * user, and it looks deliveries up across organizations.
   */
  readonly invoices: EInvoiceWebhookWriter;
  /**
   * Reads a received document into a purchase bill, as for `receiveEInvoices`.
   * Without it a received-document event is acknowledged and left for a
   * scheduled `receiveEInvoices`.
   */
  readonly readUbl?: (xml: string) => Promise<UblBill>;
  /** Defaults to 256 KiB. */
  readonly maxBodyBytes?: number;
}

/**
 * A `Request` handler for an access point's webhooks. The channel verifies the
 * signature; then each status moves its delivery along the log
 * (`applyEInvoiceStatus`, which ignores a late or repeated one), a received
 * document is fetched into a purchase bill for the organization whose
 * participant id it was sent to (`receiveEInvoices`), and a registration change
 * is recorded. Answers 204. A status for a message the log doesn't know yet
 * answers 409 and a failed write 500, so the access point retries.
 */
export function eInvoiceWebhook(
  options: EInvoiceWebhookOptions,
): (request: Request) => Promise<Response> {
  const channel = eInvoiceChannelOf(options.channel);
  const limit = options.maxBodyBytes ?? 256 * 1024;
  const format = options.problem;

  if (channel.webhook === undefined) {
    throw new TypeError(`e-invoice channel "${channel.key}" has no webhooks`);
  }

  const verify = channel.webhook.bind(channel);

  return async (request) => {
    if (request.method !== "POST") {
      return methodNotAllowed(["POST"]);
    }

    const body = await getBodyCapped(request, limit);

    if (body === undefined) {
      return problemResponse(
        {
          ...dbError("invalid_input", "The body is too large", {
            code: "WEBHOOK_TOO_LARGE",
          }),
          status: 413,
        },
        { format },
      );
    }

    const verified = await verify({ headers: request.headers, body });

    if (!verified.ok) {
      return problemResponse(verified.error, { format });
    }

    for (const event of verified.data) {
      switch (event.kind) {
        case "status": {
          const applied = await options.invoices.applyEInvoiceStatus({
            channel: channel.key,
            messageId: event.messageId,
            state: event.state,
            ...(event.reason === undefined ? {} : { reason: event.reason }),
            ...(event.responseCode === undefined
              ? {}
              : { responseCode: event.responseCode }),
          });

          if (!applied.ok) {
            return problemResponse(
              applied.error.hint === "E_INVOICE_DELIVERY_NOT_FOUND"
                ? { ...applied.error, status: 409 }
                : applied.error,
              { format },
            );
          }

          break;
        }

        case "received": {
          if (options.readUbl === undefined || event.receiver === undefined) {
            break;
          }

          const party = await options.invoices.findEInvoiceParty({
            endpoint: event.receiver,
          });

          if (!party.ok) {
            return problemResponse(party.error, { format });
          }

          if (party.data === undefined) {
            break;
          }

          const received = await options.invoices.receiveEInvoices({
            organizationId: party.data.organizationId,
            channel,
            readUbl: options.readUbl,
            messageIds: [event.messageId],
          });

          if (!received.ok) {
            return problemResponse(received.error, { format });
          }

          break;
        }

        case "registration": {
          const party = await options.invoices.findEInvoiceParty({
            endpoint: event.participant,
          });

          if (!party.ok) {
            return problemResponse(party.error, { format });
          }

          const found = party.data;

          if (found === undefined || found.partyKind === "company") {
            break;
          }

          const saved = await options.invoices.setEInvoiceRegistration({
            organizationId: found.organizationId,
            partyKind: found.partyKind,
            partyId: found.partyId,
            channel: channel.key,
            registration: event.registration.state,
            ...(event.registration.reason === undefined
              ? {}
              : { reason: event.registration.reason }),
          });

          if (!saved.ok) {
            return problemResponse(saved.error, { format });
          }

          break;
        }

        case "ignored": {
          break;
        }

        default: {
          const unknown: never = event;

          return unknown;
        }
      }
    }

    return new Response(null, { status: 204 });
  };
}
