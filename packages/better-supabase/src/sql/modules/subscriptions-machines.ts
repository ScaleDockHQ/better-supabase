import type { BlockMachine } from "../machines.ts";

export const SUBSCRIPTION_MACHINES: readonly BlockMachine[] = [
  {
    entity: "subscription",
    subject: "subscriptions",
    table: "subscriptions",
    states: ["draft", "active", "paused", "closed"],
    initial: ["draft"],
    final: ["closed"],
    transitions: {
      activate: { from: ["draft"], to: "active", permission: "manage" },
      pause: { from: ["active"], to: "paused", permission: "manage" },
      resume: { from: ["paused"], to: "active", permission: "manage" },
      close: {
        from: ["draft", "active", "paused"],
        to: "closed",
        permission: "manage",
      },
    },
    event: "state-machine",
  },
];
