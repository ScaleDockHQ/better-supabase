import type { BlockOf } from "../define-block.ts";
import type { StoredValueEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { storedValueEvents } from "./events.ts";
import { valueWalletListSurface } from "./lists.ts";
import { storedValueSqlOptions } from "./options.ts";
import { storedValueBinding } from "./record-binding.ts";
import { valueIssueInputSchema } from "./schemas.ts";
import { createStoredValue } from "./stored-value.ts";

/** The `stored-value` block's manifest (ADR 0029). */
export const storedValueBlock: BlockOf<
  "stored-value",
  typeof createStoredValue,
  StoredValueEvents,
  Record<never, never>,
  never,
  typeof storedValueBinding
> = defineBlock({
  name: "stored-value",
  sql: ["stored-value"],
  options: { "stored-value": storedValueSqlOptions },
  events: storedValueEvents,
  schemas: { value_wallet: { input: valueIssueInputSchema } },
  create: createStoredValue,
  record: storedValueBinding,
  category: "commerce",
  entities: {
    // Every write is a domain function (`issue`, `consume`, `refund`), not an
    // entity method, so no entity declares a create or update.
    value_wallet: { ...valueWalletListSurface, mutability: "read-only" },
    value_lot: { mutability: "read-only" },
    value_movement: { mutability: "read-only" },
  },
  concerns: ["lifecycle", "search"],
  description:
    "Stored value for a tenant's own customers: store credit, prepaid packs of units such as lessons or hours, and gift cards redeemed by code, as lots with an expiry that are spent earliest expiry first, with balances, refunds, restores, an expiry job, ledger postings for every movement and a deferred revenue liability that releases to revenue as paid value is used or expires.",
});
