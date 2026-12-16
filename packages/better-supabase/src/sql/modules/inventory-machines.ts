import type { BlockMachine } from "../machines.ts";

export const INVENTORY_MACHINES: readonly BlockMachine[] = [
  {
    entity: "purchase_order",
    subject: "purchase-orders",
    table: "purchaseOrders",
    states: [
      "draft",
      "ordered",
      "partially_received",
      "received",
      "closed",
      "cancelled",
    ],
    flagged: { closed: "closedStatus" },
    initial: ["draft"],
    final: ["closed", "cancelled"],
    transitions: {
      place: {
        from: ["draft"],
        to: "ordered",
        permission: "purchase",
        humanOnly: true,
      },
      part_receive: {
        from: ["ordered"],
        to: "partially_received",
        permission: "manage",
      },
      receive: {
        from: ["ordered", "partially_received"],
        to: "received",
        permission: "manage",
      },
      close: {
        from: ["ordered", "partially_received", "received"],
        to: "closed",
        permission: "purchase",
      },
      cancel: {
        from: ["draft", "ordered", "partially_received"],
        to: "cancelled",
        permission: "purchase",
      },
    },
  },
  {
    entity: "purchase_requisition",
    subject: "purchase-requisitions",
    table: "requisitions",
    states: ["pending", "approved", "rejected", "ordered", "cancelled"],
    initial: ["pending"],
    final: ["rejected", "ordered", "cancelled"],
    transitions: {
      approve: {
        from: ["pending"],
        to: "approved",
        permission: "purchase",
        approval: "approve",
        humanOnly: true,
      },
      reject: {
        from: ["pending"],
        to: "rejected",
        permission: "purchase",
        approval: "approve",
        humanOnly: true,
      },
      order: { from: ["approved"], to: "ordered", permission: "purchase" },
    },
  },
  {
    entity: "transfer",
    subject: "stock-transfers",
    table: "transfers",
    states: ["draft", "in_transit", "received", "cancelled"],
    initial: ["draft"],
    final: ["received", "cancelled"],
    transitions: {
      ship: { from: ["draft"], to: "in_transit", permission: "manage" },
      receive: { from: ["in_transit"], to: "received", permission: "manage" },
      cancel: {
        from: ["draft", "in_transit"],
        to: "cancelled",
        permission: "manage",
      },
    },
  },
  {
    entity: "stock_count",
    subject: "stock-counts",
    table: "counts",
    states: ["open", "posted", "cancelled"],
    initial: ["open"],
    final: ["posted", "cancelled"],
    transitions: {
      post: {
        from: ["open"],
        to: "posted",
        permission: "manage",
        humanOnly: true,
      },
      cancel: { from: ["open"], to: "cancelled", permission: "manage" },
    },
  },
];
