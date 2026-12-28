import type { Block } from "../define-block.ts";

import { defineBlock } from "../define-block.ts";

/** The `database-signature` block's manifest (ADR 1462). */
export const databaseSignatureBlock: Block<"database-signature"> = defineBlock({
  name: "database-signature",
  sql: ["database-signature"],
  category: "database",
  entities: { database_signature: { mutability: "append-only" } },
  description:
    "The database records which contract its schema matches. Migrations sign it as they run, and the CLI compares the signature, the live schema and the contract your app was built from.",
});
