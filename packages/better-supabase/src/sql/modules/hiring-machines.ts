import type { BlockMachine } from "../machines.ts";

export const HIRING_MACHINES: readonly BlockMachine[] = [
  {
    entity: "application",
    subject: "applications",
    table: "applications",
    column: "state",
    states: ["active", "hired", "rejected", "withdrawn"],
    initial: ["active"],
    final: [],
    transitions: {
      hire: {
        from: ["active", "rejected", "withdrawn"],
        to: "hired",
        permission: "write",
        humanOnly: true,
      },
      reject: {
        from: ["active", "hired", "withdrawn"],
        to: "rejected",
        permission: "write",
        humanOnly: true,
      },
      withdraw: {
        from: ["active", "hired", "rejected"],
        to: "withdrawn",
        permission: "write",
        humanOnly: true,
      },
      reopen: {
        from: ["hired", "rejected", "withdrawn"],
        to: "active",
        permission: "write",
      },
    },
  },
  {
    entity: "job_opening",
    subject: "jobs",
    table: "jobs",
    states: ["draft", "open", "closed"],
    initial: ["draft", "open", "closed"],
    final: [],
    transitions: {
      open: { from: ["draft", "closed"], to: "open", permission: "manage" },
      close: { from: ["draft", "open"], to: "closed", permission: "manage" },
      unpublish: {
        from: ["open", "closed"],
        to: "draft",
        permission: "manage",
      },
    },
  },
];
