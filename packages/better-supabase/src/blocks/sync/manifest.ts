import type { BlockOf } from "../define-block.ts";
import type { SyncEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { syncEvents } from "./events.ts";
import { syncSqlOptions } from "./options.ts";
import { createSync } from "./sync.ts";

/** The `sync` block's manifest (ADR 0029). */
export const syncBlock: BlockOf<"sync", typeof createSync, SyncEvents> =
  defineBlock({
    name: "sync",
    sql: ["sync"],
    options: { sync: syncSqlOptions },
    events: syncEvents,
    create: createSync,
    category: "admin",
    entities: {
      sync_connection: {
        mutability: "editable",
        expectedVersion: true,
        idempotent: ["create"],
        emits: { create: true, update: true, delete: true },
      },
      sync_id_map: { mutability: "read-only" },
      sync_state: { mutability: "state-machine", emits: { update: true } },
    },
    concerns: ["lifecycle"],
    description:
      "Outbound sync to outside systems such as accounting packages: connections with credentials held by reference, id maps between local and remote records, a status per record with leases, retries with backoff and rate limit holds, pull cursors and webhook de-duplication, behind a provider port.",
    recipes: [],
  });
