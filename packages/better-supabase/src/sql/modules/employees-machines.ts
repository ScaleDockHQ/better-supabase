import type { BlockMachine } from "../machines.ts";

export const EMPLOYEE_MACHINES: readonly BlockMachine[] = [
  {
    entity: "employee",
    subject: "employees",
    table: "employees",
    data: { userId: "user" },
    states: ["preboarding", "active", "on_leave", "offboarded"],
    initial: ["preboarding", "active", "on_leave"],
    final: [],
    transitions: {
      activate: {
        from: ["preboarding", "on_leave", "offboarded"],
        to: "active",
        permission: "write",
      },
      start_leave: {
        from: ["preboarding", "active", "offboarded"],
        to: "on_leave",
        permission: "write",
      },
      preboard: {
        from: ["active", "on_leave", "offboarded"],
        to: "preboarding",
        permission: "write",
      },
      offboard: {
        from: ["preboarding", "active", "on_leave"],
        to: "offboarded",
        permission: "write",
      },
    },
  },
];
