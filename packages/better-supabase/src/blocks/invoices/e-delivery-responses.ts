import type { BlockCall } from "../../core/block-helpers.ts";
import type { Err } from "../../core/result.ts";
import type { InvoiceResponseCode } from "../../e-invoicing/response-codes.ts";
import type {
  EInvoiceDeliveryRecord,
  EInvoiceStatusApplied,
  InvoiceEDelivery,
} from "./e-delivery.ts";
import type { Invoice } from "./invoices.ts";

import { AsyncResult, err, ok } from "../../core/result.ts";
import { eInvoiceChannelOf } from "../../e-invoicing/channel.ts";
import {
  invoiceResponseProblem,
  invoiceResponseStatus,
  isResponseCode,
  reasonText,
} from "../../e-invoicing/response-codes.ts";
import { compact } from "../sales-shared.ts";
import { optionalInstant, optionalText, recordOf, textOf } from "../shared.ts";
import {
  canMoveEInvoiceDelivery,
  canRecordEInvoiceResponse,
  E_INVOICE_DELIVERY_STATES,
} from "./e-delivery-states.ts";

function responseCodeOf(value: unknown): InvoiceResponseCode | undefined {
  const code = optionalText(value);

  return isResponseCode(code) ? code : undefined;
}

export function deliveryOf(value: unknown): EInvoiceDeliveryRecord {
  const row = recordOf(value, "e-invoice delivery");
  const state = E_INVOICE_DELIVERY_STATES.find((s) => s === row["state"]);

  if (state === undefined) {
    throw new TypeError(
      `Unknown e-invoice delivery state: ${String(row["state"])}`,
    );
  }

  return compact<EInvoiceDeliveryRecord>({
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    invoiceId: optionalText(row["invoiceId"]),
    direction: row["direction"] === "inbound" ? "inbound" : "outbound",
    format: optionalText(row["format"]),
    channel: textOf(row["channel"]),
    messageId: optionalText(row["messageId"]),
    state,
    reason: optionalText(row["reason"]),
    responseCode: responseCodeOf(row["responseCode"]),
    documentHash: optionalText(row["documentHash"]),
    retentionRequired: row["retentionRequired"] === true,
    createdAt: optionalInstant(row["createdAt"]),
    updatedAt: optionalInstant(row["updatedAt"]),
  });
}

export const invalid = (message: string, hint: string): Err =>
  err({ kind: "invalid_input", message, status: 422, hint });

/** Records an answer on its delivery. */
export const recordResponse = (
  call: BlockCall,
  delivery: EInvoiceDeliveryRecord,
  code: InvoiceResponseCode,
  reason: string | undefined,
): AsyncResult<EInvoiceStatusApplied> =>
  call(
    "record_e_invoice_response",
    { delivery: delivery.id, response_code: code, reason: reason ?? null },
    (value) => {
      const row = recordOf(value, "record_e_invoice_response");

      return {
        delivery: deliveryOf(row["delivery"]),
        changed: row["changed"] === true,
      };
    },
  );

/** The methods of the client that answer an invoice or take an answer. */
export function invoiceEResponses<F extends object>(
  call: BlockCall,
  client: () => InvoiceEDelivery<Invoice<F>>,
  get: (invoiceId: string) => AsyncResult<Invoice<F>>,
  read: (value: unknown) => AsyncResult<Invoice<F>>,
): Pick<
  InvoiceEDelivery<Invoice<F>>,
  "applyInvoiceResponse" | "respondToEInvoice" | "acceptEInvoice"
> {
  /** Why a response can't be about this delivery, or nothing. */
  const mismatch = async (
    delivery: EInvoiceDeliveryRecord,
    response: Parameters<
      InvoiceEDelivery<unknown>["applyInvoiceResponse"]
    >[0]["response"],
  ): Promise<Err | undefined> => {
    const refused = (message: string): Err =>
      invalid(message, "E_INVOICE_RESPONSE_MISMATCH");

    if (delivery.direction !== "outbound" || delivery.invoiceId === undefined) {
      return refused("an invoice response answers an invoice you sent");
    }

    const invoice = await get(delivery.invoiceId);

    if (!invoice.ok) {
      return invoice;
    }

    const access = response.kind === "message_level_response";

    // An access point may name the message instead of the invoice.
    const known = access
      ? [undefined, invoice.data.identifier, delivery.messageId]
      : [invoice.data.identifier ?? ""];

    if (!known.includes(response.documentId)) {
      return refused(
        `the response is about ${response.documentId ?? "no document"}, not about invoice ${invoice.data.identifier ?? ""}`,
      );
    }

    if (access) {
      return undefined;
    }

    const endpoints = await client().eInvoiceEndpoints(delivery.invoiceId);

    if (!endpoints.ok) {
      return endpoints;
    }

    const { buyer } = endpoints.data;
    const { sender } = response;

    return buyer !== undefined &&
      sender !== undefined &&
      sender.scheme === buyer.scheme &&
      sender.id.toLowerCase() === buyer.id.toLowerCase()
      ? undefined
      : refused("the response does not come from the buyer's participant id");
  };

  return {
    applyInvoiceResponse: ({ response, ...input }) =>
      AsyncResult.from(async () => {
        const found = await client().findEInvoiceDelivery({
          channel: input.channel,
          messageId: input.messageId,
          ...(input.organizationId === undefined
            ? {}
            : { organizationId: input.organizationId }),
        });

        if (!found.ok) {
          return found;
        }

        const refused = found.data && (await mismatch(found.data, response));

        if (refused !== undefined) {
          return refused;
        }

        const reason = reasonText(response.reasons);

        // A message id without a delivery is refused there.
        return client().applyEInvoiceStatus(
          response.kind === "message_level_response"
            ? { ...input, ...invoiceResponseStatus(response) }
            : {
                ...input,
                ...invoiceResponseStatus(response),
                ...(reason === "" ? {} : { reason }),
                responseCode: response.code,
              },
        );
      }),
    respondToEInvoice: ({ organizationId, invoiceId, answer, ...options }) =>
      AsyncResult.from(async () => {
        const channel = eInvoiceChannelOf(options.channel);
        const problem = invoiceResponseProblem(answer);

        if (problem !== undefined) {
          return invalid(
            `the invoice response is not valid: ${problem}`,
            "E_INVOICE_RESPONSE_INVALID",
          );
        }

        if (channel.respond === undefined) {
          return invalid(
            `channel ${channel.key} can't send invoice responses`,
            "E_INVOICE_CHANNEL_UNSUPPORTED",
          );
        }

        const rows = await client().eInvoiceDeliveries({
          organizationId,
          direction: "inbound",
          invoiceId,
        });

        if (!rows.ok) {
          return rows;
        }

        const delivery = rows.data.find((row) => row.channel === channel.key);

        if (delivery?.messageId === undefined) {
          return err({
            kind: "not_found",
            message: `invoice ${invoiceId} was not received over ${channel.key}`,
            status: 404,
            hint: "E_INVOICE_DELIVERY_NOT_FOUND",
          });
        }

        if (!canRecordEInvoiceResponse(delivery, answer.code)) {
          return ok({ delivery, changed: false });
        }

        const endpoints = await client().eInvoiceEndpoints(invoiceId);

        if (!endpoints.ok) {
          return endpoints;
        }

        // Every check comes before the send, because an answer can't be taken
        // back.
        const reserved = await call(
          "reserve_e_invoice_response",
          {
            delivery: delivery.id,
            response_code: answer.code,
            replace_unsent: options.replaceUnsent ?? false,
          },
          (value) => {
            const row = recordOf(value, "reserve_e_invoice_response");

            return {
              responseId: optionalText(row["responseId"]),
              delivery: deliveryOf(row["delivery"]),
            };
          },
        );

        if (!reserved.ok) {
          return reserved;
        }

        const { responseId } = reserved.data;

        if (responseId === undefined) {
          return ok({ delivery: reserved.data.delivery, changed: false });
        }

        try {
          await channel.respond(answer, {
            organizationId,
            messageId: delivery.messageId,
            responseId,
            endpoints: endpoints.data,
            ...(options.document === undefined
              ? {}
              : { document: options.document }),
            ...(options.signal ? { signal: options.signal } : {}),
          });
        } catch (cause) {
          // If this fails too, the reservation runs out by itself.
          await call(
            "release_e_invoice_response",
            { delivery: delivery.id, response_id: responseId },
            () => undefined,
          );

          throw cause;
        }

        const recorded = await recordResponse(
          call,
          delivery,
          answer.code,
          reasonText(answer.reasons ?? []),
        );

        return recorded.ok
          ? recorded
          : err({
              ...recorded.error,
              message: `${channel.key} sent the ${answer.code} response, but logging it failed: ${recorded.error.message}. Call applyEInvoiceStatus with the message id and responseCode instead of answering again.`,
            });
      }),
    acceptEInvoice: ({ organizationId, invoiceId, issuedOn }) =>
      AsyncResult.from(async () => {
        const rows = await client().eInvoiceDeliveries({
          organizationId,
          direction: "inbound",
          invoiceId,
        });

        if (!rows.ok) {
          return rows;
        }

        const row = rows.data[0];

        if (row === undefined) {
          return err({
            kind: "not_found",
            message: `invoice ${invoiceId} has no received e-invoice`,
            status: 404,
            hint: "E_INVOICE_DELIVERY_NOT_FOUND",
          });
        }

        if (!canMoveEInvoiceDelivery(row.state, "approved")) {
          return invalid(
            `the received e-invoice is ${row.state}, so it can't be accepted`,
            "E_INVOICE_STATE_INVALID",
          );
        }

        return call(
          "accept_e_invoice",
          { delivery: row.id, issued_on: issuedOn?.toString() ?? null },
          (value) => recordOf(value, "accept_e_invoice"),
        ).andThen((accepted) =>
          read(accepted["invoice"]).map((invoice) => ({
            invoice,
            delivery: deliveryOf(accepted["delivery"]),
          })),
        );
      }),
  };
}
