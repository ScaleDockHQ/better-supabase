import type { BlockOf } from "../define-block.ts";

import { defineBlock } from "../define-block.ts";
import { createFieldAccess } from "./field-access.ts";

/** The `field-access` block's manifest (ADR 0029). */
export const fieldAccessBlock: BlockOf<
  "field-access",
  typeof createFieldAccess
> = defineBlock({
  name: "field-access",
  sql: ["field-access"],
  options: {},
  create: createFieldAccess,
  category: "identity",
  entities: { field_access: { mutability: "read-only" } },
  description:
    "Columns of a record type that only callers with a permission read or write: a masked read view with the caller's decisions per field, and a trigger that refuses a write to a guarded column.",
});
