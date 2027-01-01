import type { Block } from "../define-block.ts";

import { defineBlock } from "../define-block.ts";
import { databasePoliciesSqlOptions } from "./options.ts";

/** The `database-policies` block's manifest (ADR 1463). */
export const databasePoliciesBlock: Block<"database-policies"> = defineBlock({
  name: "database-policies",
  sql: ["database-policies"],
  options: { "database-policies": databasePoliciesSqlOptions },
  category: "database",
  entities: { database_policy: { mutability: "read-only" } },
  description:
    "The database records how it may change: only through migrations or with direct changes too, and whether losing data or widening access is forbidden, needs consent or is permitted. The CLI obeys the record, and optional event triggers refuse forbidden changes from raw SQL.",
});
