import type { BlockMachine } from "../machines.ts";

/** Every state of a credit grant, in the order of the check. */
export const CREDIT_GRANT_STATES: readonly string[] = [
  "active",
  "exhausted",
  "expired",
  "revoked",
];

/**
 * A grant is spent down, expires or is revoked, and nothing brings it back: the
 * block's functions make every move, so no client role makes one.
 */
export const CREDIT_MACHINES: readonly BlockMachine[] = [
  {
    entity: "credit_grant",
    subject: "credit-grants",
    table: "grants",
    states: CREDIT_GRANT_STATES,
    initial: ["active"],
    final: ["exhausted", "expired", "revoked"],
    transitions: {
      exhaust: { from: ["active"], to: "exhausted" },
      expire: { from: ["active"], to: "expired" },
      revoke: { from: ["active"], to: "revoked" },
    },
  },
];
