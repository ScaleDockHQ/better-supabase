import type { BlockMachine } from "../machines.ts";

export const PAYMENT_MACHINES: readonly BlockMachine[] = [
  {
    entity: "payment",
    subject: "payments",
    table: "payments",
    states: [
      "requires_action",
      "processing",
      "authorized",
      "succeeded",
      "failed",
      "cancelled",
    ],
    initial: ["requires_action"],
    final: ["succeeded", "cancelled"],
    transitions: {
      require_action: {
        from: ["processing", "authorized", "failed"],
        to: "requires_action",
      },
      process: {
        from: ["requires_action", "authorized", "failed"],
        to: "processing",
      },
      authorize: {
        from: ["requires_action", "processing", "failed"],
        to: "authorized",
      },
      succeed: {
        from: ["requires_action", "processing", "authorized", "failed"],
        to: "succeeded",
      },
      fail: {
        from: ["requires_action", "processing", "authorized"],
        to: "failed",
      },
      cancel: {
        from: ["requires_action", "processing", "authorized", "failed"],
        to: "cancelled",
      },
    },
  },
  {
    entity: "payment_refund",
    subject: "payment-refunds",
    table: "refunds",
    states: ["pending", "succeeded", "failed", "cancelled"],
    initial: ["pending"],
    final: ["succeeded", "failed", "cancelled"],
    transitions: {
      succeed: { from: ["pending"], to: "succeeded" },
      fail: { from: ["pending"], to: "failed" },
      cancel: { from: ["pending"], to: "cancelled" },
    },
  },
  {
    entity: "payment_dispute",
    subject: "payment-disputes",
    table: "disputes",
    states: ["needs_response", "under_review", "won", "lost"],
    initial: ["needs_response", "under_review", "won", "lost"],
    final: ["won", "lost"],
    transitions: {
      review: { from: ["needs_response"], to: "under_review" },
      ask: { from: ["under_review"], to: "needs_response" },
      win: { from: ["needs_response", "under_review"], to: "won" },
      lose: { from: ["needs_response", "under_review"], to: "lost" },
    },
  },
  {
    entity: "payment_mandate",
    subject: "payment-mandates",
    table: "mandates",
    states: ["pending", "active", "revoked", "completed"],
    initial: ["pending", "active"],
    final: ["revoked", "completed"],
    transitions: {
      activate: { from: ["pending"], to: "active" },
      revoke: {
        from: ["pending", "active"],
        to: "revoked",
        permission: "write",
      },
      complete: { from: ["active"], to: "completed" },
    },
  },
  {
    entity: "payment_payout",
    subject: "payment-payouts",
    table: "payouts",
    states: ["pending", "in_transit", "paid", "failed", "cancelled"],
    initial: ["pending", "in_transit", "paid", "failed", "cancelled"],
    final: ["paid", "failed", "cancelled"],
    transitions: {
      transit: { from: ["pending"], to: "in_transit" },
      pay: { from: ["pending", "in_transit"], to: "paid" },
      fail: { from: ["pending", "in_transit"], to: "failed" },
      cancel: { from: ["pending", "in_transit"], to: "cancelled" },
    },
  },
];
