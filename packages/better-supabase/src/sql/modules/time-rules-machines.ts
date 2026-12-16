import type { BlockMachine } from "../machines.ts";

export const TIME_RULE_MACHINES: readonly BlockMachine[] = [
  {
    entity: "time_rule_run",
    subject: "time-rule-runs",
    table: "runs",
    states: ["applied", "reversed"],
    initial: ["applied"],
    final: ["reversed"],
    transitions: {
      reverse: { from: ["applied"], to: "reversed", permission: "run" },
    },
  },
];
