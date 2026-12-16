import type { BlockMachine } from "../machines.ts";

export const SHIFT_MACHINES: readonly BlockMachine[] = [
  {
    entity: "shift",
    subject: "shifts",
    table: "shifts",
    states: ["draft", "published", "canceled"],
    initial: ["draft", "published"],
    final: ["canceled"],
    transitions: {
      publish: { from: ["draft"], to: "published", permission: "write" },
      cancel: {
        from: ["draft", "published"],
        to: "canceled",
        permission: "write",
      },
    },
  },
  {
    entity: "shift_assignment",
    subject: "shift-assignments",
    table: "assignments",
    states: ["assigned", "requested", "released"],
    initial: ["assigned", "requested"],
    final: [],
    transitions: {
      assign: {
        from: ["requested", "released"],
        to: "assigned",
        permission: "write",
      },
      request: { from: ["released"], to: "requested" },
      release: {
        from: ["assigned", "requested"],
        to: "released",
        permission: "write",
      },
    },
  },
  {
    entity: "shift_swap",
    subject: "shift-swaps",
    table: "swaps",
    states: ["pending", "approved", "rejected", "canceled"],
    initial: ["pending"],
    final: ["approved", "rejected", "canceled"],
    transitions: {
      approve: {
        from: ["pending"],
        to: "approved",
        permission: "manage",
        humanOnly: true,
      },
      reject: {
        from: ["pending"],
        to: "rejected",
        permission: "manage",
        humanOnly: true,
      },
      cancel: { from: ["pending"], to: "canceled", humanOnly: true },
    },
  },
];
