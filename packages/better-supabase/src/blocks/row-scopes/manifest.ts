import type { BlockOf } from "../define-block.ts";
import type { RowScopesEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { rowScopesEvents } from "./events.ts";
import { createRowScopes } from "./row-scopes.ts";

/** The `row-scopes` block's manifest (ADR 0029). */
export const rowScopesBlock: BlockOf<
  "row-scopes",
  typeof createRowScopes,
  RowScopesEvents
> = defineBlock({
  name: "row-scopes",
  sql: ["row-scopes"],
  options: {},
  events: rowScopesEvents,
  create: createRowScopes,
  category: "identity",
  entities: {
    row_scope: {
      // An assignment has no version: it is made by `assign` (which replaces
      // the one with the same user, kind and value) and taken away by `revoke`.
      mutability: "state-machine",
      idempotent: ["create"],
      emits: { create: true, update: true, delete: true },
      permissions: { manage: "row-scopes.manage" },
    },
  },
  concerns: ["lifecycle"],
  description:
    "Limits what a user sees inside a tenant by a link value (a branch, a legal entity), by ownership or through a linked record, with a restrictive policy on each scoped record type.",
});
