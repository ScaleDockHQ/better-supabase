import type { BlockOf } from "../define-block.ts";
import type { OwnerStatementsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { ownerStatementsEvents } from "./events.ts";
import { createOwnerStatements } from "./owner-statements.ts";

/** The `owner-statements` block's manifest (R9). */
export const ownerStatementsBlock: BlockOf<
  "owner-statements",
  typeof createOwnerStatements,
  OwnerStatementsEvents
> = defineBlock({
  name: "owner-statements",
  sql: ["owner-statements"],
  events: ownerStatementsEvents,
  create: createOwnerStatements,
  category: "commerce",
  entities: {
    owner_statement: {
      mutability: "state-machine",
      emits: { create: true },
      idempotent: ["create"],
    },
  },
  concerns: ["lifecycle"],
  description:
    "Periodic owner payout statements over leases and rentals: owner agreements with management fee in basis points, owner costs, idempotent statement runs per owner and period, approval and payout.",
});
