import type { BlockMachine } from "../machines.ts";

export const PAYROLL_MACHINES: readonly BlockMachine[] = [
  {
    entity: "payroll_run",
    subject: "payroll-runs",
    table: "runs",
    states: ["draft", "exported"],
    initial: ["draft"],
    final: ["exported"],
    transitions: {
      export: { from: ["draft"], to: "exported", permission: "export" },
    },
  },
];
