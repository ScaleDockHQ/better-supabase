import type { BlockMachine } from "../machines.ts";

export const INVOICE_MACHINES: readonly BlockMachine[] = [
  {
    entity: "invoice",
    subject: "invoices",
    table: "invoices",
    states: [
      "draft",
      "issued",
      "partially_paid",
      "paid",
      "void",
      "uncollectible",
      "credited",
    ],
    flagged: { credited: "creditedStatus" },
    initial: ["draft"],
    final: ["void"],
    transitions: {
      issue: { from: ["draft"], to: "issued", permission: "manage" },
      part_pay: { from: ["issued", "uncollectible"], to: "partially_paid" },
      pay: { from: ["issued", "partially_paid", "uncollectible"], to: "paid" },
      reopen: { from: ["partially_paid", "paid", "credited"], to: "issued" },
      part_reopen: { from: ["paid", "credited"], to: "partially_paid" },
      credit: {
        from: ["issued", "partially_paid", "paid", "uncollectible"],
        to: "credited",
      },
      settle: { from: ["credited"], to: "paid" },
      void: {
        from: ["draft", "issued"],
        to: "void",
        permission: "manage",
        humanOnly: true,
      },
      write_off: {
        from: ["issued", "partially_paid"],
        to: "uncollectible",
        permission: "manage",
        humanOnly: true,
      },
    },
  },
];
