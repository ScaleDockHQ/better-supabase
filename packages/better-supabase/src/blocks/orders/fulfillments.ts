import type { BlockCall } from "../shared.ts";
import type { Orders } from "./orders.ts";

import { detailArg } from "../../commerce/stock-detail.ts";
import { recordOf, textOf } from "../shared.ts";

const isTrue = (value: unknown): boolean => value === true;

/** The fulfillment and return methods over the orders SQL functions. */
export function orderFulfillments(
  call: BlockCall,
): Pick<
  Orders,
  | "createFulfillment"
  | "shipFulfillment"
  | "deliverFulfillment"
  | "cancelFulfillment"
  | "requestReturn"
  | "receiveReturn"
  | "rejectReturn"
> {
  return {
    createFulfillment: ({ orderId, input = {} }) =>
      call(
        "create_fulfillment",
        {
          order_id: orderId,
          lines: input.lines
            ? input.lines.map((line) => ({
                lineId: line.lineId,
                quantity: line.quantity,
                ...(line.detail ? { detail: detailArg(line.detail) } : {}),
              }))
            : null,
          location: input.locationId ?? null,
          carrier: input.carrier ?? null,
          tracking_number: input.trackingNumber ?? null,
          tracking_url: input.trackingUrl ?? null,
        },
        (value) => ({
          id: textOf(recordOf(value, "create_fulfillment")["id"]),
        }),
      ),
    shipFulfillment: ({ fulfillmentId, tracking = {} }) =>
      call(
        "ship_fulfillment",
        {
          fulfillment: fulfillmentId,
          carrier: tracking.carrier ?? null,
          tracking_number: tracking.trackingNumber ?? null,
          tracking_url: tracking.trackingUrl ?? null,
        },
        isTrue,
      ),
    deliverFulfillment: (fulfillmentId) =>
      call("deliver_fulfillment", { fulfillment: fulfillmentId }, isTrue),
    cancelFulfillment: (fulfillmentId) =>
      call("cancel_fulfillment", { fulfillment: fulfillmentId }, isTrue),
    requestReturn: ({ orderId, lines, reason }) =>
      call(
        "request_return",
        {
          order_id: orderId,
          lines: lines.map((line) => ({
            lineId: line.lineId,
            quantity: line.quantity,
          })),
          reason: reason ?? null,
        },
        (value) => {
          const row = recordOf(value, "request_return");

          return { id: textOf(row["id"]), quantity: Number(row["quantity"]) };
        },
      ),
    receiveReturn: ({ returnId, ...receive }) =>
      call(
        "receive_return",
        {
          return_id: returnId,
          restock: receive.restock ?? true,
          location: receive.locationId ?? null,
        },
        isTrue,
      ),
    rejectReturn: (returnId) =>
      call("reject_return", { return_id: returnId }, isTrue),
  };
}
