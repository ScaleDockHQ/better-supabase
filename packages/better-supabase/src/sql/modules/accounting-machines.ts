import type { BlockMachine } from "../machines.ts";

export const ACCOUNTING_MACHINES: readonly BlockMachine[] = [
  {
    entity: "accounting_entry",
    subject: "accounting-entries",
    table: "entries",
    states: ["draft", "posted", "reversed"],
    initial: ["draft"],
    final: ["reversed"],
    transitions: {
      post: { from: ["draft"], to: "posted" },
      reverse: { from: ["posted"], to: "reversed" },
    },
  },
];
