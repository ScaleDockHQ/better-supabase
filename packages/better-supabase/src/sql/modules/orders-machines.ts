import type { BlockMachine } from "../machines.ts";

const SETTLED = ["succeeded", "failed", "cancelled"] as const;
const OPEN = ["requires_action", "processing", "authorized"] as const;

/** Every payment state but `state`, which a provider may report next. */
const reported = (state: string): readonly string[] =>
  [...OPEN, ...SETTLED].filter((each) => each !== state);

export const ORDER_MACHINES: readonly BlockMachine[] = [
  {
    entity: "order",
    subject: "orders",
    table: "orders",
    states: [
      "draft",
      "pending_payment",
      "confirmed",
      "on_hold",
      "paid",
      "fulfilled",
      "completed",
      "cancelled",
      "refunded",
    ],
    initial: ["draft", "pending_payment", "confirmed"],
    final: ["cancelled", "refunded"],
    transitions: {
      confirm: {
        from: ["draft"],
        to: "confirmed",
        permission: "manage",
        humanOnly: true,
      },
      hold: {
        from: ["pending_payment", "confirmed"],
        to: "on_hold",
        permission: "manage",
      },
      release: {
        from: ["on_hold"],
        to: "pending_payment",
        permission: "manage",
      },
      release_confirmed: {
        from: ["on_hold"],
        to: "confirmed",
        permission: "manage",
      },
      pay: { from: ["pending_payment", "confirmed"], to: "paid" },
      fulfill: {
        from: ["confirmed", "paid"],
        to: "fulfilled",
        permission: "manage",
      },
      unfulfill: { from: ["fulfilled"], to: "paid", permission: "manage" },
      complete: { from: ["fulfilled"], to: "completed", permission: "manage" },
      cancel: {
        from: ["draft", "pending_payment", "confirmed", "on_hold"],
        to: "cancelled",
        permission: "manage",
      },
      refund: { from: ["paid", "fulfilled", "completed"], to: "refunded" },
    },
  },
  {
    entity: "fulfillment",
    subject: "fulfillments",
    table: "fulfillments",
    states: ["pending", "shipped", "delivered", "cancelled"],
    initial: ["pending", "shipped"],
    final: ["delivered", "cancelled"],
    transitions: {
      ship: { from: ["pending"], to: "shipped", permission: "manage" },
      deliver: { from: ["shipped"], to: "delivered", permission: "manage" },
      cancel: { from: ["pending"], to: "cancelled", permission: "manage" },
    },
  },
  {
    entity: "order_payment",
    subject: "order-payments",
    table: "payments",
    states: [...OPEN, ...SETTLED],
    initial: [...OPEN, ...SETTLED],
    final: [],
    transitions: {
      require_action: {
        from: ["processing", "authorized"],
        to: "requires_action",
      },
      process: { from: ["requires_action", "authorized"], to: "processing" },
      authorize: { from: ["requires_action", "processing"], to: "authorized" },
      succeed: { from: reported("succeeded"), to: "succeeded" },
      fail: { from: reported("failed"), to: "failed" },
      cancel: { from: reported("cancelled"), to: "cancelled" },
    },
  },
  {
    entity: "order_refund",
    subject: "order-refunds",
    table: "refunds",
    states: ["pending", "succeeded", "failed"],
    initial: ["pending"],
    final: ["succeeded", "failed"],
    transitions: {
      succeed: { from: ["pending"], to: "succeeded" },
      fail: { from: ["pending"], to: "failed" },
    },
  },
  {
    entity: "return",
    subject: "returns",
    table: "returns",
    states: ["requested", "received", "rejected"],
    initial: ["requested"],
    final: ["received", "rejected"],
    transitions: {
      receive: { from: ["requested"], to: "received", permission: "manage" },
      reject: {
        from: ["requested"],
        to: "rejected",
        permission: "manage",
        humanOnly: true,
      },
    },
  },
  {
    entity: "cart",
    subject: "carts",
    table: "carts",
    states: ["open", "converted", "abandoned"],
    initial: ["open"],
    final: ["converted", "abandoned"],
    transitions: {
      convert: { from: ["open"], to: "converted" },
      abandon: { from: ["open"], to: "abandoned" },
    },
  },
];
