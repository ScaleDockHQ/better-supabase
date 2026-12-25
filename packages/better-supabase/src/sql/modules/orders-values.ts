// What the orders block's client and its SQL share. This file imports types only,
// so the client entry can read it without the SQL builders.
import type { ReadType } from "../../core/read-type.ts";

/** What `order_status_board` returns. */
export const ORDER_STATUS_BOARD_RESULT: ReadType = {
  columns: [
    {
      status: "text",
      count: "number",
      totals: [{ currency: "text", total: "text", paid: "text" }],
      orders: [
        {
          id: "text",
          number: "text?",
          customerId: "text?",
          currency: "text",
          total: "text",
          paidTotal: "text",
          placedAt: "text",
        },
      ],
    },
  ],
};

export interface OrderStatusTotal {
  readonly currency: string;
  readonly total: string;
  readonly paid: string;
}

export interface OrderStatusCard {
  readonly id: string;
  /** `null` on a template order (`options.templates`). */
  readonly number: string | null;
  readonly customerId: string | null;
  readonly currency: string;
  readonly total: string;
  readonly paidTotal: string;
  readonly placedAt: string;
}

export interface OrderStatusColumn {
  readonly status: string;
  readonly count: number;
  readonly totals: readonly OrderStatusTotal[];
  readonly orders: readonly OrderStatusCard[];
}

/**
 * What `orders.board` returns. Keep it in step with
 * `ORDER_STATUS_BOARD_RESULT`.
 */
export interface OrderStatusBoard {
  readonly columns: readonly OrderStatusColumn[];
}
