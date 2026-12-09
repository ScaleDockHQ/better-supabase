import type { BlockOf } from "../define-block.ts";
import type { RecordSharesEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { permissionsEvents } from "./events.ts";
import { permissionsSqlOptions } from "./options.ts";
import { createPermissions } from "./permissions.ts";

/** The `permissions` block's manifest (ADR 0029). */
export const permissionsBlock: BlockOf<
  "permissions",
  typeof createPermissions,
  RecordSharesEvents
> = defineBlock({
  name: "permissions",
  sql: ["permissions", "record-shares"],
  events: permissionsEvents,
  options: { permissions: permissionsSqlOptions },
  create: createPermissions,
  category: "identity",
  entities: {
    permission: { mutability: "read-only" },
    record_share: { mutability: "state-machine", emits: { create: true } },
  },
  description:
    "can(), tenant_ids_with() and is_platform(): one permission contract for policies and SQL modules, over a roles list, a role and permission catalog, an authorization provider or the app's own functions (blocks.permissions.model).",
  concerns: ["lifecycle"],
  recipes: ["can"],
});
