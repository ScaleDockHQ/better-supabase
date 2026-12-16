import type { BlockMachine } from "../machines.ts";

import {
  RFQ_QUOTE_STATUSES,
  RFQ_STATUSES,
  RFQ_SUPPLIER_STATUSES,
} from "./rfqs-values.ts";

export const RFQ_MACHINES: readonly BlockMachine[] = [
  {
    entity: "rfq",
    subject: "rfqs",
    table: "rfqs",
    states: RFQ_STATUSES,
    initial: ["draft"],
    final: ["awarded", "cancelled"],
    transitions: {
      open: { from: ["draft"], to: "open", permission: "manage" },
      close: { from: ["open"], to: "closed", permission: "manage" },
      award: {
        from: ["open", "closed"],
        to: "awarded",
        permission: "manage",
        humanOnly: true,
      },
      cancel: {
        from: ["draft", "open", "closed"],
        to: "cancelled",
        permission: "manage",
      },
    },
  },
  {
    entity: "rfq_quote",
    subject: "rfq-quotes",
    table: "quotes",
    states: RFQ_QUOTE_STATUSES,
    initial: ["submitted"],
    final: ["awarded", "rejected"],
    transitions: {
      resubmit: { from: ["withdrawn"], to: "submitted" },
      withdraw: { from: ["submitted"], to: "withdrawn" },
      award: {
        from: ["submitted"],
        to: "awarded",
        permission: "manage",
        humanOnly: true,
      },
      reject: {
        from: ["submitted"],
        to: "rejected",
        permission: "manage",
        humanOnly: true,
      },
    },
  },
  {
    entity: "rfq_supplier",
    subject: "rfq-suppliers",
    table: "suppliers",
    states: RFQ_SUPPLIER_STATUSES,
    initial: ["invited"],
    final: ["declined"],
    transitions: {
      quote: { from: ["invited"], to: "quoted" },
      decline: { from: ["invited"], to: "declined" },
      withdraw: { from: ["quoted"], to: "invited" },
    },
  },
];
