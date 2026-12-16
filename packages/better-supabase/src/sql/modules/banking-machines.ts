import type { BlockMachine } from "../machines.ts";

import {
  BATCH_ITEM_STATUSES,
  BATCH_STATUSES,
  TRANSACTION_STATUSES,
} from "./banking-statuses.ts";

export const BANKING_MACHINES: readonly BlockMachine[] = [
  {
    entity: "payment_batch",
    subject: "payment-batches",
    table: "batches",
    needs: "invoices",
    states: BATCH_STATUSES,
    initial: ["draft"],
    final: ["cancelled"],
    transitions: {
      post: {
        from: ["draft"],
        to: "posted",
        permission: "manage",
        humanOnly: true,
      },
      reconcile: {
        from: ["posted"],
        to: "reconciled",
        permission: "reconcile",
      },
      unreconcile: {
        from: ["reconciled"],
        to: "posted",
        permission: "reconcile",
      },
      cancel: {
        from: ["draft", "posted"],
        to: "cancelled",
        permission: "manage",
      },
    },
  },
  {
    entity: "payment_batch_item",
    subject: "payment-batch-items",
    table: "batchItems",
    needs: "invoices",
    states: BATCH_ITEM_STATUSES,
    initial: ["open"],
    final: ["cancelled"],
    transitions: {
      post: {
        from: ["open"],
        to: "posted",
        permission: "manage",
        humanOnly: true,
      },
      pay: { from: ["posted"], to: "paid", permission: "reconcile" },
      unpay: { from: ["paid"], to: "posted", permission: "reconcile" },
      cancel: {
        from: ["open", "posted"],
        to: "cancelled",
        permission: "manage",
      },
    },
  },
  {
    entity: "bank_transaction",
    subject: "bank-transactions",
    table: "transactions",
    states: TRANSACTION_STATUSES,
    initial: ["unmatched"],
    final: [],
    transitions: {
      match: { from: ["unmatched"], to: "matched", permission: "reconcile" },
      unmatch: { from: ["matched"], to: "unmatched", permission: "reconcile" },
      ignore: { from: ["unmatched"], to: "ignored", permission: "reconcile" },
      restore: { from: ["ignored"], to: "unmatched", permission: "reconcile" },
    },
  },
];
