import type { BlockMachine } from "../machines.ts";

export const BILLABLE_TIME_MACHINES: readonly BlockMachine[] = [
  {
    entity: "billing_charge",
    subject: "charges",
    table: "charges",
    states: ["pending", "approved", "invoiced", "voided"],
    initial: ["pending", "approved"],
    final: ["voided"],
    transitions: {
      approve: {
        from: ["pending"],
        to: "approved",
        permission: "approve",
        humanOnly: true,
      },
      invoice: { from: ["approved"], to: "invoiced", permission: "invoice" },
      release: { from: ["invoiced"], to: "approved" },
      void: {
        from: ["pending", "approved"],
        to: "voided",
        permission: "manage",
      },
    },
  },
  {
    entity: "hours_approval",
    subject: "hours-approvals",
    table: "hoursApprovals",
    states: ["pending", "approved", "rejected"],
    initial: ["pending"],
    final: ["approved", "rejected"],
    transitions: {
      approve: {
        from: ["pending"],
        to: "approved",
        permission: "approve",
        humanOnly: true,
      },
      reject: {
        from: ["pending"],
        to: "rejected",
        permission: "approve",
        humanOnly: true,
      },
    },
  },
];
